"""Verified helper loader with optional SHA-256 disk cache; Python 3.9+.

Wire:
- Full upload: b'HL1 ' + decimal source byte count + b' ' + lowercase SHA-256 + LF,
  then exactly that many UTF-8 source bytes, then the helper's protocol frames.
- Cached resume (when enabled): b'HL1 CACHED ' + lowercase SHA-256 + LF,
  verified against ~/.holy/cache/host-agent-<sha256>.py before compiling, then
  the helper's protocol frames.
The same buffered input object is handed to the helper as HOST_LINK_INPUT.
"""

import hashlib
import os
import re
import stat
import sys


# Fixed header grammar: prefix + uint64 decimal (20 digits) + space + SHA256 + LF.
HEADER_BYTES = len(b"HL1 ") + 20 + 1 + 64 + 1
HEADER_PATTERN = re.compile(rb"HL1 ([1-9][0-9]{0,19}) ([0-9a-f]{64})\n")
CACHED_HEADER_PATTERN = re.compile(rb"HL1 CACHED ([0-9a-f]{64})\n")
MAX_CACHED_HELPERS = 4


class BootstrapError(ValueError):
    pass


class CacheMissError(Exception):
    pass


def _cache_dir():
    return os.path.join(os.path.expanduser("~"), ".holy", "cache")


def _read_cached_source(digest, source_limit):
    path = os.path.join(_cache_dir(), "host-agent-" + digest + ".py")
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    except OSError:
        raise CacheMissError() from None
    try:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid()
                or info.st_size <= 0 or info.st_size > source_limit):
            raise CacheMissError()
        source = bytearray()
        while len(source) < info.st_size:
            block = os.read(fd, info.st_size - len(source))
            if not block:
                break
            source.extend(block)
    except OSError:
        raise CacheMissError() from None
    finally:
        os.close(fd)
    if hashlib.sha256(source).hexdigest() != digest:
        try:
            os.unlink(path)
        except OSError:
            pass
        raise CacheMissError()
    return source


def _write_cached_source(digest, source):
    try:
        cache_dir = _cache_dir()
        holy_dir = os.path.dirname(cache_dir)
        os.makedirs(holy_dir, mode=0o700, exist_ok=True)
        os.makedirs(cache_dir, mode=0o700, exist_ok=True)
        target_name = "host-agent-" + digest + ".py"
        target = os.path.join(cache_dir, target_name)
        tmp = os.path.join(cache_dir, "." + target_name + "." + str(os.getpid()) + ".tmp")
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600)
        try:
            view = memoryview(source)
            written = 0
            while written < len(view):
                written += os.write(fd, view[written:])
        finally:
            os.close(fd)
        os.replace(tmp, target)
        entries = []
        for entry in os.listdir(cache_dir):
            if entry.startswith("host-agent-") and entry.endswith(".py"):
                full = os.path.join(cache_dir, entry)
                try:
                    entries.append((os.lstat(full).st_mtime, entry, full))
                except OSError:
                    pass
        entries.sort(reverse=True)
        for _, entry, full in entries[MAX_CACHED_HELPERS:]:
            if entry != target_name:
                try:
                    os.unlink(full)
                except OSError:
                    pass
    except OSError:
        pass


def read_source(stream, source_limit, cache_enabled=False):
    if type(source_limit) is not int or source_limit <= 0:
        raise BootstrapError("invalid_source_policy")
    header = stream.readline(HEADER_BYTES + 1)
    if len(header) > HEADER_BYTES:
        raise BootstrapError("invalid_bootstrap_header")
    if cache_enabled:
        cached_match = CACHED_HEADER_PATTERN.fullmatch(header)
        if cached_match is not None:
            digest = cached_match.group(1).decode("ascii")
            source = _read_cached_source(digest, source_limit)
            try:
                text = source.decode("utf-8", errors="strict")
                code = compile(text, "<holy-host-helper>", "exec")
            except (UnicodeError, SyntaxError, ValueError):
                raise CacheMissError() from None
            return code, digest
    match = HEADER_PATTERN.fullmatch(header)
    if match is None:
        raise BootstrapError("invalid_bootstrap_header")
    length = int(match.group(1))
    if length > (1 << 64) - 1:
        raise BootstrapError("invalid_bootstrap_header")
    if length > source_limit:
        raise BootstrapError("bootstrap_source_too_large")
    # A read may return fewer bytes than requested. Never read ahead to EOF:
    # requests may already follow the source in this buffered stream.
    source = bytearray()
    while len(source) < length:
        block = stream.read(length - len(source))
        if not block:
            raise BootstrapError("truncated_bootstrap_source")
        source.extend(block)
    digest = match.group(2).decode("ascii")
    if hashlib.sha256(source).hexdigest() != digest:
        raise BootstrapError("bootstrap_digest_mismatch")
    try:
        text = source.decode("utf-8", errors="strict")
        code = compile(text, "<holy-host-helper>", "exec")
    except (UnicodeError, SyntaxError, ValueError):
        raise BootstrapError("invalid_helper_source") from None
    if cache_enabled:
        _write_cached_source(digest, source)
    return code, digest


def execute(stream, source_limit, cache_enabled=False):
    code, digest = read_source(stream, source_limit, cache_enabled=cache_enabled)
    namespace = {
        "__name__": "__main__",
        "__file__": "<holy-host-helper>",
        "HOST_LINK_INPUT": stream,
        "HOST_LINK_SOURCE_SHA256": digest,
    }
    exec(code, namespace)


def main():
    # The app supplies its bundled source bound in the fixed bootstrap command.
    # There is intentionally no unexplained production-size default here.
    try:
        cache_enabled = len(sys.argv) == 3 and sys.argv[2] == "cache"
        if len(sys.argv) not in (2, 3) or (len(sys.argv) == 3 and not cache_enabled) \
                or not sys.argv[1].isascii() or not sys.argv[1].isdigit():
            raise BootstrapError("invalid_source_policy")
        execute(sys.stdin.buffer, int(sys.argv[1]), cache_enabled=cache_enabled)
    except CacheMissError:
        print("holy_host_cache_miss", file=sys.stderr)
        return 75
    except BootstrapError as error:
        print("holy_host_bootstrap: " + str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
