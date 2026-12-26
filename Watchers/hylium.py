"""Report Python agents to Hylium. One file, Python 3.9+, no dependencies or network.

    from hylium import watch

    with watch("Indexer") as agent:
        agent.update(tokens=0, task="Indexing")

    agent.kickoff(crew, inputs=...)            # CrewAI, or await agent.kickoff_async(...)
    agent.invoke(graph, state, config)         # LangGraph, or await agent.ainvoke(...)
    await agent.run(team, task=...)            # AutoGen AgentChat

Framework calls receive your arguments and return or raise exactly what the framework
does. Only the labels you pass to watch/update, a status, times and a token count are
written. Reporting problems are swallowed: they never interrupt the agent.
"""
from asyncio import CancelledError
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import threading
import time

try:
    import fcntl
except ImportError:  # No POSIX locks (Windows): agents run normally, unreported.
    fcntl = None

__all__ = ["watch"]

PULSE_SECONDS = 60  # The collector calls a working agent stale after 600.
WRITE_GAP_SECONDS = 1
MAX_PARALLEL = 64  # Simultaneous runs sharing one name and project.
NAMES = {"crewai": "CrewAI", "langgraph": "LangGraph", "autogen": "AutoGen", "python": "Python agent"}
KEEP = object()

# Keep UNSAFE and label() identical to collect.py; test_hylium.py compares them.
UNSAFE = re.compile(
    r"password|passwd|secret|api[ _-]?key|token|bearer|auth|cookie|credential|private[ _-]?key|"
    r"sk-|gh[pousr]_|github_pat_|akia|xox[baprs]-|[a-z0-9_-]{32}|[a-z0-9]{24}|"
    r"(?:^| )--|^(?:sudo|sh|bash|zsh|env|curl|wget|ssh|scp|git|rm|cat|echo|ls|cd|"
    r"python[0-9.]*|pip[0-9.]*|node|npm|docker|kubectl|chmod|export|make|go|cargo)(?: |$)", re.I)


def label(value):
    if not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 ._-]{0,63}", value):
        return None
    if UNSAFE.search(value) or ".." in value or value.endswith((" ", ".")):
        return None
    names = (Path(os.environ.get("HOME", "")).name, os.getenv("USER"), os.getenv("LOGNAME"), "root")
    if {s.casefold() for s in names if s}.intersection(value.lower().split()):
        return None
    return value


def count(value):
    return value if type(value) is int and 0 <= value < 1 << 63 else None


def field(record, key):
    return record.get(key) if isinstance(record, dict) else getattr(record, key, None)


def total(usage):
    """Tokens in a usage record. Frameworks default to 0 when a provider is silent: unknown."""
    value = count(field(usage, "total_tokens"))
    if value is None:
        for pair in (("input_tokens", "output_tokens"), ("prompt_tokens", "completion_tokens")):
            parts = [count(field(usage, key)) for key in pair]
            if None not in parts:
                value = sum(parts)
                break
    return value or None


# Files -------------------------------------------------------------------------------

DIRECTORY = getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
NEW_FILE = os.O_CREAT | getattr(os, "O_NOFOLLOW", 0) | getattr(os, "O_NONBLOCK", 0)


@contextmanager
def store(leaf):
    """Open ~/.local/state/hylium/<leaf>, refusing links and directories others control."""
    home = Path(os.environ.get("HOME", ""))
    if not home.is_absolute() or ".." in home.parts:
        raise ValueError("unsafe home")
    for parent in reversed(home.parents):
        if not stat.S_ISDIR(parent.lstat().st_mode):
            raise ValueError("unsafe home")
    fd = os.open(home, os.O_RDONLY | DIRECTORY)
    try:
        for part in (None, ".local", "state", "hylium", leaf):
            if part:
                try:
                    os.mkdir(part, 0o700, dir_fd=fd)
                except FileExistsError:
                    pass
                child = os.open(part, os.O_RDONLY | DIRECTORY, dir_fd=fd)
                os.close(fd)
                fd = child
            info = os.fstat(fd)
            if info.st_uid != os.geteuid() or info.st_mode & stat.S_IWOTH:
                raise ValueError("unsafe directory")
        yield fd
    finally:
        os.close(fd)


def claim(key):
    """Lock the first free slot, so parallel runs never share a file and later runs reuse one."""
    with store("locks") as folder:
        for slot in range(MAX_PARALLEL):
            stem = f"py-{key}-{slot}"
            fd = os.open(stem + ".lock", os.O_RDWR | NEW_FILE, 0o600, dir_fd=folder)
            try:
                info = os.fstat(fd)
                if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.geteuid():
                    raise ValueError("unsafe lock")
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return stem, fd
            except BlockingIOError:
                os.close(fd)
            except BaseException:
                os.close(fd)
                raise
    raise RuntimeError("too many parallel runs")


