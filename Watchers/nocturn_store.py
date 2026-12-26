"""Bounded local files for Nocturn setup. Never follow a link or write in place."""
from contextlib import contextmanager
import fcntl
import os
from pathlib import Path
import secrets
import stat


class Problem(Exception):
    """Only fixed codes are fit to cross the agent boundary."""


@contextmanager
def directory(path, create_from=None):
    path = Path(path)
    if not path.is_absolute() or '..' in path.parts:
        raise Problem('unsafe_path')
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open('/', flags)
    try:
        here = Path('/')
        for part in path.parts[1:]:
            try:
                child = os.open(part, flags, dir_fd=fd)
            except FileNotFoundError:
                if create_from is None or not here.is_relative_to(create_from):
                    yield None
                    return
                os.mkdir(part, 0o700, dir_fd=fd)
                child = os.open(part, flags, dir_fd=fd)
            here /= part
            os.close(fd)
            fd = child
            st = os.fstat(fd)
            if (st.st_uid not in (0,os.getuid()) or
                    (st.st_mode & 0o022 and not (st.st_uid == 0 and st.st_mode & stat.S_ISVTX))):
                raise Problem('unsafe_directory')
        if os.fstat(fd).st_uid != os.getuid():
            raise Problem('unsafe_directory')
        yield fd
    except OSError:
        raise Problem('unsafe_or_inaccessible_path') from None
    finally:
        os.close(fd)


@contextmanager
def locked(home):
    with directory(home) as fd:
        if fd is None:
            raise Problem('missing_home')
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Problem('setup_busy') from None
        yield


def _read(fd, name):
    try:
        file = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    except FileNotFoundError:
        return None
    with os.fdopen(file, 'rb') as src:
        st = os.fstat(src.fileno())
        if (not stat.S_ISREG(st.st_mode) or st.st_nlink != 1 or
                st.st_uid != os.getuid() or st.st_mode & 0o022):
            raise Problem('unsafe_file')
        data = src.read(1048577)
        if len(data) > 1048576:
            raise Problem('file_too_large')
        return data


def read(path):
    with directory(path.parent) as fd:
        return None if fd is None else _read(fd, path.name)


def replace(path, before, after, create_from=None):
    with directory(path.parent, create_from) as fd:
        if fd is None or _read(fd, path.name) != before:
            raise Problem('changed_since_preview')
        if after is None:
            os.unlink(path.name, dir_fd=fd)
            return
        if len(after) > 1048576:
            raise Problem('file_too_large')
        tmp = '.nocturn-' + secrets.token_hex(12)
        out = os.open(tmp, os.O_CREAT | os.O_WRONLY | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=fd)
        try:
            with os.fdopen(out, 'wb') as f:
                f.write(after)
                f.flush()
                os.fsync(f.fileno())
            if _read(fd, path.name) != before:
                raise Problem('changed_since_preview')
            if before is None:
                os.link(tmp, path.name, src_dir_fd=fd, dst_dir_fd=fd, follow_symlinks=False)
            else:
                os.replace(tmp, path.name, src_dir_fd=fd, dst_dir_fd=fd)
                tmp = None
        finally:
            if tmp:
                os.unlink(tmp, dir_fd=fd)
