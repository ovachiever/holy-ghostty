"""Own the Python test process's state before importing production helpers.

Canonical unittest discovery and individual test modules both import this
boundary. Explicit per-fixture HOME/database overrides still work normally.
Artifacts stay in .dev so a failed fixture's state can be inspected.
"""
import os
from pathlib import Path
import tempfile


ROOT = Path(__file__).resolve().parents[3]
BASE = ROOT / ".dev/host-link-test-homes"
BASE.mkdir(parents=True, exist_ok=True)
PROCESS_HOME = Path(tempfile.mkdtemp(prefix="python-", dir=BASE))


def environment(home, original=None):
    result = dict(os.environ if original is None else original)
    home = str(home)
    result.update(HOME=home, CFFIXED_USER_HOME=home, ZDOTDIR=home,
                  XDG_CONFIG_HOME=home + "/.config", XDG_CACHE_HOME=home + "/.cache",
                  XDG_STATE_HOME=home + "/.local/state", AGENT_DO_HOME=home + "/.agent-do")
    # An operator's explicit database/home override must not escape this root.
    for key in ("HOLY_HOST_STATE_DATABASE", "HOLY_CODEX_HOME", "CODEX_HOME", "CLAUDE_CONFIG_DIR"):
        result.pop(key, None)
    return result


os.environ.update(environment(PROCESS_HOME))
for _key in ("HOLY_HOST_STATE_DATABASE", "HOLY_CODEX_HOME", "CODEX_HOME", "CLAUDE_CONFIG_DIR"):
    os.environ.pop(_key, None)