def publish(stem, data):
    raw = json.dumps(data, separators=(",", ":")).encode("ascii")
    temp = f".{stem}.tmp"  # Private to the slot's lock holder; a crash leaves at most one.
    with store("agents") as folder:
        try:
            os.unlink(temp, dir_fd=folder)
        except FileNotFoundError:
            pass
        fd = os.open(temp, os.O_WRONLY | os.O_EXCL | NEW_FILE, 0o600, dir_fd=folder)
        try:
            with os.fdopen(fd, "wb") as stream:
                stream.write(raw)
            os.replace(temp, stem + ".json", src_dir_fd=folder, dst_dir_fd=folder)
        except BaseException:
            os.unlink(temp, dir_fd=folder)
            raise


# CrewAI usage ------------------------------------------------------------------------

class CrewMeter:
    """CrewAI counters are lifetime totals per LLM object, summed once per agent.

    Read each distinct LLM before and after a kickoff instead. Kickoffs that overlap on
    an LLM cannot be told apart, so both are unknown.
    """
    running = []
    lock = threading.Lock()

    def __init__(self, crew):
        self.crew = crew
        self.clean = True
        self.before = self.read()
        self.previous = field(crew, "usage_metrics")
        self.previous = 0 if self.previous is None else count(field(self.previous, "total_tokens"))
        with self.lock:
            for other in self.running:
                if other.before.keys() & self.before.keys():
                    self.clean = other.clean = False
            self.running.append(self)

    def read(self):
        members = [*self.crew.agents, field(self.crew, "manager_agent")]
        llms = [field(member, "llm") for member in members if member is not None]
        llms.append(field(self.crew, "manager_llm"))
        # Keep each LLM referenced so its id stays unique for the length of the run.
        return {id(llm): (llm, count(field(llm.get_token_usage_summary(), "total_tokens")))
                for llm in llms if callable(getattr(llm, "get_token_usage_summary", None))}

    def stop(self):
        with self.lock:
            if self in self.running:
                self.running.remove(self)

    def used(self, result):
        after = self.read()
        if not self.clean or after.keys() != self.before.keys():
            return None
        if after:
            return sum(after[key][1] - self.before[key][1] for key in after)
        # Older CrewAI: the result carries the crew's running total.
        return count(field(field(result, "token_usage"), "total_tokens")) - self.previous


# Agent -------------------------------------------------------------------------------

