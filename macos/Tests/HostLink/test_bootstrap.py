import hashlib
import importlib.util
import io
import json
import subprocess
import sys
import unittest
from pathlib import Path

import private_home  # Establish private state even when this module runs alone.


ROOT = Path(__file__).resolve().parents[3]
BOOTSTRAP = ROOT / "macos/Sources/HolyGhostty/Remote/HostLink/holy_host_bootstrap.py"
spec = importlib.util.spec_from_file_location("holy_host_bootstrap", BOOTSTRAP)
loader = importlib.util.module_from_spec(spec)
spec.loader.exec_module(loader)


def packet(source, following=b""):
    header = b"HL1 " + str(len(source)).encode() + b" " + hashlib.sha256(source).hexdigest().encode() + b"\n"
    return header + source + following


class ShortReads(io.BytesIO):
    def read(self, size=-1):
        return super().read(min(size, 1))


class BootstrapTests(unittest.TestCase):
    def test_exact_source_boundary_preserves_buffered_request_bytes(self):
        source = b"value = 'safe'\n"
        request = b'{"kind":"hello","text":"request bytes"}\n'
        stream = io.BufferedReader(io.BytesIO(packet(source, request)))
        code, digest = loader.read_source(stream, len(source))
        self.assertEqual(stream.readline(), request)
        self.assertEqual(digest, hashlib.sha256(source).hexdigest())
        namespace = {}
        exec(code, namespace)
        self.assertEqual(namespace["value"], "safe")

    def test_short_reads_do_not_truncate_or_consume_following_protocol(self):
        source = b"value = 42\n"
        stream = ShortReads(packet(source, b"NEXT\n"))
        loader.read_source(stream, len(source))
        self.assertEqual(stream.readline(), b"NEXT\n")

    def test_digest_failure_executes_no_source(self):
        source = b"raise RuntimeError('MUST NOT EXECUTE')\n"
        wire = packet(source).replace(hashlib.sha256(source).hexdigest().encode(), b"0" * 64, 1)
        with self.assertRaisesRegex(loader.BootstrapError, "digest_mismatch"):
            loader.execute(io.BytesIO(wire), len(source))

    def test_truncated_header_and_source_are_rejected(self):
        source = b"pass\n"
        wire = packet(source)
        for cut in range(len(wire)):
            with self.subTest(cut=cut), self.assertRaises(loader.BootstrapError):
                loader.read_source(io.BytesIO(wire[:cut]), len(source))

    def test_over_limit_source_is_refused_before_reading_source(self):
        source = b"pass\n"
        stream = io.BytesIO(packet(source))
        with self.assertRaisesRegex(loader.BootstrapError, "source_too_large"):
            loader.read_source(stream, len(source) - 1)
        self.assertEqual(stream.read(), source)

    def test_malformed_header_grammar_and_long_header_are_rejected(self):
        for header in [b"HL1 0 " + b"0" * 64 + b"\n", b"HL1 -1 x\n",
                       b"HL1 01 " + b"0" * 64 + b"\n", b"HL2 3 x\n",
                       b"HL1 " + b"9" * 1000 + b"\n", b"\xff\n",
                       b"HL1 99999999999999999999 " + b"0" * 64 + b"\n"]:
            with self.subTest(header=header[:25]), self.assertRaises(loader.BootstrapError):
                loader.read_source(io.BytesIO(header), 100)

    def test_invalid_utf8_syntax_and_null_source_are_rejected(self):
        for source in [b"\xff", b"x = (", b"\x00"]:
            with self.subTest(source=source), self.assertRaisesRegex(loader.BootstrapError, "invalid_helper_source"):
                loader.read_source(io.BytesIO(packet(source)), len(source))

    def test_missing_invalid_policy_is_rejected(self):
        for limit in [0, -1, True, None, "100"]:
            with self.subTest(limit=limit), self.assertRaisesRegex(loader.BootstrapError, "invalid_source_policy"):
                loader.read_source(io.BytesIO(b""), limit)

    def test_real_subprocess_bootstrap_hands_protocol_to_verified_helper(self):
        source = (
            b"import json\n"
            b"request = json.loads(HOST_LINK_INPUT.readline())\n"
            b"print(json.dumps({'echo': request, 'digest': HOST_LINK_SOURCE_SHA256}))\n"
        )
        query = {"kind": "hello", "text": "snow \u96ea\nquotes \""}
        result = subprocess.run([sys.executable, str(BOOTSTRAP), str(len(source))],
                                input=packet(source, json.dumps(query).encode() + b"\n"),
                                capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)
        reply = json.loads(result.stdout)
        self.assertEqual(reply["echo"], query)
        self.assertEqual(reply["digest"], hashlib.sha256(source).hexdigest())

    def test_real_subprocess_digest_failure_emits_no_protocol_or_source(self):
        source = b"print('SECRET_SOURCE_MUST_NOT_RUN')\n"
        wire = packet(source).replace(hashlib.sha256(source).hexdigest().encode(), b"0" * 64, 1)
        result = subprocess.run([sys.executable, str(BOOTSTRAP), str(len(source))],
                                input=wire, capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, b"")
        self.assertEqual(result.stderr, b"holy_host_bootstrap: bootstrap_digest_mismatch\n")

    def test_cached_helper_hits_verifies_sha256_and_self_heals_on_tampering(self):
        import os
        import tempfile
        source = (
            b"import json\n"
            b"request = json.loads(HOST_LINK_INPUT.readline())\n"
            b"print(json.dumps({'cached': request, 'digest': HOST_LINK_SOURCE_SHA256}))\n"
        )
        digest = hashlib.sha256(source).hexdigest()
        query = {"kind": "hello", "seq": 1}
        cached_wire = b"HL1 CACHED " + digest.encode("ascii") + b"\n" + json.dumps(query).encode() + b"\n"
        with tempfile.TemporaryDirectory(prefix="holy-bootstrap-cache-") as home:
            env = dict(os.environ, HOME=home)
            miss = subprocess.run([sys.executable, "-B", str(BOOTSTRAP), str(len(source)), "cache"],
                                  input=cached_wire, env=env, capture_output=True, timeout=10)
            self.assertEqual(miss.returncode, 75)
            self.assertEqual(miss.stderr, b"holy_host_cache_miss\n")

            populate = subprocess.run([sys.executable, "-B", str(BOOTSTRAP), str(len(source)), "cache"],
                                      input=packet(source, json.dumps(query).encode() + b"\n"),
                                      env=env, capture_output=True, timeout=10)
            self.assertEqual(populate.returncode, 0, populate.stderr)
            cache_file = Path(home) / ".holy" / "cache" / f"host-agent-{digest}.py"
            self.assertTrue(cache_file.is_file())

            hit = subprocess.run([sys.executable, "-B", str(BOOTSTRAP), str(len(source)), "cache"],
                                 input=cached_wire, env=env, capture_output=True, timeout=10)
            self.assertEqual(hit.returncode, 0, hit.stderr)
            self.assertEqual(json.loads(hit.stdout)["cached"], query)

            cache_file.write_bytes(b"raise RuntimeError('TAMPERED')\n")
            tampered = subprocess.run([sys.executable, "-B", str(BOOTSTRAP), str(len(source)), "cache"],
                                      input=cached_wire, env=env, capture_output=True, timeout=10)
            self.assertEqual(tampered.returncode, 75)
            self.assertEqual(tampered.stdout, b"")
            self.assertFalse(cache_file.exists())


if __name__ == "__main__":
    unittest.main()
