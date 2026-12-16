#!/usr/bin/env python3
"""Execution-host roster (`holy-roster/1`) and explicit worker worktree operations.

The implementation is the bundled Host Link module `holy_host_reap.py`, the
same file Holy runs locally and through the helper's `roster.reap` read. It
executes here in this module's own namespace, so this CLI and Holy's Sweep
Done Workers sheet can never disagree about a verdict. Default output is read-only;
--worktree-action prepare|rollback|prune shares Holy's guarded lifecycle.
"""
from pathlib import Path

HOLY_REAP_SOURCE = Path(__file__).resolve().parents[1] / "macos/Sources/HolyGhostty/Remote/HostLink"
_IMPLEMENTATION = HOLY_REAP_SOURCE / "holy_host_reap.py"
exec(compile(_IMPLEMENTATION.read_text(), str(_IMPLEMENTATION), "exec"))
