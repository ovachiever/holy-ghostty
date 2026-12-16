"""Headless regression tests for the quiet host's isolated CLI environment."""

import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent.parent
SPEC = importlib.util.spec_from_file_location("quiet_host", ROOT / "scripts/test-holy-quiet-host.py")
QUIET_HOST = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(QUIET_HOST)


class QuietHostEnvironmentTests(unittest.TestCase):
    def setUp(self):
        scratch = ROOT / ".dev"
        scratch.mkdir(exist_ok=True)
        self.temporary = tempfile.TemporaryDirectory(prefix="quiet-host-test-", dir=scratch)
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)

    def executable(self, directory, name="agent-do"):
        directory.mkdir(parents=True, exist_ok=True)
        path = directory / name
        path.write_text("#!/bin/sh\nprintf 'fixture CLI executed\\n'\n")
        path.chmod(0o700)
        return path

    def environment(self, search_path):
        return QUIET_HOST.test_home_environment(self.root / "home", search_path)

    def login_lookup(self, environment):
        return subprocess.check_output(
            ["/bin/zsh", "-lc", "command -v agent-do"],
            env=environment, cwd=self.root, text=True, timeout=10,
        ).strip()

    def test_login_shell_finds_and_executes_cli_outside_isolated_home(self):
        binary = self.executable(self.root / "operator/.local/bin")
        environment = self.environment(str(binary.parent))
        self.assertEqual(self.login_lookup(environment), str(binary))
        result = subprocess.check_output(
            ["/bin/zsh", "-lc", "agent-do"],
            env=environment, cwd=self.root, text=True, timeout=10,
        )
        self.assertEqual(result, "fixture CLI executed\n")

    def test_configuration_stays_isolated_and_unrelated_path_is_not_inherited(self):
        binary = self.executable(self.root / "operator/bin")
        unrelated = self.root / "unrelated"
        environment = self.environment(os.pathsep.join([str(unrelated), str(binary.parent)]))
        self.assertNotIn(str(unrelated), environment["PATH"].split(os.pathsep))
        home = str(self.root / "home")
        for key, value in environment.items():
            if key != "PATH":
                self.assertTrue(value == home or value.startswith(home + "/"), (key, value))
        for profile in (".zprofile", ".profile"):
            self.assertEqual((self.root / "home" / profile).stat().st_mode & 0o777, 0o600)

    def test_missing_cli_keeps_baseline_path(self):
        environment = self.environment(str(self.root / "absent"))
        self.assertEqual(environment["PATH"], "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")

    def test_nonexecutable_cli_is_not_exposed(self):
        binary = self.executable(self.root / "not-executable")
        binary.chmod(0o600)
        environment = self.environment(str(binary.parent))
        self.assertNotIn(str(binary.parent), environment["PATH"].split(os.pathsep))

    def test_symlink_keeps_command_name_directory(self):
        target = self.executable(self.root / "implementation", name="router")
        directory = self.root / "links"
        directory.mkdir()
        binary = directory / "agent-do"
        binary.symlink_to(target)
        self.assertEqual(self.login_lookup(self.environment(str(directory))), str(binary))

    def test_login_profiles_quote_tool_directory(self):
        binary = self.executable(self.root / "operator's tools $HOME")
        environment = self.environment(str(binary.parent))
        self.assertEqual(self.login_lookup(environment), str(binary))
        result = subprocess.check_output(
            ["/bin/sh", "-c", '. "$HOME/.profile"; command -v agent-do'],
            env=environment, cwd=self.root, text=True, timeout=10,
        ).strip()
        self.assertEqual(result, str(binary))


if __name__ == "__main__":
    unittest.main()
