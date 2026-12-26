"""Synthetic frameworks and a disposable HOME only. No real agents, packages or network."""
import asyncio
import importlib.util
import json
import os
from pathlib import Path
import stat
import subprocess
import sys
import tempfile
import threading
import time
from types import ModuleType, SimpleNamespace as Obj
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import hylium
from hylium import watch

PRIVATE = "PRIVATE-prompt /Users/someone/secret sk-live-123"


class LLM:
    """CrewAI: lifetime counter per LLM object."""
    def __init__(self, used=0):
        self.used = used

    def get_token_usage_summary(self):
        return Obj(total_tokens=self.used)


class Crew:
    def __init__(self, *llms, spend=10, error=None):
        self.agents = [Obj(llm=llm) for llm in llms]
        self.usage_metrics, self.spend, self.error = None, spend, error

    def kickoff(self, inputs=None):
        for llm in {id(a.llm): a.llm for a in self.agents}.values():
            llm.used += self.spend
        if self.error:
            raise self.error
        # Like CrewAI, counts a shared LLM once per agent.
        self.usage_metrics = Obj(total_tokens=sum(a.llm.used for a in self.agents))
        self.result = Obj(raw=PRIVATE, inputs=inputs, token_usage=self.usage_metrics)
        return self.result

    async def kickoff_async(self, inputs=None):
        await asyncio.sleep(0.02)
        return self.kickoff(inputs)


class Graph:
    """LangGraph: calls the configured callbacks once per model call."""
    config = None

    def __init__(self, *usages, error=None):
        self.usages, self.error = usages, error

    def invoke(self, state, config=None, **kwargs):
        self.received = (state, config, kwargs)
        callbacks = (config or {}).get("callbacks") or []
        for run_id, usage in enumerate(self.usages):
            message = Obj(content=PRIVATE, usage_metadata=usage)
            response = Obj(generations=[[Obj(message=message), Obj(message=message)]])
            for handler in getattr(callbacks, "handlers", callbacks):
                handler.on_llm_end(response, run_id=(id(self), run_id))
        if self.error:
            raise self.error
        return state

    async def ainvoke(self, state, config=None, **kwargs):
        return self.invoke(state, config, **kwargs)


class Team:
    """AutoGen: TaskResult messages, with the task echoed first."""
    def __init__(self, *messages, error=None):
        self.messages, self.error = messages, error

    async def run(self, *, task=None, cancellation_token=None):
        if self.error:
            raise self.error
        self.result = Obj(messages=[*(task if isinstance(task, list) else []), *self.messages])
        return self.result


def said(key, prompt=None, completion=None):
    usage = None if prompt is None else Obj(prompt_tokens=prompt, completion_tokens=completion)
    return Obj(id=key, content=PRIVATE, models_usage=usage)


