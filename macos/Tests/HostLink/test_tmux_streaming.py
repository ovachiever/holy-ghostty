"""Execute the production Swift source encoder on isolated tmux servers.

The desktop builder suite is app-hosted. This headless fixture compiles its
pure transport methods verbatim and executes the resulting shell pipeline,
including the real bundled journal program. It does not launch the app.
"""
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile
import time
import unittest
import uuid

from private_home import BASE, ROOT, environment, unlink_tmux_socket
from test_agent import agent


class SwiftTmuxStreamingTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.root = Path(tempfile.mkdtemp(prefix="swift-tmux-", dir=BASE))
        builder = (ROOT / "macos/Sources/HolyGhostty/Tmux/HolyTmuxCommandBuilder.swift").read_text()
        # Compile the actual pure methods, not a test implementation of escaping.
        helpers = builder[builder.index("enum HolyTmuxCommandBuilder {"):builder.index("    /// A saved launch")]
        quoting = builder[builder.index("    private static func shellCommand("):builder.index("\nprivate extension String")]
        source = cls.root / "main.swift"
        source.write_text("import Foundation\n" + helpers + quoting + r"""
let request = try JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile()) as! [String: Any]
let words = request["words"] as! [String]
let prefix = request["prefix"] as! [String]
let command = HolyTmuxCommandBuilder.tmuxSourceCommand(tmuxPrefix: prefix, startServer: true, command: words)
let result: [String: Any] = ["command": command, "encoded": words.map(HolyTmuxCommandBuilder.tmuxSourceWord)]
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: result))
""")
        cls.executable = cls.root / "source-transport"
        subprocess.run(["/usr/bin/xcrun", "swiftc", str(source), "-o", str(cls.executable)],
                       check=True, capture_output=True, timeout=60)

    def generate(self, words, prefix):
        result = subprocess.run([str(self.executable)], input=json.dumps(dict(words=words, prefix=prefix)),
                                text=True, capture_output=True, timeout=10, check=True)
        value = json.loads(result.stdout)
        self.assertEqual(value["encoded"], [agent.tmux_source_word(word) for word in words])
        return value["command"]

    def test_swift_encoder_matches_python_for_all_controls_and_unicode(self):
        self.generate([chr(i) for i in range(128)] + ["", "λ café 🐚", "\n    block\n\tindent"], ["tmux"])

    def test_cold_server_creation_streams_real_journal_through_both_shells(self):
        tmux = shutil.which("tmux")
        self.assertIsNotNone(tmux)
        journal = (ROOT / "macos/Sources/HolyGhostty/Remote/HostLink/holy_host_journal.py").read_text()
        self.assertGreater(len(journal.encode()), 18000)
        for shell in ("/bin/sh", "/bin/zsh"):
            with self.subTest(shell=shell):
                home = Path(tempfile.mkdtemp(prefix="local-create-", dir=self.root))
                env = environment(home)
                for key in ("TMUX", "TMUX_PANE", "TMUX_TMPDIR"):
                    env.pop(key, None)
                socket = "holy-verify-mn-29d6aa-" + uuid.uuid4().hex[:12]
                prefix = [tmux, "-L", socket, "-f", "/dev/null"]
                marker = home / "pane-output.txt"
                payload = "café λ ' \" $HOME ~ \\ \n    preserved indentation\t"
                program = "if True:\n    from pathlib import Path\n    Path(%r).write_text(%r)\n" % (str(marker), payload)
                mirror = shlex.join(["python3", "-c", journal + "\njournal_main()\n", "sync",
                                     str(home / "host.sqlite3"), json.dumps(["tmux"]), "5.0", ""])
                preamble = "tmux set-option -pq -t \"$TMUX_PANE\" @holy_agent_state_owner_v1 holy || exit 1; "
                preamble += "tmux set-option -pq -t \"$TMUX_PANE\" @holy_runtime shell || exit 1; "
                bootstrap = "sh -lc " + shlex.quote(preamble + mirror + " || true; "
                    + shlex.join(["python3", "-c", program]) + "; exec /bin/sleep 300")
                self.assertGreater(len(bootstrap.encode()), 18500)
                command = self.generate(["new-session", "-d", "-s", "creation", "-c", str(home), bootstrap], prefix)
                try:
                    result = subprocess.run([shell, "-lc", "unset TMUX TMUX_PANE TMUX_TMPDIR; " + command],
                                            env=env, text=True, capture_output=True, timeout=15)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertNotIn("command too long", result.stderr)
                    deadline = time.monotonic() + 5
                    while not marker.exists() and time.monotonic() < deadline:
                        time.sleep(.01)
                    capture = subprocess.check_output(prefix + ["capture-pane", "-p", "-t", "=creation:"], env=env, text=True)
                    self.assertNotIn("IndentationError", capture)
                    self.assertNotIn("mirror failed", capture)
                    self.assertEqual(marker.read_text(), payload)
                    self.assertTrue((home / "host.sqlite3").exists())
                    facts = subprocess.check_output(prefix + ["display-message", "-p", "-t", "=creation:",
                        "#{pane_dead}|#{pane_current_path}|#{@holy_agent_state_owner_v1}"], env=env, text=True).strip()
                    self.assertEqual(facts, "0|" + str(home) + "|holy")
                finally:
                    subprocess.run(prefix + ["kill-server"], env=env, capture_output=True, timeout=5)
                    unlink_tmux_socket(socket, env)
