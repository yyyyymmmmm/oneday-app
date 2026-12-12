"""Profile-scoped SSH key custody for authenticated dashboard routes only.

The native SSH backend needs a local OpenSSH identity file. Keep it under
both of Hermes' existing protection boundaries (vault, .ssh), never in a
workspace, agent tool, transcript or downloadable registry.
"""
from __future__ import annotations

import contextlib
import hashlib
import json
import os
import re
import secrets
import stat
from pathlib import Path


_MAX_BYTES = 64 * 1024
_ERROR = "SSH key unavailable"
_KEY_ID = re.compile(r"vps_(?:ssh|agent)-[A-Za-z0-9_-]{1,80}")


def _home():
    from hermes_constants import get_hermes_home
    return Path(get_hermes_home())


def _identity(text):
    # cryptography is provided by Hermes. No shell, argv or temp files.
    from cryptography.hazmat.primitives import serialization as ser
    if not isinstance(text, str) or not (1 <= len(text) <= _MAX_BYTES):
        raise ValueError(_ERROR)
    raw = (text.strip() + "\n").encode("ascii")
    if not raw.startswith(b"-----BEGIN ") or raw.count(b"-----BEGIN ") != 1:
        raise ValueError(_ERROR)
    load = (ser.load_ssh_private_key if raw.startswith(b"-----BEGIN OPENSSH PRIVATE KEY-----")
            else ser.load_pem_private_key)
    key = load(raw, password=None)
    public = key.public_key().public_bytes(ser.Encoding.OpenSSH, ser.PublicFormat.OpenSSH)
    normalized = key.private_bytes(ser.Encoding.PEM, ser.PrivateFormat.OpenSSH, ser.NoEncryption())
    return normalized, public.decode("ascii")


@contextlib.contextmanager
def _directory(create):
    import fcntl
    home = _home()
    if not home.is_absolute() or home == Path("/") or home.is_symlink():
        raise ValueError(_ERROR)
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    with contextlib.ExitStack() as scope:
        fd = os.open(home, flags)
        scope.callback(os.close, fd)
        path = home
        for name in ("vault", ".ssh", "hodie-v1"):
            path /= name
            if create:
                with contextlib.suppress(FileExistsError):
                    os.mkdir(name, mode=0o700, dir_fd=fd)
            try:
                fd = os.open(name, flags, dir_fd=fd)
            except FileNotFoundError:
                if create:
                    raise
                yield None, None
                return
            scope.callback(os.close, fd)
            st = os.fstat(fd)
            if st.st_uid != os.geteuid() or st.st_mode & (0o077 if name != "vault" else 0o022):
                raise ValueError(_ERROR)
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield fd, path


def _saved(fd, prefix):
    files = [f for f in os.listdir(fd) if f.startswith(prefix)]
    if not files:
        return None, None
    if len(files) != 1:
        raise ValueError(_ERROR)
    name = files[0]
    metadata = os.stat(name, dir_fd=fd, follow_symlinks=False)
    if not stat.S_ISREG(metadata.st_mode):
        raise ValueError(_ERROR)
    key_fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=fd)
    with os.fdopen(key_fd, "rb") as file:
        st = os.fstat(file.fileno())
        if (st.st_uid != os.geteuid() or not stat.S_ISREG(st.st_mode)
                or st.st_nlink != 1 or stat.S_IMODE(st.st_mode) != 0o600):
            raise ValueError(_ERROR)
        data = file.read(_MAX_BYTES + 1)
    if len(data) > _MAX_BYTES or name != prefix + hashlib.sha256(data).hexdigest():
        raise ValueError(_ERROR)
    return name, data


def _write(fd, prefix, body, old):
    name = prefix + hashlib.sha256(body).hexdigest()
    if name == old:
        return name
    tmp = ".pending-" + secrets.token_hex(16)
    key_fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=fd)
    try:
        with os.fdopen(key_fd, "wb") as file:
            os.fchmod(file.fileno(), 0o600)
            file.write(body)
            file.flush()
            os.fsync(file.fileno())
        os.link(tmp, name, src_dir_fd=fd, dst_dir_fd=fd, follow_symlinks=False)
        if old:
            try:
                os.unlink(old, dir_fd=fd)
            except Exception:
                os.unlink(name, dir_fd=fd)
                raise
    finally:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(tmp, dir_fd=fd)
    return name


def _operate(id, operation, private_key=None, target=None):
    if not isinstance(id, str) or not _KEY_ID.fullmatch(id) or os.name != "posix":
        raise ValueError(_ERROR)
    prefix = id + ".key."
    try:
        if operation == "save":
            body, public = _identity(private_key)
        with _directory(operation == "save") as (fd, directory):
            old, data = _saved(fd, prefix) if fd is not None else (None, None)
            target_prefix = id + ".target."
            name, blob = _saved(fd, target_prefix) if fd is not None else (None, None)
            if operation == "delete":
                if name:
                    os.unlink(name, dir_fd=fd)
                if old:
                    os.unlink(old, dir_fd=fd)
                return {"ok": True}
            if operation == "save":
                if not old or _identity(data.decode("ascii"))[1] != public:
                    old = _write(fd, prefix, body, old)
                    data = body
                    if name:
                        os.unlink(name, dir_fd=fd)
                        blob = None
            if not old:
                if operation == "target":
                    raise ValueError(_ERROR)
                return {"configured": False}
            _, public = _identity(data.decode("ascii"))
            result = {"configured": True, "path": str(directory / old), "public_key": public}
            if operation == "target":
                if target["public_key"] != public:
                    raise ValueError(_ERROR)
                blob = json.dumps(target, sort_keys=True).encode("ascii")
                _write(fd, target_prefix, blob, name)
            if blob:
                saved = json.loads(blob)
                if saved["public_key"] == public:
                    result.update({k: saved[k] for k in ("host", "port", "username")})
            return result
    except Exception:
        # Exception text from a key parser may contain input. Do not propagate it.
        raise ValueError(_ERROR) from None


def save_target(id, host, port, username, public_key):
    if not (isinstance(host, str) and re.fullmatch(r"[A-Za-z0-9:][A-Za-z0-9._:-]{0,252}", host)
            and isinstance(username, str) and re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]{0,127}", username)
            and type(port) is int and 1 <= port <= 65535):
        raise ValueError(_ERROR)
    return _operate(id, "target", target={
        "host": host, "port": port, "username": username, "public_key": public_key,
    })


def save_key(id, private_key):
    return _operate(id, "save", private_key)


def key_status(id):
    return _operate(id, "status")


def delete_key(id):
    return _operate(id, "delete")
