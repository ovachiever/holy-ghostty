"""Verified in-memory helper loader; Python 3.9+, no remote installation.

Wire: b'HL1 ' + decimal source byte count + b' ' + lowercase SHA-256 + LF,
then exactly that many UTF-8 source bytes, then the helper's protocol frames.
The same buffered input object is handed to the helper as HOST_LINK_INPUT.
"""

import hashlib
import re
import sys


# Fixed header grammar: prefix + uint64 decimal (20 digits) + space + SHA256 + LF.
HEADER_BYTES = len(b"HL1 ") + 20 + 1 + 64 + 1
HEADER_PATTERN = re.compile(rb"HL1 ([1-9][0-9]{0,19}) ([0-9a-f]{64})\n")


class BootstrapError(ValueError):
    pass


def read_source(stream, source_limit):
    if type(source_limit) is not int or source_limit <= 0:
        raise BootstrapError("invalid_source_policy")
    header = stream.readline(HEADER_BYTES + 1)
    match = HEADER_PATTERN.fullmatch(header)
    if match is None or len(header) > HEADER_BYTES:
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
    return code, digest


def execute(stream, source_limit):
    code, digest = read_source(stream, source_limit)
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
        if len(sys.argv) != 2 or not sys.argv[1].isascii() or not sys.argv[1].isdigit():
            raise BootstrapError("invalid_source_policy")
        execute(sys.stdin.buffer, int(sys.argv[1]))
    except BootstrapError as error:
        print("holy_host_bootstrap: " + str(error), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