class watch:
    """Report one run while the `with` block is active. Labels are public display text."""

    def __init__(self, name=None, *, project=None, model=None, task=None, source="python"):
        self._name, self._project, self._model = label(name), label(project), label(model)
        self._first_task = label(task)
        self._source = source if isinstance(source, str) and source in NAMES else "python"
        self._lock = threading.RLock()
        self._done = self._wake = self._pid = None
        self._reset()

    def _reset(self):
        self._task = self._first_task
        self._explicit = KEEP
        self._used, self._partial, self._seen = None, False, set()

    def __enter__(self):
        try:
            with self._lock:
                if fcntl and not self._active():
                    self._start()
        except Exception:
            pass
        return self

    def _start(self):
        self._reset()
        key = hashlib.sha256(f"{self._name}\0{self._project}".encode()).hexdigest()[:24]
        self._stem, self._slot = claim(key)
        self._pid, self._started = os.getpid(), int(time.time())
        self._done, self._wake = threading.Event(), threading.Event()
        self._write("working")
        threading.Thread(target=self._pulse, args=(self._done, self._wake),
                         name="hylium-pulse", daemon=True).start()

    def __exit__(self, kind, error, trace):
        if not self._active():
            return
        if kind is None or kind is SystemExit and error.code in (None, 0):
            status = "finished"
        elif issubclass(kind, (CancelledError, KeyboardInterrupt, GeneratorExit)):
            status = "idle"
        else:
            status = "error"
        with self._lock:
            self._done.set()
            self._wake.set()
            try:
                self._write(status)
            finally:
                try:
                    fcntl.flock(self._slot, fcntl.LOCK_UN)
                    os.close(self._slot)
                except OSError:
                    pass

    def _active(self):
        # A forked child inherits this object but not the run, its thread or its lock state.
        return self._done is not None and self._pid == os.getpid() and not self._done.is_set()

    def _pulse(self, done, wake):
        while not done.is_set():
            wake.wait(PULSE_SECONDS)
            wake.clear()
            with self._lock:
                if done.is_set():
                    return
                self._write("working")
            done.wait(WRITE_GAP_SECONDS)

    def _write(self, status):
        try:
            if self._explicit is not KEEP:
                tokens = self._explicit
            else:
                tokens = None if self._partial else count(self._used)
            data = dict(source=self._source, name=self._name or NAMES[self._source], status=status,
                        updated=max(int(time.time()), self._started), started=self._started,
                        task=self._task, project=self._project, model=self._model, tokens=tokens)
            publish(self._stem, {key: value for key, value in data.items() if value is not None})
        except Exception:
            pass

    def update(self, *, tokens=KEEP, task=KEEP):
        """Set this run's total tokens so far and/or its public task label.

        Omitted values stay as they are. None or an unusable value means unknown; 0 is a
        real zero. An explicit token total replaces framework counting for this run.
        """
        if not self._active():
            return
        with self._lock:
            if tokens is not KEEP:
                self._explicit = count(tokens)
            if task is not KEEP:
                self._task = label(task)
        self._wake.set()

    def _using(self, source):
        if self._active():
            self._source = source
            self._wake.set()

    def _add(self, measure):
        """Add one measured call. Any unmeasured call makes the run's total unknown."""
        if not self._active():
            return
        with self._lock:
            try:
                used = count(measure())
            except Exception:
                used = None
            if used:
                self._used = (self._used or 0) + used
            else:
                self._partial = True
        self._wake.set()

    # CrewAI

    def _crew_begin(self, crew):
        self._using("crewai")
        try:
            return CrewMeter(crew)
        except Exception:
            return None  # Not a Crew (for example a Flow), or an unfamiliar version.

    def _crew_end(self, meter, result):
        if meter:
            meter.stop()
        self._add(lambda: meter.used(result))

    def kickoff(self, crew, *args, **kwargs):
        meter, result = self._crew_begin(crew), None
        try:
            result = crew.kickoff(*args, **kwargs)
            return result
        finally:
            self._crew_end(meter, result)

    async def kickoff_async(self, crew, *args, **kwargs):
        meter, result = self._crew_begin(crew), None
        try:
            result = await crew.kickoff_async(*args, **kwargs)
            return result
        finally:
            self._crew_end(meter, result)

    # LangGraph

    def callback(self):
        """A LangChain callback that counts tokens, for stream() and other direct calls."""
        from langchain_core.callbacks import BaseCallbackHandler
        agent = self

        class Usage(BaseCallbackHandler):
            def on_llm_end(self, response, *, run_id=None, **kwargs):
                with agent._lock:
                    if run_id is not None and run_id in agent._seen:
                        return
                    agent._seen.add(run_id)
                # As in LangChain's own usage handler: n>1 choices repeat the same usage.
                agent._add(lambda: total(response.generations[0][0].message.usage_metadata))

        self._using("langgraph")
        return Usage()

    def _with_callback(self, graph, args, kwargs):
        self._using("langgraph")
        try:
            config = dict((args[1] if len(args) > 1 else kwargs.get("config")) or {})
            present = config.get("callbacks")
            if present is None:  # A call's callbacks replace those bound by with_config().
                present = (getattr(graph, "config", None) or {}).get("callbacks")
            if present is None or isinstance(present, (list, tuple)):
                config["callbacks"] = [*(present or ()), self.callback()]
            else:
                config["callbacks"] = present.copy()
                config["callbacks"].add_handler(self.callback(), True)
            if len(args) > 1:
                return (args[0], config, *args[2:]), kwargs
            return args, {**kwargs, "config": config}
        except Exception:
            return args, kwargs

    def invoke(self, graph, *args, **kwargs):
        args, kwargs = self._with_callback(graph, args, kwargs)
        return graph.invoke(*args, **kwargs)

    async def ainvoke(self, graph, *args, **kwargs):
        args, kwargs = self._with_callback(graph, args, kwargs)
        return await graph.ainvoke(*args, **kwargs)

    # AutoGen

    async def run(self, team, *args, **kwargs):
        self._using("autogen")
        result = None
        try:
            result = await team.run(*args, **kwargs)
            return result
        finally:
            task = kwargs.get("task", args[0] if args else None)
            self._add(lambda: autogen_usage(task, result))


def autogen_usage(task, result):
    """Sum per-message usage, skipping history the caller passed in as the task."""
    def key(message):
        return getattr(message, "id", None) or id(message)

    seen = {key(m) for m in (task if isinstance(task, (list, tuple)) else [task])}
    used = 0
    for message in result.messages:
        usage = getattr(message, "models_usage", None)
        if usage is not None and key(message) not in seen:
            seen.add(key(message))
            used += total(usage)  # An unusable record raises: the run is unknown.
    return used