class Reporting(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.home = Path(folder.name).resolve() / "fixture_user"
        self.home.mkdir(mode=0o700)
        self.agents = self.home / ".local/state/hylium/agents"
        core, callbacks = ModuleType("langchain_core"), ModuleType("langchain_core.callbacks")
        callbacks.BaseCallbackHandler = type("BaseCallbackHandler", (), {})
        for patch in (
                mock.patch.dict(os.environ, HOME=str(self.home), USER="fixture_user", LOGNAME="fixture_user"),
                mock.patch.dict(sys.modules, {"langchain_core": core, "langchain_core.callbacks": callbacks}),
                mock.patch.multiple(hylium, WRITE_GAP_SECONDS=0.01)):
            patch.start()
            self.addCleanup(patch.stop)

    def rows(self):
        files = sorted(self.agents.glob("*.json")) if self.agents.is_dir() else []
        for path in files:
            self.assertEqual(stat.S_IMODE(path.lstat().st_mode), 0o600)
            self.assertNotRegex(path.read_text(), r"(?i)private|fixture_user|secret|sk-|/")
        return [json.loads(path.read_text()) for path in files]

    def row(self):
        rows = self.rows()
        self.assertEqual(len(rows), 1)
        return rows[0]

    def eventually(self, check):
        end = time.monotonic() + 3
        while not check() and time.monotonic() < end:
            time.sleep(0.01)
        self.assertTrue(check())

    # Generic runs and the collector contract

    def test_lifecycle_and_collector(self):
        with watch("Indexer", project="Search", model="local") as agent:
            self.assertEqual(self.row()["status"], "working")
            self.assertNotIn("tokens", self.row())
            agent.update(tokens=0, task="Indexing")
            self.eventually(lambda: self.row().get("tokens") == 0)
            agent.update(task="Saving")
        row = self.row()
        self.assertEqual(set(row), {"source", "name", "status", "updated", "started", "task",
                                    "project", "model", "tokens"})
        self.assertEqual((row["source"], row["name"], row["status"], row["task"], row["tokens"]),
                         ("python", "Indexer", "finished", "Saving", 0))
        self.assertIs(type(row["updated"]), int)
        self.assertLessEqual(row["started"], row["updated"])
        self.assertEqual([p.name for p in self.agents.iterdir() if p.suffix != ".json"], [])
        self.assertEqual(stat.S_IMODE(self.agents.stat().st_mode), 0o700)
        out = subprocess.run([sys.executable, "-I", "-B", "-"], input=(HERE / "collect.py").read_bytes(),
                             env={"HOME": str(self.home)}, capture_output=True, timeout=10, check=True)
        seen = json.loads(out.stdout)["agents"]
        self.assertEqual([(a["name"], a["status"], a["task"], a["tokens"]) for a in seen],
                         [("Indexer", "finished", "Saving", 0)])

    def test_labels_match_collector(self):
        spec = importlib.util.spec_from_file_location("collect", HERE / "collect.py")
        collect = importlib.util.module_from_spec(spec)
        with mock.patch.object(sys, "dont_write_bytecode", True):
            spec.loader.exec_module(collect)
        self.assertEqual(hylium.UNSAFE.pattern, collect.UNSAFE.pattern)
        for value in ("Indexer", "a" * 23, "a" * 24, "x " * 32 + "x", "My api key", "git push", "../up",
                      "/Users/x", "Hi fixture_user", "root", "Trailing ", "", "Caf\u00e9", None, 3, "v1.2_b-c"):
            self.assertEqual(hylium.label(value), collect.label(value), value)

    def test_unsafe_values_are_dropped(self):
        with watch(PRIVATE, project="/etc/passwd", model="sk-abc", task="curl example", source="other") as agent:
            for bad in (-1, True, 1.5, "7", 1 << 63, None):
                agent.update(tokens=5)
                agent.update(tokens=bad, task=PRIVATE)
        self.assertEqual(set(self.row()), {"source", "name", "status", "updated", "started"})
        self.assertEqual(self.row()["name"], "Python agent")

    def test_failure_and_cancel_status(self):
        for error, status in ((ValueError(PRIVATE), "error"), (KeyboardInterrupt(), "idle"),
                              (asyncio.CancelledError(), "idle"), (SystemExit(0), "finished"),
                              (SystemExit(2), "error")):
            with self.assertRaises(type(error)) as caught:
                with watch("Worker"):
                    raise error
            self.assertIs(caught.exception, error)
            self.assertEqual(self.row()["status"], status)

    def test_real_task_cancellation(self):
        async def main():
            async def work():
                with watch("Worker") as agent:
                    await agent.run(Obj(run=lambda **_: asyncio.sleep(30)), task=PRIVATE)
            task = asyncio.ensure_future(work())
            await asyncio.sleep(0.05)
            task.cancel()
            with self.assertRaises(asyncio.CancelledError):
                await task
        asyncio.run(main())
        self.assertEqual((self.row()["source"], self.row()["status"]), ("autogen", "idle"))

    def test_pulse_only_while_active(self):
        writes = []
        real = hylium.publish
        with mock.patch.object(hylium, "PULSE_SECONDS", 0.02), \
                mock.patch.object(hylium, "publish", lambda *a: (writes.append(a[1]["status"]), real(*a))):
            with watch("Worker") as agent:
                self.eventually(lambda: len(writes) > 3)
            agent.update(task="Late")
            settled = len(writes)
            time.sleep(0.1)
        self.assertEqual(len(writes), settled)
        self.assertEqual(writes[-1], "finished")
        self.assertNotIn("task", self.row())
        self.eventually(lambda: not any(t.name == "hylium-pulse" for t in threading.enumerate()))

    def test_parallel_runs_get_own_files_then_reuse(self):
        with watch("Worker"), watch("Worker"):
            code = "from hylium import watch\nwith watch('Worker'): input()"
            other = subprocess.Popen([sys.executable, "-B", "-c", code], cwd=HERE, stdin=subprocess.PIPE)
            self.eventually(lambda: len(self.rows()) == 3)
            other.communicate(b"\n", timeout=10)
        with watch("Worker"):
            self.assertEqual(sorted(r["status"] for r in self.rows()), ["finished", "finished", "working"])
        self.assertEqual(len(self.rows()), 3)

    def test_forked_child_leaves_the_run_alone(self):
        with watch("Worker") as agent:
            before = self.row()
            child = os.fork()
            if not child:
                agent.update(tokens=9)
                agent.__exit__(None, None, None)
                os._exit(0)
            os.waitpid(child, 0)
            self.assertEqual(self.row(), before)
            with watch("Worker"):
                self.assertEqual(len(self.rows()), 2)

    # Unsafe locations never stop the workflow

    def test_links_and_unwritable_stores(self):
        outside = self.home / "outside"
        for link in (".local", ".local/state/hylium", ".local/state/hylium/agents"):
            with self.subTest(link=link), tempfile.TemporaryDirectory(dir=self.home) as folder:
                home = Path(folder)
                outside.mkdir(exist_ok=True)
                (home / link).parent.mkdir(parents=True, exist_ok=True)
                (home / link).symlink_to(outside)
                with mock.patch.dict(os.environ, HOME=str(home)), watch("Worker") as agent:
                    agent.update(tokens=1)
                self.assertEqual(list(outside.iterdir()), [])
        for home in ("", "relative", str(self.home / "missing"), str(self.home / "outside/..")):
            with self.subTest(home=home), mock.patch.dict(os.environ, HOME=home), watch("Worker") as agent:
                agent.update(tokens=1)
                self.assertEqual(agent.invoke(Graph(), 5), 5)
        self.assertFalse((self.home / ".local").exists())

    def test_linked_file_is_replaced_not_followed(self):
        with watch("Worker"):
            pass
        path = next(self.agents.glob("*.json"))
        victim = self.home / "victim"
        victim.write_text("keep")
        path.unlink()
        path.symlink_to(victim)
        with watch("Worker"):
            pass
        self.assertFalse(path.is_symlink())
        self.assertEqual(victim.read_text(), "keep")

    def test_world_writable_store_is_refused(self):
        self.agents.mkdir(parents=True)
        self.agents.chmod(0o777)
        with watch("Worker"):
            pass
        self.assertEqual(self.rows(), [])

    def test_disk_failure_is_silent(self):
        with mock.patch.object(hylium.os, "replace", side_effect=OSError(PRIVATE)):
            with watch("Worker") as agent:
                agent.update(tokens=1)
        self.assertEqual(list(self.agents.iterdir()), [])

    # CrewAI

    def test_crewai_counts_only_new_usage_once(self):
        shared, crew_inputs = LLM(used=500), {"topic": PRIVATE}
        crew = Crew(shared, shared, LLM())
        with watch("Research") as agent:
            result = agent.kickoff(crew, inputs=crew_inputs)
            self.assertIs(result, crew.result)
            self.assertIs(result.inputs, crew_inputs)
            asyncio.run(agent.kickoff_async(crew))
        row = self.row()
        self.assertEqual((row["source"], row["status"], row["tokens"]), ("crewai", "finished", 40))

    def test_crewai_error_keeps_measured_usage(self):
        error = RuntimeError(PRIVATE)
        with self.assertRaises(RuntimeError) as caught, watch("Research") as agent:
            agent.kickoff(Crew(LLM(), error=error))
        self.assertIs(caught.exception, error)
        self.assertEqual((self.row()["status"], self.row()["tokens"]), ("error", 10))

    def test_crewai_unknown_usage(self):
        flow = Obj(kickoff=lambda: Obj(token_usage=Obj(total_tokens=9)))
        for crew in (Crew(LLM(), spend=0), flow):
            with watch("Research") as agent:
                agent.kickoff(crew)
            self.assertNotIn("tokens", self.row())

    def test_crewai_older_running_total(self):
        def kickoff():
            crew.usage_metrics = Obj(total_tokens=crew.usage_metrics.total_tokens + 7)
            return Obj(token_usage=crew.usage_metrics)
        crew = Obj(agents=[Obj(llm="local")], usage_metrics=Obj(total_tokens=100), kickoff=kickoff)
        with watch("Research") as agent:
            agent.kickoff(crew)
            agent.kickoff(crew)
        self.assertEqual(self.row()["tokens"], 14)

    def test_crewai_overlap_is_unknown(self):
        async def main():
            llm = LLM()
            with watch("One") as one, watch("Two") as two:
                await asyncio.gather(one.kickoff_async(Crew(llm)), two.kickoff_async(Crew(llm)))
        asyncio.run(main())
        self.assertEqual([r.get("tokens") for r in self.rows()], [None, None])
        self.assertEqual(hylium.CrewMeter.running, [])

    # LangGraph

    def test_langgraph_sync_and_async(self):
        graph = Graph({"total_tokens": 12}, {"input_tokens": 3, "output_tokens": 5})
        state, mine = {"messages": [PRIVATE]}, Obj(on_llm_end=lambda *a, **k: None)
        config = {"callbacks": [mine], "configurable": {"thread_id": PRIVATE}}
        with watch("Graph") as agent:
            self.assertIs(agent.invoke(graph, state, config, debug=True), state)
            self.assertEqual(config["callbacks"], [mine])
            _, received, extra = graph.received
            self.assertIs(received["callbacks"][0], mine)
            self.assertIs(received["configurable"], config["configurable"])
            self.assertEqual(extra, {"debug": True})
            again = Graph({"total_tokens": 1})
            self.assertIs(asyncio.run(agent.ainvoke(again, state, config=config)), state)
        self.assertEqual((self.row()["source"], self.row()["tokens"]), ("langgraph", 21))

    def test_langgraph_keeps_bound_and_managed_callbacks(self):
        class Manager:
            def __init__(self, handlers=()):
                self.handlers = list(handlers)

            def copy(self):
                return Manager(self.handlers)

            def add_handler(self, handler, inherit):
                self.handlers.append(handler)

        mine, manager = Obj(on_llm_end=lambda *a, **k: None), Manager()
        graph = Graph({"total_tokens": 2})
        graph.config = {"callbacks": [mine]}
        with watch("Graph") as agent:
            agent.invoke(graph, 1)
            self.assertIs(graph.received[1]["callbacks"][0], mine)
            agent.invoke(Graph({"total_tokens": 3}), 1, {"callbacks": manager})
        self.assertEqual(manager.handlers, [])
        self.assertEqual(self.row()["tokens"], 5)

    def test_langgraph_callback_is_not_counted_twice(self):
        with watch("Graph") as agent:
            agent.invoke(Graph({"total_tokens": 4}), 1, {"callbacks": [agent.callback()]})
        self.assertEqual(self.row()["tokens"], 4)

    def test_langgraph_unknown_and_error(self):
        with watch("Graph") as agent:
            agent.invoke(Graph(), 1)
        self.assertNotIn("tokens", self.row())
        with watch("Graph") as agent:
            agent.invoke(Graph({"total_tokens": 4}, None), 1)
        self.assertNotIn("tokens", self.row())
        error = LookupError(PRIVATE)
        with self.assertRaises(LookupError) as caught, watch("Graph") as agent:
            agent.invoke(Graph({"total_tokens": 4}, error=error), 1)
        self.assertIs(caught.exception, error)
        self.assertEqual((self.row()["status"], self.row()["tokens"]), ("error", 4))

    def test_langgraph_without_langchain_runs_untouched(self):
        graph = Graph()
        with mock.patch.dict(sys.modules, {"langchain_core.callbacks": None}), watch("Graph") as agent:
            self.assertEqual(agent.invoke(graph, 1), 1)
        self.assertEqual(graph.received, (1, None, {}))

    # AutoGen

    def test_autogen_counts_new_messages(self):
        async def main():
            old = said("old", 900, 100)
            team = Team(said("a", 10, 5), said("tool"), said("b", 20, 1))
            with watch("Team") as agent:
                self.assertIs(await agent.run(team, task=[old]), team.result)
                await agent.run(Team(said("c", 1, 1)), task=PRIVATE)
        asyncio.run(main())
        self.assertEqual((self.row()["source"], self.row()["tokens"]), ("autogen", 38))

    def test_autogen_unknown_error_and_explicit(self):
        async def run(team, **update):
            with watch("Team") as agent:
                await agent.run(team, task=PRIVATE)
                if update:
                    agent.update(**update)
        for team in (Team(said("a", 0, 0)), Team(said("a", 4, 4), said("b", 0, 0)), Team(said("a"))):
            asyncio.run(run(team))
            self.assertNotIn("tokens", self.row())
        asyncio.run(run(Team(said("a", 4, 4)), tokens=0))
        self.assertEqual(self.row()["tokens"], 0)
        error = OSError(PRIVATE)
        with self.assertRaises(OSError) as caught:
            asyncio.run(run(Team(error=error)))
        self.assertIs(caught.exception, error)
        self.assertEqual(self.row()["status"], "error")


if __name__ == "__main__":
    unittest.main()
