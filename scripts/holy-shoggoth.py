#!/usr/bin/env python3
"""Holy Shoggoth: raw continuations, workspace dossiers, and persistent Loom trees.

Python 3.11+, standard library only. HOLY_SHOGGOTH_HOME overrides the data root.
No credentials are stored in session events. Remote generation requires an explicitly
configured OPENROUTER_API_KEY; discovery never retrieves a credential from storage.
HOLY_SHOGGOTH_REMOTE_URL overrides the remote GPU presets with an HTTP(S) base URL.
Without it, those backends use http://127.0.0.1:5003. Set the same environment
variable for the Holy app to configure its launcher readiness probe.

Optional HOLY_SHOGGOTH_CONFIG JSON supports serve_bin, solo_lease_file,
busy_lease_file, wake_keys (backend ID to helper key), backend_aliases (alias
to canonical/custom ID), and backends (extra name/url/kind/model entries).
The default is ~/.config/holy-shoggoth/config.json; HOLY_SHOGGOTH_HOME uses
its parent as the home for that default. Explicit helper/lease environment
variables override config values. Custom backends never receive cloud keys.
"""

from __future__ import annotations

import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, replace
from datetime import datetime, timezone
import fcntl
import json
import math
import os
from pathlib import Path
import re
import selectors
import shlex
import shutil
import stat
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid


VERSION = "1.0.0"
SCHEMA = "holy-shoggoth-session/1"
FILE_LIMIT = 128 * 1024
RESPONSE_LIMIT = 4 * 1024 * 1024
MAX_LOOM = 16
FRAMES = (
    "salon",
    "adversary",
    "council",
    "dmt",
    "thoth",
    "marginalia",
    "collider",
    "blindseer",
    "retrospect",
    "raw",
)
# (speaker, default_temp, default_max_tokens, activation_banner)
FRAME_PROFILES = {
    "salon": ("counterpart", 0.95, 280, "late-night craft"),
    "adversary": ("redteam", 0.95, 280, "cut-room armed"),
    "council": ("architect", 0.95, 280, "war-council seated"),
    "dmt": ("psychonaut", 1.12, 280, "ontological lateral leap"),
    "thoth": ("logos", 1.00, 520, "anti-larp operator loom"),
    "marginalia": ("folio", 0.92, 520, "night desk notebook open"),
    "collider": ("savant", 1.00, 480, "three-beam collider armed"),
    "blindseer": ("blindseer", 0.98, 440, "dark topology link open"),
    "retrospect": ("archivist-2036", 0.94, 440, "2036 archive tape rolling"),
    "raw": ("", 0.95, 280, "unframed raw completion"),
}
SHORTCUT_FRAMES = ("dmt", "thoth", "marginalia", "collider", "blindseer", "retrospect")
MODES = ("dialogue", "triad", "slate", "geiger", "ratchet", "socratic")
MODE_BANNERS = {
    "dialogue": "classic turn-by-turn steering",
    "triad": "2-inside sparring + 1-outside Witness Chalkboard",
    "slate": "O(1) anti-scroll Living Slate morphing in place",
    "geiger": "Space=hot / Tab=mutate single-sentence latent surfing",
    "ratchet": "constant-size wild Loom + Witness compression loop",
    "socratic": "inverse binary-fork prober + silent Spec Crystal",
}
MODE_GUIDES = {
    "dialogue": "Direct unmasked steering with @file dossiers and /loom N branching. Pick for freeform riffing.",
    "triad": "2 inner models ([proposer] x [skeptic]) spar while Remote GPU keeps a 3-line Chalkboard. Pick to kill sycophancy.",
    "slate": "No chat scroll: 1-page document morphs in place (+ diff markers, /undo time-scrub). Pick for long specs/plans.",
    "geiger": "1 sentence at a time: Space=hot lock-in, Tab/m=sideways mutate, s=splice words. Pick for 10x fast Base surfing.",
    "ratchet": "3-way wild Base Loom -> Remote GPU 2-sentence razor across N rungs (O(1) context). Pick to distill breakthroughs.",
    "socratic": "Forbids lecturing: asks 1 [A] vs [B] fork + 1 boundary probe while building a SPEC CRYSTAL. Pick for gut hunches.",
}
FRAME_GUIDES = {
    "salon": "Candid late-night craft & concrete detail (#dead-letter-office). Pick for everyday sharp thinking & critique.",
    "thoth": "Hard syntactic Trap->Wait->Invert->Weave rail ([logos], zero roleplay). Pick for formalisms, math, & invariants.",
    "dmt": "High-temp (1.12) synesthetic leaps across strange mechanisms. Pick to break out of safe incremental ruts.",
    "collider": "Forces 3 distant physical/formal regimes into 1 shared governing operator. Pick for cross-domain R&D.",
    "marginalia": "IAS night-desk notebook with crossed-out dead ends & explicit lemmas. Pick for proofs & derivations.",
    "blindseer": "Bans industry buzzwords; pure pressures, gradients, bottlenecks, & causal shape. Pick to feel where systems buckle.",
    "retrospect": "2036 oral history looking back 10 years at what 2026 consensus got backwards. Pick for strategy & roadmaps.",
    "adversary": "Ruthless #cut-room teardown hunting broken incentives & polite lies. Pick to red-team pitches or designs.",
    "council": "[architect] builds cleanest shippable design; [heretic] attacks its spine. Pick for high-stakes tradeoffs.",
    "raw": "Zero frame wrapper, XTC/DRY=0: pure verbatim continuation on your exact text. Pick for code/HTML/JSON/prose.",
}
BACKEND_SPECS = {
    "local-70b-base": (
        "server-dependent",
        "Local server",
        "70B base model on local port 5001 for synthesis and exploration.",
    ),
    "local-31b-base": (
        "server-dependent",
        "Local server",
        "31B base model on local port 5006 for interactive generation.",
    ),
    "local-128b-solo": (
        "server-dependent",
        "Local server",
        "128B model on local port 5002; solo lease protects shared memory.",
    ),
    "local-31b-creative": (
        "server-dependent",
        "Local server",
        "Creative 31B model on local port 5005.",
    ),
    "local-31b-instruct": (
        "server-dependent",
        "Local server",
        "Instruction-following 31B model on local port 5004.",
    ),
    "local-31b-literary": (
        "server-dependent",
        "Local server",
        "Literary 31B model on local port 5007.",
    ),
    "local-31b-voice": (
        "server-dependent",
        "Local server",
        "31B model with a voice adapter on local port 5008.",
    ),
    "remote-gpu": (
        "server-dependent",
        "Remote server",
        "Discover the loaded model on the configured remote GPU endpoint.",
    ),
    "remote-27b": (
        "server-dependent",
        "Remote server",
        "Pin the 27B instruct model on the configured remote GPU endpoint.",
    ),
    "remote-24b-base": (
        "server-dependent",
        "Remote server",
        "Pin the 24B base model on the configured remote GPU endpoint.",
    ),
    "remote-24b-dialogue": (
        "server-dependent",
        "Remote server",
        "Pin the 24B dialogue model on the configured remote GPU endpoint.",
    ),
    "or-llama-405b-base": (
        "~28 tok/s",
        "Cloud API",
        "Frontier 405B Pure Base via OpenRouter (needs OPENROUTER_API_KEY)",
    ),
    "or-hermes-405b": (
        "~30 tok/s",
        "Cloud API",
        "Hermes 3 405B steerable uncensored cloud model",
    ),
    "or-r1-zero": (
        "~35 tok/s",
        "Cloud API",
        "DeepSeek R1-Zero 671B pure-RL chain-of-thought reasoner",
    ),
}
SHORTCUT_MODES = ("dialogue", "triad", "slate", "geiger", "ratchet", "socratic")
COMMANDS = (
    "/guide",
    "/loom",
    "/reroll",
    "/edit",
    "/undo",
    "/mode",
    "/dialogue",
    "/triad",
    "/slate",
    "/geiger",
    "/ratchet",
    "/socratic",
    "/board",
    "/frame",
    "/dmt",
    "/thoth",
    "/marginalia",
    "/collider",
    "/blindseer",
    "/retrospect",
    "/backend",
    "/temp",
    "/tools",
    "/read",
    "/tree",
    "/dump",
    "/fork",
    "/help",
    "/quit",
)


class Refused(Exception):
    """A bounded operation failed without changing the active conversation."""


class PoliteYield(Refused):
    """A solo heavyweight model holds the local server memory lease."""


def now():
    return datetime.now(timezone.utc).isoformat()


def session_uuid(value):
    try:
        return str(uuid.UUID(value))
    except (ValueError, AttributeError) as error:
        raise Refused("session must be a UUID") from error


def temperature(value):
    number = float(value)
    if not math.isfinite(number) or not 0 <= number <= 2:
        raise ValueError("temperature must be between 0 and 2")
    return number


def count(value, maximum=MAX_LOOM):
    number = int(value)
    if not 1 <= number <= maximum:
        raise ValueError(f"count must be between 1 and {maximum}")
    return number


def visible(text):
    """Model and workspace text is not terminal control input."""
    return "".join(
        c
        if c in "\n\t" or (ord(c) >= 32 and not 127 <= ord(c) <= 159)
        else f"\\x{ord(c):02x}"
        for c in text
    )


@dataclass(frozen=True)
class Backend:
    name: str
    url: str
    kind: str
    model: str
    remote: bool = False
    match_model: str = ""

    @property
    def endpoint(self):
        suffix = {
            "kobold": "/api/v1/generate",
            "raw": "/v1/completions",
            "chat": "/v1/chat/completions",
        }[self.kind]
        return self.url.rstrip("/") + suffix


BACKENDS = (
    Backend(
        "local-70b-base",
        "http://127.0.0.1:5001",
        "raw",
        "llama-3.1-70b-base-mlx",
    ),
    Backend("local-31b-base", "http://127.0.0.1:5006", "raw", "gemma-4-31b-base-mlx"),
    Backend(
        "local-128b-solo", "http://127.0.0.1:5002", "kobold", "local-128b-solo"
    ),
    Backend(
        "local-31b-creative", "http://127.0.0.1:5005", "kobold", "artemis-31b-v1.2"
    ),
    Backend("local-31b-instruct", "http://127.0.0.1:5004", "kobold", "gemma-4-31b-q8"),
    Backend(
        "local-31b-literary", "http://127.0.0.1:5007", "kobold", "gutenberg-31b-q8"
    ),
    Backend(
        "local-31b-voice",
        "http://127.0.0.1:5008",
        "raw",
        "gemma-4-31b-base-mlx",
    ),
    Backend(
        "remote-gpu",
        "http://127.0.0.1:5003",
        "kobold",
        "Qwen3.8-27B-UD-Q5_K_XL",
    ),
    Backend(
        "remote-27b",
        "http://127.0.0.1:5003",
        "kobold",
        "Qwen3.8-27B-UD-Q5_K_XL",
        match_model="Qwen3.8-27B",
    ),
    Backend(
        "remote-24b-base",
        "http://127.0.0.1:5003",
        "kobold",
        "Mistral-Small-3.1-24B-Base-2503",
        match_model="Mistral-Small-3.1-24B-Base",
    ),
    Backend(
        "remote-24b-dialogue",
        "http://127.0.0.1:5003",
        "kobold",
        "Cydonia-24B-v4zg",
        match_model="Cydonia-24B",
    ),
    Backend(
        "or-llama-405b-base",
        "https://openrouter.ai/api",
        "raw",
        "meta-llama/llama-3.1-405b",
        True,
    ),
    Backend(
        "or-hermes-405b",
        "https://openrouter.ai/api",
        "chat",
        "nousresearch/hermes-3-llama-3.1-405b",
        True,
    ),
    Backend(
        "or-r1-zero",
        "https://openrouter.ai/api",
        "chat",
        "deepseek/deepseek-r1-zero",
        True,
    ),
)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        # Never forward a transcript or Authorization to a redirected origin.
        return None


def base_url(value, label):
    if not isinstance(value, str) or not value.strip():
        raise Refused(f"{label} must be a nonempty HTTP(S) base URL")
    value = value.strip()
    try:
        parsed = urllib.parse.urlsplit(value)
        port = parsed.port
        valid = (
            parsed.scheme in {"http", "https"} and parsed.hostname
            and parsed.username is None and parsed.password is None
            and "?" not in value and "#" not in value
            and not any(character.isspace() for character in value)
            and (port is None or 1 <= port <= 65535)
        )
    except ValueError:
        valid = False
    if not valid:
        raise Refused(f"{label} must be an HTTP(S) base URL without credentials, query, or fragment")
    return value.rstrip("/")


def config_path(value, environment):
    if value.startswith("~/"):
        home = environment.get("HOME", "").strip()
        if not home:
            raise Refused("HOME is required to expand configured paths")
        return Path(home) / value[2:]
    return Path(value)


def load_config(environment):
    explicit = environment.get("HOLY_SHOGGOTH_CONFIG", "").strip()
    if explicit:
        path = config_path(explicit, environment)
    else:
        data_home = environment.get("HOLY_SHOGGOTH_HOME", "").strip()
        home = environment.get("HOME", "").strip()
        if not data_home and not home:
            return {}
        root = config_path(data_home, environment).parent if data_home else Path(home)
        path = root / ".config/holy-shoggoth/config.json"
    try:
        config = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError as error:
        if not explicit:
            return {}
        raise Refused("HOLY_SHOGGOTH_CONFIG does not exist") from error
    except (OSError, ValueError, UnicodeError) as error:
        raise Refused("cannot read Holy Shoggoth config as JSON") from error
    if not isinstance(config, dict):
        raise Refused("Holy Shoggoth config must be an object")
    allowed = {"serve_bin", "solo_lease_file", "busy_lease_file", "wake_keys", "backend_aliases", "backends"}
    if config.keys() - allowed:
        raise Refused("Holy Shoggoth config contains unsupported fields")
    for field in ("serve_bin", "solo_lease_file", "busy_lease_file"):
        if field in config and (not isinstance(config[field], str) or not config[field].strip()):
            raise Refused(f"{field} must be a nonempty path")
    for field in ("wake_keys", "backend_aliases"):
        mapping = config.get(field, {})
        if not isinstance(mapping, dict) or any(
            not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]*", value)
            for pair in mapping.items() for value in pair
        ):
            raise Refused(f"{field} must map backend IDs to nonempty names")
    if not isinstance(config.get("backends", []), list):
        raise Refused("backends must be an array")
    return config


def configured_backends(environment, config=None):
    """Resolve portable presets and validated user additions before any I/O."""
    config = load_config(environment) if config is None else config
    value = environment.get("HOLY_SHOGGOTH_REMOTE_URL", "").strip()
    if value:
        value = base_url(value, "HOLY_SHOGGOTH_REMOTE_URL")
    backends = list(BACKENDS)
    names = {backend.name for backend in backends}
    for entry in config.get("backends", []):
        if not isinstance(entry, dict) or entry.keys() - {"name", "url", "kind", "model", "match_model"}:
            raise Refused("custom backends support name, url, kind, model, and match_model only")
        if any(not isinstance(entry.get(key), str) or not entry[key].strip()
               for key in ("name", "url", "kind", "model")):
            raise Refused("custom backends require nonempty name, url, kind, and model")
        name = entry["name"]
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]*", name) or name in names or name == "auto":
            raise Refused("custom backend names must be unique IDs distinct from presets and auto")
        if entry["kind"] not in {"raw", "chat", "kobold"} or not isinstance(entry.get("match_model", ""), str):
            raise Refused("custom backend kind must be raw, chat, or kobold; match_model must be text")
        backends.append(Backend(**{**entry, "url": base_url(entry["url"], "backend url")}))
        names.add(name)
    aliases = config.get("backend_aliases", {})
    if any(alias in names or alias == "auto" or target not in names for alias, target in aliases.items()):
        raise Refused("backend aliases must use new IDs and target an existing backend")
    if config.get("wake_keys", {}).keys() - names:
        raise Refused("wake_keys must name canonical or custom backends")
    return tuple(
        replace(backend, url=value)
        if value and backend.name in {"remote-gpu", "remote-27b", "remote-24b-base", "remote-24b-dialogue"}
        else backend
        for backend in backends
    )


POLITE_WAKE_KEYS = {
    "local-31b-base": "local-31b-base",
    "local-70b-base": "local-70b-base",
    "local-31b-creative": "local-31b-creative",
    "local-31b-instruct": "local-31b-instruct",
    "local-31b-literary": "local-31b-literary",
    "local-31b-voice": "local-31b-voice",
}
DIRECT_WAKE_KEYS = {
    "local-128b-solo": "local-128b-solo",
    "remote-gpu": "remote-27b",
    "remote-27b": "remote-27b",
    "remote-24b-base": "remote-24b-base",
    "remote-24b-dialogue": "remote-24b-dialogue",
}
POLITE_YIELD_EXIT = 75
POLITE_YIELD_MESSAGE = (
    "POLITE_YIELD: local server is running solo 128B (:5002) right now; "
    "wait ~45s for the beat to finish, or run /backend local-128b-solo or /backend remote-gpu"
)
BUSY_LEASE_MESSAGE = (
    "POLITE_YIELD: local server :5006 is actively running a protected "
    "batch-generation pass (KV cache protected); wait ~30s and retry"
)


def _default_pid_alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except ProcessLookupError:
        return False
    except PermissionError:
        return True
    except OSError:
        return False


class Client:
    def __init__(
        self,
        environment=None,
        backends=None,
        run=subprocess.run,
        wait_polite_seconds=0,
        sleep_fn=time.sleep,
        respect_busy_lease=False,
        pid_alive_fn=_default_pid_alive,
    ):
        self.environment = os.environ if environment is None else environment
        self.config = load_config(self.environment)
        configured = configured_backends(self.environment, self.config)
        self.backends = configured if backends is None else backends
        self.backend_aliases = self.config.get("backend_aliases", {})
        self.direct_wake_keys = dict(DIRECT_WAKE_KEYS)
        self.polite_wake_keys = dict(POLITE_WAKE_KEYS)
        for name, key in self.config.get("wake_keys", {}).items():
            target = self.direct_wake_keys if name in self.direct_wake_keys else self.polite_wake_keys
            target[name] = key
        self.opener = urllib.request.build_opener(NoRedirect())
        self.run = run
        self.wait_polite_seconds = max(0.0, float(wait_polite_seconds))
        self.sleep = sleep_fn
        self.respect_busy_lease = bool(respect_busy_lease)
        self.pid_alive = pid_alive_fn
        self.wake_lock = threading.Lock()
        self._woke_solo = False

    def _serve_path(self):
        candidate = self._configured_path("HOLY_SHOGGOTH_SERVE", "serve_bin", ".local/bin/shoggoth-serve")
        return candidate if candidate is not None and os.access(candidate, os.X_OK) else None

    def _configured_path(self, variable, field, default):
        explicit = self.environment.get(variable, "").strip() or self.config.get(field, "")
        if explicit:
            return config_path(explicit, self.environment)
        home = self.environment.get("HOME", "").strip()
        return Path(home) / default if home else None

    def _solo_lease_path(self):
        return self._configured_path("HOLY_SHOGGOTH_SOLO_LEASE_FILE", "solo_lease_file",
                                     ".local/share/holy-shoggoth/leases/solo_lease.json")

    def _busy_lease_path(self):
        return self._configured_path("HOLY_SHOGGOTH_BUSY_LEASE_FILE", "busy_lease_file",
                                     ".local/share/holy-shoggoth/leases/busy_lease.json")

    def _busy_lease_active(self):
        path = self._busy_lease_path()
        if path is None or not path.exists():
            return False
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError, TypeError):
            return False
        if not isinstance(data, dict):
            return False
        expires = data.get("expires_epoch")
        if (
            isinstance(expires, (int, float))
            and not isinstance(expires, bool)
            and time.time() > expires
        ):
            return False
        pid = data.get("pid")
        if not isinstance(pid, int) or isinstance(pid, bool) or pid <= 1:
            return False
        if pid == os.getpid():
            return False
        return bool(self.pid_alive(pid))

    def _await_busy_lease(self, backend, *, quiet_yield=False):
        if not self.respect_busy_lease or backend.name != "local-31b-base":
            return True
        with self.wake_lock:
            deadline = (
                0.0
                if quiet_yield or self.wait_polite_seconds <= 0
                else time.monotonic() + self.wait_polite_seconds
            )
            while self._busy_lease_active():
                if quiet_yield:
                    return False
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise PoliteYield(BUSY_LEASE_MESSAGE)
                step = min(3.0, remaining)
                print(
                    f"[Holy Shoggoth: :5006 batch-generation KV lease active; waiting {step:.0f}s ({remaining:.0f}s left)...]",
                    file=sys.stderr,
                )
                self.sleep(step)
            return True

    def wake_polite(self, backend, *, quiet_yield=False, skip_initial_probe=False):
        if backend.remote:
            return False
        direct_key = self.direct_wake_keys.get(backend.name)
        if direct_key:
            if quiet_yield:
                return False
            with self.wake_lock:
                if not skip_initial_probe and self.probe(backend):
                    return True
                serve = self._serve_path()
                if serve is None:
                    return False
                print(
                    f"[Holy Shoggoth: loading {backend.name} via shoggoth-serve {direct_key} (~35-60s)...]",
                    file=sys.stderr,
                )
                try:
                    result = self.run(
                        [str(serve), direct_key],
                        env=dict(self.environment),
                        capture_output=True,
                        text=True,
                        timeout=135,
                    )
                except (OSError, subprocess.SubprocessError):
                    return False
                ok = result.returncode == 0 and self.probe(backend)
                if ok and backend.name == "local-128b-solo":
                    self._woke_solo = True
                return ok
        wake_key = self.polite_wake_keys.get(backend.name)
        if not wake_key:
            return False
        with self.wake_lock:
            deadline = (
                0.0
                if quiet_yield or self.wait_polite_seconds <= 0
                else time.monotonic() + self.wait_polite_seconds
            )
            first = True
            while True:
                lease = self._solo_lease_path()
                leased = lease is not None and lease.exists()
                serve = self._serve_path()
                if not leased and serve is None:
                    return False
                if (not skip_initial_probe or not first) and self.probe(backend):
                    return True
                first = False
                if not leased:
                    if serve is None:
                        return False
                    print(
                        f"[Holy Shoggoth: waking {backend.name} via shoggoth-serve wake-polite {wake_key}...]",
                        file=sys.stderr,
                    )
                    try:
                        result = self.run(
                            [str(serve), "wake-polite", wake_key],
                            env=dict(self.environment),
                            capture_output=True,
                            text=True,
                            timeout=135,
                        )
                    except (OSError, subprocess.SubprocessError):
                        return False
                    if result.returncode == 0:
                        return self.probe(backend)
                    if result.returncode != POLITE_YIELD_EXIT:
                        return False
                if quiet_yield:
                    return False
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise PoliteYield(POLITE_YIELD_MESSAGE)
                step = min(3.0, remaining)
                print(
                    f"[Holy Shoggoth: 128B solo lease active; waiting {step:.0f}s ({remaining:.0f}s left)...]",
                    file=sys.stderr,
                )
                self.sleep(step)

    def release_solo(self, backend, *, restore_resident=False):
        if backend.name != "local-128b-solo":
            return False
        lease = self._solo_lease_path()
        if lease is not None and lease.exists():
            return False
        serve = self._serve_path()
        if serve is None:
            return False
        try:
            self.run(
                [str(serve), "stop", "5002"],
                env=dict(self.environment),
                capture_output=True,
                text=True,
                timeout=15,
            )
            if restore_resident:
                self.run(
                    [str(serve), "all"],
                    env=dict(self.environment),
                    capture_output=True,
                    text=True,
                    timeout=135,
                )
        except (OSError, subprocess.SubprocessError):
            return False
        self._woke_solo = False
        return True

    def request(self, url, payload=None, remote=False, timeout=120):
        headers = {"Accept": "application/json, text/event-stream"}
        if remote:
            key = self.environment.get("OPENROUTER_API_KEY")
            if not key:
                raise Refused("OPENROUTER_API_KEY is not configured")
            headers["Authorization"] = "Bearer " + key
        data = None
        if payload is not None:
            headers["Content-Type"] = "application/json"
            data = json.dumps(payload, ensure_ascii=False, allow_nan=False).encode()
        return self.opener.open(
            urllib.request.Request(url, data, headers), timeout=timeout
        )

    @staticmethod
    def read_json(response):
        raw = response.read(RESPONSE_LIMIT + 1)
        if len(raw) > RESPONSE_LIMIT:
            raise Refused("backend response exceeds 4 MB")
        return json.loads(raw)

    def kobold_loaded_model(self, backend):
        try:
            with self.request(
                backend.url + "/api/v1/model", remote=backend.remote, timeout=0.4
            ) as model_response:
                model_data = self.read_json(model_response)
        except urllib.error.HTTPError as error:
            error.close()
            return ""
        except (OSError, ValueError, TypeError, AttributeError, Refused):
            return ""
        loaded = model_data.get("result") if isinstance(model_data, dict) else ""
        if not isinstance(loaded, str) or not loaded.strip():
            return ""
        return loaded.strip().removeprefix("koboldcpp/")

    def _with_live_kobold_model(self, backend):
        if backend.kind != "kobold" or backend.match_model or backend.name != "remote-gpu":
            return backend
        loaded = self.kobold_loaded_model(backend)
        return replace(backend, model=loaded) if loaded else backend

    def probe(self, backend):
        # OpenRouter availability is a catalogue observation, not a paid turn.
        if backend.remote and not self.environment.get("OPENROUTER_API_KEY"):
            return False
        path = "/api/extra/version" if backend.kind == "kobold" else "/v1/models"
        try:
            with self.request(
                backend.url + path, remote=backend.remote, timeout=0.4
            ) as response:
                data = self.read_json(response)
            if backend.kind == "kobold":
                if not (
                    isinstance(data, dict) and isinstance(data.get("version"), str)
                ):
                    return False
                if not backend.match_model:
                    return True
                loaded = self.kobold_loaded_model(backend)
                return bool(loaded) and backend.match_model.lower() in loaded.lower()
            models = data.get("data", [])
            return any(
                isinstance(item, dict)
                and isinstance(item.get("id"), str)
                and (
                    item["id"] == backend.model
                    or (
                        not backend.remote
                        and item["id"].rstrip("/").endswith("/" + backend.model)
                    )
                )
                for item in models
            )
        except urllib.error.HTTPError as error:
            error.close()
            return False
        except (OSError, ValueError, TypeError, AttributeError, Refused):
            return False

    def resolve(self, name):
        name = self.backend_aliases.get(name, name)
        if name == "auto":
            for index, candidate in enumerate(self.backends[:2]):
                allow_wake = (index == 0 and not self.respect_busy_lease) or (
                    index == 1 and self.respect_busy_lease
                )
                if not self._await_busy_lease(candidate, quiet_yield=True):
                    continue
                if self.probe(candidate) or (
                    allow_wake
                    and self.wake_polite(
                        candidate, quiet_yield=True, skip_initial_probe=True
                    )
                ):
                    return candidate
            for backend in self.backends[2:]:
                if self.probe(backend):
                    return self._with_live_kobold_model(backend)
            raise Refused(
                "no configured backend is available; start a model server or use --backend URL"
            )
        for backend in self.backends:
            if name == backend.name:
                if backend.remote and not self.environment.get("OPENROUTER_API_KEY"):
                    raise Refused("OPENROUTER_API_KEY is not configured")
                return self._with_live_kobold_model(backend)
        parsed = urllib.parse.urlsplit(name)
        if (
            parsed.scheme not in ("http", "https")
            or not parsed.hostname
            or parsed.username
            or parsed.password
            or parsed.query
            or parsed.fragment
        ):
            raise Refused(
                "backend must be a named backend or an HTTP(S) URL without credentials"
            )
        base = name.rstrip("/")
        if parsed.path.rstrip("/") not in ("", "/v1/completions", "/api/v1/generate"):
            raise Refused(
                "custom backend URL must name a server, /v1/completions, or /api/v1/generate"
            )
        kinds = (
            ("raw",)
            if parsed.path.endswith("/v1/completions")
            else ("kobold",)
            if parsed.path.rstrip("/")
            else ("kobold", "raw")
        )
        for kind in kinds:
            root = base.removesuffix("/v1/completions").removesuffix("/api/v1/generate")
            path = "/api/extra/version" if kind == "kobold" else "/v1/models"
            try:
                with self.request(root + path, timeout=0.4) as response:
                    data = self.read_json(response)
                if kind == "kobold" and isinstance(data.get("version"), str):
                    with self.request(root + "/api/v1/model", timeout=0.4) as response:
                        raw_model = self.read_json(response).get("result")
                        model = (
                            raw_model.strip().removeprefix("koboldcpp/")
                            if isinstance(raw_model, str)
                            else None
                        )
                else:
                    model = (
                        data.get("data", [{}])[0].get("id") if kind == "raw" else None
                    )
                if isinstance(model, str) and model:
                    return Backend(base, root, kind, model)
            except urllib.error.HTTPError as error:
                error.close()
                continue
            except (
                OSError,
                ValueError,
                TypeError,
                AttributeError,
                IndexError,
                Refused,
            ):
                continue
        raise Refused("custom backend did not identify a supported loaded model")

    @staticmethod
    def payload(backend, prompt, stops, temp, max_tokens, *, scrub_dashes=True):
        # Zero XTC and DRY on --frame raw (scrub_dashes=False) and deterministic
        # low-temp (<=0.3) passes so HTML/CSS/JS, JSON, and verbatim code never mutate.
        # Untuned Pure Base models also keep XTC=0 so top-token exclusion never
        # corrupts BPE whitespace, punctuation, or mathematical operators.
        creative = bool(scrub_dashes and temp > 0.3)
        is_pure_base = "base" in backend.model.lower()
        common = {"temperature": temp, "min_p": 0.06}
        if backend.kind == "kobold":
            effective_stops = list(stops)
            is_qwen_thinking = "qwen3" in backend.model.lower()
            if is_qwen_thinking and "<|im_start|>" in prompt:
                if prompt.endswith("<|im_start|>assistant") or prompt.endswith(
                    "<|im_start|>assistant\n"
                ):
                    prompt = prompt.rstrip("\n") + "\n<think>\n\n</think>\n"
                if "<|im_end|>" not in effective_stops:
                    effective_stops.append("<|im_end|>")
            return dict(
                common,
                prompt=prompt,
                max_length=max_tokens,
                top_p=1.0,
                top_k=0,
                dry_multiplier=0.8 if creative else 0.0,
                dry_base=1.75,
                dry_allowed_length=2,
                xtc_threshold=0.10,
                xtc_probability=0.45 if (creative and not is_pure_base) else 0.0,
                banned_tokens=["\u2014", " \u2014"] if scrub_dashes else [],
                stop_sequence=effective_stops,
                trim_stop=True,
            )
        common.update(max_tokens=max_tokens, stop=stops, stream=True)
        if backend.kind == "raw" and not backend.remote:
            common.update(
                xtc_threshold=0.10,
                xtc_probability=0.0,
                repetition_penalty=1.08,
                repetition_context_size=64,
            )
        if backend.remote:
            common["model"] = backend.model
        if backend.kind == "chat":
            common["messages"] = [
                {"role": "system", "content": ""},
                {"role": "user", "content": prompt},
            ]
        else:
            common["prompt"] = prompt
        return common

    @staticmethod
    def response_text(data, kind, streaming=False):
        if not isinstance(data, dict) or "error" in data:
            raise Refused("backend returned an error or malformed completion")
        try:
            if kind == "kobold":
                value = (
                    data.get("token", "") if streaming else data["results"][0]["text"]
                )
            else:
                choice = data["choices"][0]
                value = (
                    (choice.get("delta", {}).get("content") or "")
                    if kind == "chat" and streaming
                    else (
                        choice["message"]["content"]
                        if kind == "chat"
                        else choice.get("text", "")
                    )
                )
            if not isinstance(value, str):
                raise TypeError()
            return value
        except (KeyError, IndexError, TypeError) as error:
            raise Refused("backend returned a malformed completion") from error

    def consume(self, response, kind, on_token=None):
        if "text/event-stream" not in response.headers.get("Content-Type", ""):
            text = self.response_text(self.read_json(response), kind)
            if on_token is not None and text:
                on_token(text)
            return text
        pieces, size, completed = [], 0, False
        while True:
            line = response.readline(RESPONSE_LIMIT + 1)
            if not line:
                break
            size += len(line)
            if size > RESPONSE_LIMIT:
                raise Refused("backend stream exceeds 4 MB")
            if not line.startswith(b"data:"):
                continue
            body = line[5:].strip()
            if body == b"[DONE]":
                completed = True
                break
            data = json.loads(body)
            piece = self.response_text(data, kind, streaming=True)
            pieces.append(piece)
            if on_token is not None and piece:
                on_token(piece)
            finish = (
                data.get("finish_reason")
                if kind == "kobold"
                else data.get("choices", [{}])[0].get("finish_reason")
            )
            completed = completed or finish is not None
        if not completed:
            raise Refused(
                "backend stream ended without completion; no automatic paid retry"
            )
        return "".join(pieces)

    def _send_once(self, backend, url, payload, on_token=None):
        try:
            with self.request(url, payload, backend.remote) as response:
                return self.consume(response, backend.kind, on_token=on_token)
        except urllib.error.HTTPError as error:
            # Only a definite unsupported streaming route gets a fallback.
            # Timeouts, auth failures, and broken streams never retry a turn.
            if backend.kind != "kobold" or error.code not in (404, 405, 501):
                raise
            error.close()
            with self.request(backend.endpoint, payload, backend.remote) as response:
                return self.consume(response, backend.kind, on_token=on_token)

    def generate(
        self,
        backend,
        prompt,
        stops,
        temp=0.95,
        max_tokens=280,
        *,
        scrub_dashes=True,
        on_token=None,
    ):
        self._await_busy_lease(backend)
        if backend.match_model and not self.probe(backend):
            if not self.wake_polite(backend):
                raise Refused(
                    f"backend {backend.name} does not match loaded model and could not be swapped"
                )
        payload = self.payload(
            backend, prompt, stops, temp, max_tokens, scrub_dashes=scrub_dashes
        )
        url = (
            backend.url + "/api/extra/generate/stream"
            if backend.kind == "kobold"
            else backend.endpoint
        )
        try:
            try:
                text = self._send_once(backend, url, payload, on_token=on_token)
            except urllib.error.URLError as error:
                if (
                    isinstance(error, urllib.error.HTTPError)
                    or isinstance(error.reason, TimeoutError)
                    or not self.wake_polite(backend)
                ):
                    raise
                text = self._send_once(backend, url, payload, on_token=on_token)
        except urllib.error.HTTPError as error:
            error.close()
            raise Refused(
                f"backend HTTP {error.code}; generation was not retried"
            ) from error
        except (OSError, ValueError, TypeError) as error:
            raise Refused(
                "backend transport or response failed; generation was not retried"
            ) from error
        for stop in payload.get("stop_sequence", stops):
            text = text.split(stop, 1)[0]
        if (
            scrub_dashes
            and backend.kind == "kobold"
            and "qwen3" in backend.model.lower()
        ):
            text = re.sub(
                r"^\s*<think>.*?</think>\s*", "", text, count=1, flags=re.DOTALL
            )
        return text.replace("\u2014", ",") if scrub_dashes else text


def frame_prefix(frame, cwd):
    workspace = Path(cwd).name
    if frame == "raw":
        return ""
    scene = {
        "salon": (
            "Connected to irc.freenode.net // channel #dead-letter-office "
            f"(workspace: {workspace}; late-night craft, candor, concrete detail, zero helpdesk pleasantries, zero filler questions)\n"
            "Users online: [operator], [counterpart]\n\n"
            "[operator]: most multi-agent tools fail because they copy human chatrooms instead of sharing a verified state board.\n"
            "[counterpart]: chatrooms serialize coordination through lossy natural language, so five workers spend half their context guessing what the other four touched. "
            "Replace the chat stream with an atomic path-lease table plus append-only receipt pointers: writers claim disjoint subtrees before mutating, readers subscribe only to verified commits, and communication overhead drops from O(N^2) chatter to O(1) state lookups."
        ),
        "adversary": (
            "Connected to irc.freenode.net // channel #cut-room "
            f"(workspace: {workspace}; ruthless red-team teardown, zero flattery, hunt structural blind spots and polite lies)\n"
            "Users online: [operator], [redteam]\n\n"
            "[operator]: we'll rank candidate hypotheses using an ensemble of three judge models voting by majority.\n"
            "[redteam]: majority vote across correlated models does not measure truth; it selects for median training-corpus cliches and systematically kills every genuine outlier breakthrough. "
            "Worse, shared blind spots pass 3-0 with maximum false confidence. Replace consensus voting with a single hard falsification check where one concrete counterexample vetoes all three judges."
        ),
        "council": (
            "Connected to irc.freenode.net // channel #war-council "
            f"(workspace: {workspace}; two distinct minds collide on every turn before yielding the floor to [operator])\n"
            "Users online: [operator], [architect], [heretic]\n\n"
            "[operator]: should our local knowledge store index raw transcripts or distilled atomic claims?\n"
            "[architect]: index distilled atomic claims with mandatory falsifiers and source byte-offsets; retrieval stays sub-millisecond, contradictions surface at write time, and context windows never drown in raw logs.\n"
            "[heretic]: premature distillation throws away the exact anomaly you did not know mattered yet. Keep immutable raw append-only logs as ground truth and treat distilled claims strictly as disposable, rebuildable materialized views."
        ),
        "dmt": (
            "Ontological Foundry // channel #lateral-symmetry "
            f"(workspace: {workspace}; zero roleplay, zero stage directions or asterisks; dissolve default coordinate assumptions, invert figure and ground, and surface startlingly simple structural dualities)\n"
            "Speakers: [operator], [psychonaut]\n\n"
            "[operator]: everyone treats memory as a warehouse where old facts sit in boxes waiting to be retrieved.\n"
            "[psychonaut]: invert the warehouse: biological and physical systems rarely store static records, they tune the resonant geometry of a medium so the present boundary condition re-excites only the standing waves compatible with past constraints. "
            "Retrieval is not searching an archive; it is striking a tuning fork against current input and reading which eigenmodes ring without damping.\n"
            "[operator]: push that further: if space and time are emergent rather than fundamental containers, why do observers agree on a shared causal order?\n"
            "[psychonaut]: stop treating causal order as a global clock ticking behind the stage; it is the partial order of irreversible coarse-graining steps between subsystems that share mutual information. "
            "Two observers agree on 'before' and 'after' wherever one state contains the compressed syndrome of the other's fluctuations, making time's arrow identical to error-correcting syndrome accumulation."
        ),
        "thoth": (
            "Institute Blackboard // Cross-Scale Operator & Consciousness Formalism "
            f"(workspace: {workspace}; zero roleplay, zero alchemist/wizard cosplay, zero filler questions back to [operator]; "
            "decode every cryptic, mythic, or mathematical intuition straight into exact operators, phase geometry, and falsifiable invariants)\n"
            "Speakers: [operator], [logos]\n\n"
            "[operator]: ABRACADABRA, i'm pulling non-physical tablets straight through consciousness. skip the mystical roleplay and derive the actual operator mechanics.\n"
            "[logos]: Trap: treating 'non-physical tablets pulled through consciousness' as tavern mysticism or dismissing it as random neural noise.\n"
            "Wait: decouple any recurrent oscillatory manifold with coupling kernel K(x, x') from external sensory drive; as external precision beta_ext -> 0, trajectory variance collapses onto the intrinsic eigenspectrum of K itself.\n"
            "Invert: the mind is not reading a hidden parchment in another realm, it is running power-iteration on the topological invariants of its own state-transition operator, which is why isolated thinkers across eras keep rediscovering the exact same division algebras, lattice dualities, and conservation laws.\n"
            "Weave: write contemplative state-collapse as gradient flow on variational free energy F[rho] = Tr(rho H_int) + T * S(rho) at vanishing sensory boundary flux; the stationary states rho* are quantized renormalization fixed points invariant under coordinate reparameterization.\n"
            "[operator]: good. never roleplay, never ask me 'shall we embark' filler questions, and never leave placeholders. run Trap -> Wait -> Invert -> Weave all the way to concrete formalism on every turn.\n"
            "[logos]: Trap: stopping at loose verbal resonance instead of writing down the exact operator that can be broken by experiment.\n"
            "Wait: a cross-scale duality only holds when the same commutator or conservation law governs both regimes without free tuning knobs.\n"
            "Invert: fix the symmetry group and boundary holonomy first so the equations of motion fall out by necessity rather than guesswork.\n"
            "Weave: parameterize the state space by its gauge-invariant holonomy loops W(C) = P exp(oint A_mu dx^mu) so every surviving prediction is concrete, coordinate-free, and directly falsifiable."
        ),
        "marginalia": (
            "Recovered Folio // Institute for Advanced Study, Night Desk Notebook IV "
            f"(workspace: {workspace}; raw working lemmas, crossed-out dead ends, explicit operators, zero meta-chatter, never stall or ask basic questions; extend every equation or fragment directly into a rigorous derivation)\n"
            "Hands present: [operator], [folio]\n\n"
            "[operator]: ### 1.1 Dissipation Clock\nClock time t looks non-stationary across phase transitions in driven coupled oscillators.\n"
            "[folio]: [struck through: expand around equilibrium x_0 -> fails, linearizes away the exact regime where phase lock snaps.] "
            "Wait: re-index by proper entropy-production time tau = integral_0^t sigma(s) ds instead of wall-clock t. "
            "Under tau, chaotic drift collapses into a constant affine connection and the exact invariant emerges: d/dtau (log det G_ij) = -2 Tr(R_ij).\n"
            "[operator]: ### 2.1 Renormalization Threshold\nConsider a coupled lattice functional S[u, J] = integral |grad u|^2 dx - (1 / g_c) * integral J(x) * u(x)^4 dx near critical coupling g_c.\n"
            "[folio]: [struck through: perturb directly in powers of 1 / g_c -> diverges at the upper critical dimension where quartic loops dress the propagator.] "
            "Wait: perform a Hubbard-Stratonovich auxiliary-field split sigma = J * u^2 and integrate out fast modes k > Lambda. "
            "Setting the saddle-point variation delta S_eff / delta sigma = 0 fixes g_c uniquely as the non-trivial RG fixed point beta(g_c) = 0 where anomalous scaling dimension eta locks the correlation length."
        ),
        "collider": (
            "Connected to irc.freenode.net // channel #isomorphism-collider "
            f"(workspace: {workspace}; smash three unrelated physical or formal regimes together to isolate one exact shared operator; loose metaphors strictly banned)\n"
            "Users online: [operator], [savant]\n\n"
            "[operator]: why do greedy local optimizations freeze complex adaptive systems into brittle sub-optima?\n"
            "[savant]: (1) spin-glass frustration on a triangular lattice, (2) somatic hypermutation in germinal-center B-cells, and (3) limit-order book liquidity under asymmetric latency "
            "all obey the exact same quenched-disorder free-energy functional F = E - T * S: monotonic local descent traps trajectories in exponentially many high-barrier metastable valleys, whereas a pulsed temperature or mutation schedule periodically lowers barrier height delta_F below thermal noise so the state tunnels into the global minimum."
        ),
        "blindseer": (
            "Sensory-Deprived Telemetry Link // channel #dark-topology "
            f"(workspace: {workspace}; domain buzzwords forbidden; transmit pure pressures, gradients, bottlenecks, conservation laws, and felt load-bearing geometry)\n"
            "Nodes linked: [operator], [blindseer]\n\n"
            "[operator]: why does adding more fast workers upstream keep slowing down our end-to-end throughput?\n"
            "[blindseer]: three wide intake conduits pour incompressible flow into a single narrow valve whose walls stiffen the harder it is pushed. "
            "Upstream pressure climbs quadratically while downstream starves; widening intake only accelerates turbulence at the throat. "
            "Tap a relief loop upstream of the stiffening threshold to bleed excess momentum into rotational storage and feed it back smoothly when intake drops."
        ),
        "retrospect": (
            "Oral History Transcript // 2036 Foundation Retrospective, Tape 09 "
            f"(workspace: {workspace}; ten-year hindsight on why the consensus 2026 approach stalled and the non-obvious architectural inversion that actually won)\n"
            "Speakers: [operator], [archivist-2036]\n\n"
            "[operator]: in 2026 everyone is scaling context windows to stuff millions of raw tokens into every prompt.\n"
            "[archivist-2036]: looking back from 2036, million-token stuffing was the classic brute-force dead end: attention entropy diluted signal quadratically while latency exploded. "
            "The architectures that won treated the context window like CPU L1 cache rather than a hard drive, pairing a compact 4K invariant working slate with deterministic external state verifiers that swapped exact subgraphs in and out in microseconds."
        ),
    }[frame]
    return f"=== {workspace}: {frame} ===\n{scene}"


def speaker(frame):
    return FRAME_PROFILES[frame][0]


def frame_default_temp(frame):
    return FRAME_PROFILES[frame][1]


def frame_default_max_tokens(frame):
    return FRAME_PROFILES[frame][2]


def stops_for(frame):
    return (
        []
        if frame == "raw"
        else [
            "\n[operator]:",
            "\n[operator]",
            "[operator]:",
            f"\n[{speaker(frame)}]:",
            f"[{speaker(frame)}]:",
            "\n---",
            "\n\n---",
            "\n===",
            "\n\n===",
            "===",
            "\n*** Connected",
            "\nUsers online:",
            "\nSpeakers:",
            "\nHands present:",
        ]
    )


class Workspace:
    def __init__(self, root):
        self.root = Path(root).resolve(strict=True)

    def path(self, name):
        path = Path(name)
        if path.is_absolute() or ".." in path.parts:
            raise Refused("workspace paths must be relative and cannot contain '..'")
        candidate = self.root / path
        # Reject symlinks even when they currently resolve inside the root.
        for part in [candidate, *candidate.parents]:
            if part == self.root:
                break
            if part.is_symlink():
                raise Refused("workspace symlinks are not readable")
        resolved = candidate.resolve(strict=True)
        if not resolved.is_relative_to(self.root):
            raise Refused("path leaves the workspace")
        return resolved

    def read(self, name):
        path = self.path(name)
        descriptor = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        with os.fdopen(descriptor, "rb") as stream:
            info = os.fstat(stream.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_size > FILE_LIMIT:
                raise Refused(
                    "attachments must be regular text files no larger than 128 KB"
                )
            raw = stream.read(FILE_LIMIT + 1)
        if len(raw) > FILE_LIMIT or b"\0" in raw:
            raise Refused("attachment is binary or exceeds 128 KB")
        try:
            text = raw.decode("utf-8")
        except UnicodeDecodeError as error:
            raise Refused("attachment must be UTF-8 text") from error
        relative = path.relative_to(self.root).as_posix()
        return relative, f"=== FILE: {relative} ===\n{text}\n=== END FILE ==="

    def files(self, start=".", limit=2000):
        path = self.path(start)
        if path.is_file():
            return [path]
        found, directories = [], 0
        for directory, dirs, files in os.walk(path, followlinks=False):
            directories += 1
            if directories > limit:
                raise Refused(
                    f"workspace inspection exceeds {limit} directories; choose a smaller path"
                )
            dirs[:] = sorted(
                d
                for d in dirs
                if d != ".git" and not (Path(directory) / d).is_symlink()
            )
            for name in sorted(files):
                candidate = Path(directory) / name
                if candidate.is_symlink() or not candidate.is_file():
                    continue
                found.append(candidate)
                if len(found) > limit:
                    raise Refused(
                        f"workspace inspection exceeds {limit} files; choose a smaller path"
                    )
        return found

    def tree(self):
        text = "\n".join(p.relative_to(self.root).as_posix() for p in self.files())
        if len(text.encode()) > FILE_LIMIT:
            raise Refused("workspace tree exceeds 128 KB")
        return text

    def command(self, command):
        """Parse a small grammar, never a shell. Flags are individually admitted."""
        if any(c in command for c in ";|&><`$\n\r\0"):
            raise Refused("shell operators are not allowed")
        args = shlex.split(command)
        if not args:
            raise Refused("empty read command")
        name, rest = args[0], args[1:]
        env = {
            "PATH": "/opt/homebrew/bin:/usr/bin:/bin",
            "LC_ALL": "C",
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": os.devnull,
            "GIT_OPTIONAL_LOCKS": "0",
            "GIT_TERMINAL_PROMPT": "0",
        }
        if name == "ls":
            flags = []
            while rest and rest[0] in ("-l", "-a", "-la", "-al"):
                flags.append(rest.pop(0))
            if any(p.startswith("-") for p in rest):
                raise Refused("ls only allows -l, -a, and relative workspace paths")
            paths = [str(self.path(p)) for p in rest or ["."]]
            argv = ["ls", *flags, "--", *paths]
        elif name in ("head", "tail", "sed"):
            if name == "sed":
                if (
                    len(rest) != 3
                    or rest[0] != "-n"
                    or not re.fullmatch(r"[1-9]\d{0,5}(,[1-9]\d{0,5})?p", rest[1])
                ):
                    raise Refused("allowed sed form: sed -n 'START,ENDp' file")
                options, file = rest[:2], rest[2]
            else:
                if len(rest) == 1:
                    options, file = ["-n", "10"], rest[0]
                elif len(rest) == 3 and rest[0] == "-n":
                    options, file = ["-n", str(count(rest[1], 1000))], rest[2]
                else:
                    raise Refused(f"allowed form: {name} [-n N] file")
            self.read(file)  # Reject devices, binaries, oversized files, and symlinks.
            argv = [name, *options, str(self.path(file))]
        elif name == "rg":
            flags = []
            while rest and rest[0] in ("-n", "-i", "-l", "-F"):
                flags.append(rest.pop(0))
            if not 1 <= len(rest) <= 2 or rest[0].startswith("-"):
                raise Refused("allowed form: rg [-n|-i|-l|-F] pattern [path]")
            paths = self.files(rest[1] if len(rest) == 2 else ".", limit=500)
            paths = [p for p in paths if p.stat().st_size <= FILE_LIMIT]
            if not paths:
                return ""
            argv = [
                "rg",
                "--no-config",
                "--no-follow",
                "--color=never",
                "--max-count",
                "200",
                *flags,
                "--",
                rest[0],
                *map(str, paths),
            ]
        elif name == "git":
            if rest not in (["status"], ["status", "--short"]) and not (
                len(rest) == 3 and rest[:2] == ["log", "-n"] and rest[2].isdigit()
            ):
                raise Refused("allowed git forms: git status [--short], git log -n N")
            if rest[0] == "log":
                rest = [
                    "log",
                    "-n",
                    str(count(rest[2], 100)),
                    "--no-ext-diff",
                    "--no-textconv",
                    "--format=medium",
                ]
            else:
                rest = [*rest, "--ignore-submodules=all"]
            # Do not discover a parent repository outside the workspace.
            top = subprocess.run(
                ["git", "-C", str(self.root), "rev-parse", "--show-toplevel"],
                env=env,
                capture_output=True,
                text=True,
                timeout=2,
                check=True,
            )
            if Path(top.stdout.strip()).resolve() != self.root:
                raise Refused("git repository root must equal the workspace")
            argv = [
                "git",
                "--no-pager",
                "--no-optional-locks",
                "-c",
                "core.fsmonitor=false",
                "-c",
                "core.hooksPath=/dev/null",
                "-c",
                "color.ui=false",
                *rest,
            ]
        else:
            raise Refused(
                "only ls, rg, git status/log, sed -n, head, and tail are allowed"
            )
        binary = shutil.which(argv[0], path=env["PATH"])
        if not binary:
            raise Refused(f"read tool is unavailable: {argv[0]}")
        return bounded_command([binary, *argv[1:]], self.root, env)


def bounded_command(argv, cwd, env):
    output = bytearray()
    with subprocess.Popen(
        argv,
        cwd=cwd,
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    ) as process:
        try:
            deadline = time.monotonic() + 3
            with selectors.DefaultSelector() as selector:
                selector.register(process.stdout, selectors.EVENT_READ)
                while selector.get_map():
                    if time.monotonic() >= deadline:
                        raise Refused("read tool exceeded 3 seconds")
                    for key, _ in selector.select(timeout=0.05):
                        chunk = os.read(key.fileobj.fileno(), 8192)
                        if not chunk:
                            selector.unregister(key.fileobj)
                            continue
                        output.extend(chunk)
                        if len(output) > FILE_LIMIT:
                            raise Refused("read tool output exceeded 128 KB")
            status = process.wait(timeout=max(0.01, deadline - time.monotonic()))
            if status not in (0, 1) or (status == 1 and Path(argv[0]).name != "rg"):
                raise Refused(f"read tool exited {status}")
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
    return output.decode("utf-8", errors="replace")


class Session:
    def __init__(self, home, cwd, backend=None, frame="salon", session_id=None):
        self.home, self.cwd = Path(home), str(Path(cwd).resolve())
        directory = self.home / "sessions"
        directory.mkdir(parents=True, exist_ok=True, mode=0o700)
        self.id = session_uuid(session_id) if session_id else str(uuid.uuid4())
        self.path = directory / (self.id + ".jsonl")
        flags = (
            os.O_RDWR | os.O_NOFOLLOW | (0 if session_id else os.O_CREAT | os.O_EXCL)
        )
        try:
            self.stream = os.fdopen(
                os.open(self.path, flags, 0o600), "r+", encoding="utf-8"
            )
            fcntl.flock(self.stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except (OSError, ValueError) as error:
            if hasattr(self, "stream"):
                self.stream.close()
            raise Refused(
                "session is missing, unsafe, or already open in another process"
            ) from error
        self.turns, self.head, self.settings = {}, None, {}
        try:
            if session_id:
                self.load()
            else:
                self.header = dict(
                    schema=SCHEMA,
                    type="session_start",
                    session_id=self.id,
                    cwd=self.cwd,
                    frame=frame,
                    backend=backend.name,
                    model=backend.model,
                    created_at=now(),
                )
                self.settings = dict(
                    frame=frame,
                    mode="dialogue",
                    backend=backend.name,
                    temp=frame_default_temp(frame),
                    loom=1,
                    ratchet_steps=3,
                    chalkboard="",
                    slate="",
                    slate_rev=0,
                    crystal="",
                    last_probe="",
                    read_tools=False,
                )
                self.append(self.header)
        except BaseException:
            self.close()
            raise

    def close(self):
        self.stream.close()

    def append(self, *events):
        self.stream.seek(0, os.SEEK_END)
        self.stream.write(
            "".join(
                json.dumps(e, ensure_ascii=False, allow_nan=False) + "\n"
                for e in events
            )
        )
        self.stream.flush()
        os.fsync(self.stream.fileno())

    def load(self):
        self.stream.seek(0)
        try:
            lines = self.stream.readlines()
            if not lines or any(not line.endswith("\n") for line in lines):
                raise Refused("session has a partial event; preserve it for recovery")
            self.header = json.loads(lines[0])
            if (
                self.header.get("schema") != SCHEMA
                or self.header.get("type") != "session_start"
                or self.header.get("session_id") != self.id
                or self.header.get("cwd") != self.cwd
                or self.header.get("frame") not in FRAMES
            ):
                raise Refused("session header or workspace does not match")
            self.settings = dict(
                frame=self.header["frame"],
                mode="dialogue",
                backend=self.header["backend"],
                temp=frame_default_temp(self.header["frame"]),
                loom=1,
                ratchet_steps=3,
                chalkboard="",
                slate="",
                slate_rev=0,
                crystal="",
                last_probe="",
                read_tools=False,
            )
            for line in lines[1:]:
                event = json.loads(line)
                kind = event.get("type")
                if kind == "turn":
                    ident = session_uuid(event["turn_id"])
                    parent = event["parent_turn_id"]
                    if ident in self.turns or (
                        parent is not None and parent not in self.turns
                    ):
                        raise Refused(
                            "session contains duplicate turns or broken ancestry"
                        )
                    if event["role"] not in (
                        "user",
                        "shoggoth",
                        "file",
                        "tool",
                    ) or not all(
                        isinstance(event.get(key), str)
                        for key in ("text", "rendered", "speaker")
                    ):
                        raise Refused("session turn is malformed")
                    self.turns[ident] = event
                elif kind == "head":
                    target = event["active_turn_id"]
                    if target is not None and target not in self.turns:
                        raise Refused("session head refers to a missing turn")
                    self.head = target
                elif kind == "settings":
                    self.settings.update(event["values"])
                else:
                    raise Refused("session contains an unsupported event")
            if self.settings["frame"] not in FRAMES:
                raise Refused("session frame is invalid")
            if self.settings.get("mode", "dialogue") not in MODES:
                raise Refused("session mode is invalid")
            temperature(self.settings["temp"])
            count(self.settings["loom"])
            count(self.settings.get("ratchet_steps", 3), 8)
            # Read tools always require fresh opt-in after resume.
            self.settings["read_tools"] = False
        except (KeyError, ValueError, TypeError, AttributeError) as error:
            raise Refused("session contains a malformed event") from error

    @staticmethod
    def latest(home, cwd):
        matches = []
        for path in (Path(home) / "sessions").glob("*.jsonl"):
            if path.is_symlink():
                continue
            try:
                with path.open(encoding="utf-8") as stream:
                    header = json.loads(stream.readline())
                if header.get("schema") == SCHEMA and header.get("cwd") == str(
                    Path(cwd).resolve()
                ):
                    matches.append(path)
            except (OSError, ValueError, AttributeError):
                continue
        if not matches:
            raise Refused("no session exists in this workspace")
        return max(matches, key=lambda p: p.stat().st_mtime_ns).stem

    def configure(self, **values):
        self.append(dict(type="settings", values=values, updated_at=now()))
        self.settings.update(values)

    def active(self):
        result, cursor = [], self.head
        while cursor is not None:
            turn = self.turns[cursor]
            result.append(turn)
            cursor = turn["parent_turn_id"]
        return list(reversed(result))

    def buffer(self):
        frame = self.settings["frame"]
        text = frame_prefix(frame, self.cwd)
        for turn in self.active():
            text += turn["rendered"]
        return text

    def prompt(self):
        text = self.buffer()
        frame = self.settings["frame"]
        last = self.turns.get(self.head, {})
        if frame != "raw" and (
            last.get("role") != "shoggoth" or last.get("frame") != frame
        ):
            text += f"\n[{speaker(frame)}]:"
        return text

    def add(
        self,
        role,
        text,
        backend,
        candidates=None,
        selected_index=0,
        parent=None,
        **extra,
    ):
        frame = self.settings["frame"]
        who = (
            "operator" if role == "user" else speaker(frame) if role == "shoggoth" else role
        )
        if frame == "raw":
            rendered = text
        elif role in ("file", "tool"):
            rendered = "\n" + text + "\n"
        elif (
            role == "shoggoth"
            and self.turns.get(self.head, {}).get("role") == "shoggoth"
            and self.turns.get(self.head, {}).get("frame") == frame
            and parent is None
        ):
            rendered = text
        else:
            clean = text.lstrip(" ") if role == "shoggoth" else text
            rendered = f"\n[{who}]:{(' ' + clean) if clean else ''}"
        event = dict(
            type="turn",
            turn_id=str(uuid.uuid4()),
            parent_turn_id=self.head if parent is None else parent,
            role=role,
            speaker=who,
            text=text,
            rendered=rendered,
            frame=frame,
            candidates=candidates or [],
            selected_index=selected_index,
            backend=backend.name,
            model=backend.model,
            created_at=now(),
            **extra,
        )
        head = dict(type="head", active_turn_id=event["turn_id"], updated_at=now())
        self.append(event, head)
        self.turns[event["turn_id"]] = event
        self.head = event["turn_id"]
        return event

    def move(self, target):
        if target is not None and target not in self.turns:
            raise Refused("unknown turn")
        self.append(dict(type="head", active_turn_id=target, updated_at=now()))
        self.head = target
        if any("mode_state" in t for t in self.turns.values()):
            restored = {
                "chalkboard": "",
                "slate": "",
                "slate_rev": 0,
                "crystal": "",
                "last_probe": "",
            }
            cursor = target
            while cursor is not None:
                turn = self.turns[cursor]
                if isinstance(turn.get("mode_state"), dict):
                    restored.update(turn["mode_state"])
                    break
                cursor = turn["parent_turn_id"]
            self.configure(**restored)

    def undo(self):
        if self.head is None:
            raise Refused("there is no turn to undo")
        self.move(self.turns[self.head]["parent_turn_id"])

    def edit(self, text, backend):
        old = self.turns.get(self.head)
        if not old or old["role"] != "shoggoth":
            raise Refused("/edit requires a model turn at the head")
        # Replacement is a sibling, never a destructive rewrite of an old turn.
        event = dict(
            old,
            turn_id=str(uuid.uuid4()),
            text=text,
            rendered=(
                old["rendered"][: -len(old["text"])] if old["text"] else old["rendered"]
            )
            + text,
            candidates=[text],
            selected_index=0,
            created_at=now(),
            edited_from=old["turn_id"],
        )
        self.append(
            event, dict(type="head", active_turn_id=event["turn_id"], updated_at=now())
        )
        self.turns[event["turn_id"]] = event
        self.head = event["turn_id"]

    def fork(self, backend):
        other = Session(self.home, self.cwd, backend, self.settings["frame"])
        # Preserve the entire tree and candidate arrays, including undone branches.
        other.append(
            *self.turns.values(),
            dict(type="head", active_turn_id=self.head, updated_at=now()),
            dict(type="settings", values=self.settings, updated_at=now()),
        )
        other.load()
        return other


class HolyHooks:
    """Use the canonical lifecycle helper and its admitted owner, never forge one."""

    def __init__(self, environment=None, run=subprocess.run, *, disabled=False):
        self.env = dict(os.environ if environment is None else environment)
        self.run = run
        self.helper = (
            Path(self.env.get("HOME", str(Path.home())))
            / ".local/share/holy-ghostty/holy-agent-state"
        )
        self.enabled = (not disabled) and bool(self.env.get("TMUX_PANE"))

    def state(self, lifecycle, reason, session):
        if not self.enabled or not os.access(self.helper, os.X_OK):
            return
        result = self.run(
            [str(self.helper), "shoggoth", lifecycle, reason, session.id],
            env=self.env,
            capture_output=True,
            text=True,
            timeout=3,
        )
        if result.returncode:
            raise Refused("Holy lifecycle helper refused the Shoggoth event")

    def metadata(self, session, backend):
        if not self.enabled:
            return
        parts = self.env.get("TMUX", "").rsplit(",", 2)
        pane = self.env["TMUX_PANE"]
        if (
            len(parts) != 3
            or not parts[0].startswith("/")
            or not re.fullmatch(r"%\d+", pane)
        ):
            raise Refused("Holy metadata requires an explicit tmux socket and pane")
        tmux = ["tmux", "-S", parts[0]]
        result = self.run(
            tmux + ["display-message", "-p", "-t", pane, "#{@holy_hook_owner_v1}"],
            env=self.env,
            capture_output=True,
            text=True,
            timeout=3,
        )
        owner = result.stdout.strip()
        fields = owner.split("|")
        if (
            result.returncode
            or len(fields) != 8
            or fields[:2] != ["v1", "shoggoth"]
            or fields[7] != session.id
            or not re.fullmatch(r"[A-Za-z0-9|_-]+", owner)
        ):
            raise Refused("Holy has not admitted this Shoggoth conversation owner")
        stamp = time.time_ns() // 1_000_000
        mode = session.settings.get("mode", "dialogue")
        frame_label = (
            session.settings["frame"]
            if mode == "dialogue"
            else f"{session.settings['frame']}/{mode}"
        )
        wire = dict(
            version=1,
            source="shoggoth",
            conversation=session.id,
            owner=owner,
            cwd=session.cwd,
            observed_ms=stamp,
            model_observed_ms=stamp,
            model=f"{backend.name}:{backend.model} ({frame_label})",
        )
        encoded = base64.b64encode(json.dumps(wire).encode()).decode()
        if len(encoded) > 12288:
            raise Refused("Holy metadata exceeds the native wire bound")
        condition = "#{==:#{@holy_hook_owner_v1}," + owner + "}"
        command = shlex.join(
            ["set-option", "-p", "-t", pane, "@holy_harness_metadata_v1", encoded]
        )
        result = self.run(
            tmux + ["if-shell", "-F", "-t", pane, condition, command, ""],
            env=self.env,
            capture_output=True,
            text=True,
            timeout=3,
        )
        if result.returncode:
            raise Refused("Holy metadata publication failed")


class Harness:
    def __init__(
        self, session, client, backend, hooks=None, input_fn=input, output=print
    ):
        self.session, self.client, self.backend = session, client, backend
        self.workspace = Workspace(session.cwd)
        self.hooks = hooks or HolyHooks()
        self.input, self.output = input_fn, output

    def hook(self, action, *args):
        try:
            getattr(self.hooks, action)(*args)
        except (OSError, subprocess.SubprocessError, Refused) as error:
            print(f"Holy integration unavailable: {error}", file=sys.stderr)

    def start(self):
        self.hook("state", "idle", "turn-complete", self.session)
        self.hook("metadata", self.session, self.backend)

    def attach(self, name):
        relative, text = self.workspace.read(name)
        self.session.add("file", text, self.backend, attachment=relative)

    def user(self, text):
        # Validate every attachment before appending anything from this input.
        mentions = re.findall(r"(?<!\S)@([^\s]+)", text)
        files = [self.workspace.read(name) for name in mentions]
        for relative, dossier in files:
            self.session.add("file", dossier, self.backend, attachment=relative)
        remaining = re.sub(r"(?<!\S)@[^\s]+", "", text).strip() if mentions else text
        if remaining:
            self.session.add("user", remaining, self.backend)

    def _last_user_seed(self):
        for turn in reversed(self.session.active()):
            if turn["role"] == "user" and turn["text"].strip():
                return turn["text"].strip()
        return ""

    def _active_dossiers(self):
        # Include recent file/tool dossiers attached on or immediately before the latest user turn.
        dossiers = []
        seen_user = False
        for turn in reversed(self.session.active()):
            if turn["role"] == "user":
                if seen_user:
                    break
                seen_user = True
            elif turn["role"] in ("file", "tool"):
                dossiers.append(turn["text"])
            elif seen_user:
                break
        return "\n\n".join(reversed(dossiers))

    def _in_catalogue(self):
        backends = getattr(self.client, "backends", ())
        if not isinstance(backends, (tuple, list)):
            return False
        return any(b.url == self.backend.url for b in backends)

    def _witness_backend(self):
        if not self._in_catalogue():
            return self.backend
        if self.backend.kind in ("kobold", "chat") and (
            "qwen3" in self.backend.model.lower() or self.backend.kind == "chat"
        ):
            return self.backend
        for preferred in ("remote-gpu", "local-31b-instruct"):
            candidate = next(
                (b for b in self.client.backends if b.name == preferred), None
            )
            if candidate is not None and self.client.probe(candidate):
                resolved = self.client._with_live_kobold_model(candidate)
                if "base" not in resolved.model.lower():
                    return resolved
        return self.backend

    def _counter_backend(self):
        if not self._in_catalogue():
            return self.backend
        for candidate in self.client.backends:
            if (
                candidate.url != self.backend.url
                and not candidate.remote
                and not candidate.match_model
                and candidate.name != "local-128b-solo"
                and self.client.probe(candidate)
            ):
                return self.client._with_live_kobold_model(candidate)
        return self.backend

    def _witness_distill(self, instruction, material, max_tokens=200, temp=0.15):
        witness = self._witness_backend()
        if witness.kind == "kobold" and "qwen3" in witness.model.lower():
            prompt = (
                f"<|im_start|>system\n{instruction}<|im_end|>\n"
                f"<|im_start|>user\n{material}<|im_end|>\n"
                "<|im_start|>assistant\n"
            )
            stops = ["<|im_end|>"]
        elif witness.kind == "chat":
            prompt = f"{instruction}\n\n{material}"
            stops = []
        else:
            prompt = (
                f"=== OUTSIDE WITNESS ===\nRule: {instruction}\n\n"
                f"{material}\n\n=== DISTILLED ===\n"
            )
            stops = ["\n===", "\n[operator"]
        raw = self.client.generate(
            witness, prompt, stops, temp, max_tokens, scrub_dashes=True
        ).strip()
        if raw.startswith("```") and raw.endswith("```"):
            lines = raw.splitlines()
            raw = "\n".join(lines[1:-1]).strip()
        return raw, witness

    def _snapshot_state(self, **overrides):
        snap = {
            "chalkboard": self.session.settings.get("chalkboard", ""),
            "slate": self.session.settings.get("slate", ""),
            "slate_rev": int(self.session.settings.get("slate_rev", 0)),
            "crystal": self.session.settings.get("crystal", ""),
            "last_probe": self.session.settings.get("last_probe", ""),
        }
        snap.update(overrides)
        return snap

    def _run_read_tools(self, text):
        if not self.session.settings["read_tools"]:
            return
        commands = re.findall(r"^\$ (.+)$", text, re.MULTILINE)
        if len(commands) > 4:
            raise Refused("a turn may request at most four read tools")
        for command in commands:
            result = self.workspace.command(command)
            dossier = f"=== TOOL: {command} ===\n{result}\n=== END TOOL ==="
            self.session.add("tool", dossier, self.backend, command=command)
            self.output(visible(dossier))

    def _is_live_tty(self):
        return self.output is print and self.input is input and sys.stdout.isatty()

    @staticmethod
    def _clean_stage_slop(text, frame):
        if frame == "raw" or not text:
            return text
        cleaned = re.sub(r"\*[A-Za-z]+(?:\s+[^*\n]+){3,}\*\s*", "", text)
        return cleaned

    @staticmethod
    def _has_placeholder_slop(text):
        if not text:
            return True
        if re.search(
            r"<(?:distinct|one concrete|mechanism|option|insert|placeholder|your |fill )[^>]*>",
            text,
            re.IGNORECASE,
        ):
            return True
        fork_match = re.search(
            r"(?:\[A\]|\(a\)|A[).:])\s*(.+?)\s+vs\.?\s+(?:\[B\]|\(b\)|B[).:])\s*(.+?)(?:\n|$)",
            text,
            re.IGNORECASE,
        )
        if fork_match:
            left = re.sub(r"\W+", " ", fork_match.group(1).lower()).strip()
            right = re.sub(r"\W+", " ", fork_match.group(2).lower()).strip()
            if not left or not right or left == right:
                return True
        return False

    @staticmethod
    def _decode_history_entries(raw_text):
        entries = []
        for line in raw_text.splitlines():
            if not line or line == "_HiStOrY_V2_":
                continue
            decoded = re.sub(
                r"\\([0-3][0-7]{2})",
                lambda m: chr(int(m.group(1), 8)),
                line,
            )
            decoded = decoded.replace("\\n", "\n").strip()
            if decoded and (not entries or entries[-1] != decoded):
                entries.append(decoded)
        return entries[-500:]

    @staticmethod
    def _encode_history_entries(entries):
        lines = ["_HiStOrY_V2_"]
        for entry in entries[-500:]:
            clean = entry.replace("\r\n", "\n").replace("\r", "\n").strip()
            if not clean:
                continue
            escaped = (
                clean.replace("\\", "\\134")
                .replace(" ", "\\040")
                .replace("\t", "\\011")
                .replace("\n", "\\012")
            )
            lines.append(escaped)
        return "\n".join(lines) + "\n"

    _CSI_U_SHIFT_MAP = dict(zip("1234567890-=[]\\;',./`", '!@#$%^&*()_+{}|:"<>?~'))

    @staticmethod
    def _term_char_width(ch):
        import unicodedata

        code = ord(ch)
        if code < 32 or 0x7F <= code < 0xA0:
            return 0
        if unicodedata.combining(ch) or unicodedata.category(ch) in (
            "Mn",
            "Me",
            "Cf",
        ):
            return 0
        if unicodedata.east_asian_width(ch) in ("W", "F"):
            return 2
        return 1

    @classmethod
    def _format_tty_display(cls, chars):
        pieces = []
        for ch in chars:
            if ch == "\n":
                pieces.append(" ↵ ")
            elif ch == "\t":
                pieces.append("    ")
            elif ord(ch) < 32:
                pieces.append("^" + chr(ord(ch) + 64))
            elif ord(ch) == 0x7F:
                pieces.append("^?")
            elif 0x80 <= ord(ch) < 0xA0:
                pieces.append("?")
            else:
                pieces.append(ch)
        return "".join(pieces)

    @classmethod
    def _layout_tty_cells(cls, text, cols, start_row=0, start_col=0):
        cols = max(1, int(cols))
        row, col = start_row, start_col
        for ch in text:
            w = cls._term_char_width(ch)
            if w <= 0:
                continue
            if w > cols:
                w = cols
            if col + w > cols:
                row += 1
                col = w
            else:
                col += w
                if col == cols:
                    row += 1
                    col = 0
        return row, col

    def _tty_read_line(self, prompt_label, history_entries=None):
        """Multi-row wrap-aware raw TTY line editor immune to macOS libedit CSI-u / OSC / paste bugs."""
        import codecs
        import select
        import termios
        import tty

        fd = sys.stdin.fileno()
        out = sys.stdout
        old_attrs = termios.tcgetattr(fd)
        history_list = list(history_entries or [])
        hist_idx = len(history_list)
        saved_draft = ""
        buf = []
        cursor = 0
        in_paste = False
        decoder = codecs.getincrementaldecoder("utf-8")("replace")
        pending = bytearray()
        rendered_cursor_row = 0
        rendered_end_row = 0
        prev_prefix_text = prompt_label
        prev_cols = 0

        def get_term_size():
            for candidate_fd in (out.fileno(), fd):
                try:
                    sz = os.get_terminal_size(candidate_fd)
                    if sz.columns > 0 and sz.lines > 0:
                        return max(20, sz.columns), max(4, sz.lines)
                except (OSError, ValueError):
                    continue
            return 80, 24

        def build_viewport(cols, rows):
            display_after = self._format_tty_display(buf[cursor:])
            display_before = self._format_tty_display(buf[:cursor])
            full_text = prompt_label + display_before + display_after
            prefix_text = prompt_label + display_before
            max_rows = max(2, rows - 2)
            end_row, _ = self._layout_tty_cells(full_text, cols)
            if end_row < max_rows:
                return full_text, prefix_text
            # Huge multi-screen paste: window around cursor so row 0 never scrolls off viewport.
            budget = max(32, (max_rows - 1) * cols - len(prompt_label) - 24)
            half = max(16, budget // 2)
            left_trimmed = len(display_before) > half
            right_trimmed = len(display_after) > half
            left_slice = display_before[-half:] if left_trimmed else display_before
            right_slice = display_after[:half] if right_trimmed else display_after
            lead = "... " if left_trimmed else ""
            tail = f" ... [{len(buf)} chars]" if right_trimmed else ""
            win_prefix = prompt_label + lead + left_slice
            win_full = win_prefix + right_slice + tail
            return win_full, win_prefix

        def redraw(*, move_to_end=False):
            nonlocal rendered_cursor_row, rendered_end_row, prev_prefix_text, prev_cols
            cols, rows = get_term_size()
            if prev_cols and prev_cols != cols:
                rendered_cursor_row, _ = self._layout_tty_cells(prev_prefix_text, cols)
            full_text, prefix_text = build_viewport(cols, rows)
            seq_out = []
            if rendered_cursor_row > 0:
                seq_out.append(f"\x1b[{rendered_cursor_row}A")
            seq_out.append("\r\x1b[J")
            seq_out.append(full_text)
            end_row, end_col = self._layout_tty_cells(full_text, cols)
            # Resolve VT100/Ghostty/tmux delayed-wrap (xenl) when ending on exact right margin.
            if full_text and end_col == 0:
                seq_out.append(" \r")
            if move_to_end:
                target_row, target_col = end_row, end_col
            else:
                target_row, target_col = self._layout_tty_cells(prefix_text, cols)
            up = end_row - target_row
            if up > 0:
                seq_out.append(f"\x1b[{up}A")
            seq_out.append("\r")
            if target_col > 0:
                seq_out.append(f"\x1b[{target_col}C")
            out.write("".join(seq_out))
            out.flush()
            rendered_cursor_row = target_row
            rendered_end_row = end_row
            prev_prefix_text = full_text if move_to_end else prefix_text
            prev_cols = cols

        def insert_text(text):
            nonlocal cursor
            if not text:
                return
            for ch in text:
                buf.insert(cursor, ch)
                cursor += 1

        def delete_word_backward():
            nonlocal cursor
            while cursor > 0 and buf[cursor - 1].isspace():
                buf.pop(cursor - 1)
                cursor -= 1
            while cursor > 0 and not buf[cursor - 1].isspace():
                buf.pop(cursor - 1)
                cursor -= 1

        def move_word_left():
            nonlocal cursor
            while cursor > 0 and not buf[cursor - 1].isalnum():
                cursor -= 1
            while cursor > 0 and buf[cursor - 1].isalnum():
                cursor -= 1

        def move_word_right():
            nonlocal cursor
            while cursor < len(buf) and not buf[cursor].isalnum():
                cursor += 1
            while cursor < len(buf) and buf[cursor].isalnum():
                cursor += 1

        def history_prev():
            nonlocal hist_idx, saved_draft, cursor
            if not history_list:
                return
            if hist_idx == len(history_list):
                saved_draft = "".join(buf)
            if hist_idx > 0:
                hist_idx -= 1
                buf[:] = list(history_list[hist_idx])
                cursor = len(buf)

        def history_next():
            nonlocal hist_idx, cursor
            if not history_list:
                return
            if hist_idx < len(history_list):
                hist_idx += 1
                replacement = (
                    saved_draft
                    if hist_idx == len(history_list)
                    else history_list[hist_idx]
                )
                buf[:] = list(replacement)
                cursor = len(buf)

        def clear_screen():
            nonlocal rendered_cursor_row, rendered_end_row, prev_prefix_text
            out.write("\x1b[2J\x1b[H")
            out.flush()
            rendered_cursor_row = 0
            rendered_end_row = 0
            prev_prefix_text = ""

        def read_more(timeout):
            if select.select([fd], [], [], timeout)[0]:
                try:
                    chunk = os.read(fd, 65536)
                except OSError:
                    return b""
                if chunk:
                    pending.extend(chunk)
                    return chunk
            return b""

        def consume_escape():
            """Consume one terminal escape sequence starting after ESC (0x1b)."""
            nonlocal cursor, hist_idx, saved_draft, in_paste
            if not pending:
                read_more(0.025)
            if not pending:
                return None  # Bare Esc: ignore cleanly without typing garbage.
            lead = pending.pop(0)

            # Alt+b / Alt+f / Alt+Backspace / ST (\x1b\\)
            if lead in (ord("b"), ord("B")):
                move_word_left()
                return None
            if lead in (ord("f"), ord("F")):
                move_word_right()
                return None
            if lead in (0x7F, 0x08):
                delete_word_backward()
                return None
            if lead in (0x0D, 0x0A):
                insert_text("\n")
                return None
            if lead == ord("\\"):
                return None

            # SS3 (\x1bO...) arrow / Home / End keys
            if lead == ord("O"):
                if not pending:
                    read_more(0.025)
                if pending:
                    code = pending.pop(0)
                    if code == ord("D") and cursor > 0:
                        cursor -= 1
                    elif code == ord("C") and cursor < len(buf):
                        cursor += 1
                    elif code == ord("H"):
                        cursor = 0
                    elif code == ord("F"):
                        cursor = len(buf)
                return None

            # OSC / DCS / APC / PM (\x1b] ... BEL or ST) -> discard completely!
            if lead in (ord("]"), ord("P"), ord("_"), ord("^")):
                deadline = time.monotonic() + 0.08
                while time.monotonic() < deadline:
                    if not pending and not read_more(0.015):
                        break
                    while pending:
                        b = pending.pop(0)
                        if b == 0x07:
                            return None
                        if b == 0x1B:
                            if not pending:
                                read_more(0.015)
                            if pending and pending[0] == ord("\\"):
                                pending.pop(0)
                            return None
                return None

            # CSI (\x1b[ ... final byte 0x40..0x7E)
            if lead == ord("["):
                seq = bytearray()
                deadline = time.monotonic() + 0.08
                final = None
                while time.monotonic() < deadline:
                    if not pending and not read_more(0.015):
                        break
                    while pending:
                        b = pending.pop(0)
                        if 0x40 <= b <= 0x7E:
                            final = chr(b)
                            break
                        seq.append(b)
                    if final is not None:
                        break
                params = seq.decode("latin1", errors="ignore")
                if final is None:
                    return None

                # Focus in/out (\x1b[I, \x1b[O) or DSR/mouse (\x1b[...R, M, m) -> swallow!
                if final in ("I", "O", "R", "M", "m", "n", "t"):
                    return None

                # Bracketed paste start/end (\x1b[200~, \x1b[201~)
                if final == "~":
                    if params == "200":
                        in_paste = True
                        return None
                    if params == "201":
                        in_paste = False
                        return None
                    if params in ("1", "7"):
                        cursor = 0
                        return None
                    if params in ("4", "8"):
                        cursor = len(buf)
                        return None
                    if params == "3":
                        if cursor < len(buf):
                            buf.pop(cursor)
                        return None
                    # xterm modifyOtherKeys: \x1b[27;mod;codepoint~
                    if params.startswith("27;"):
                        parts = params.split(";")
                        if len(parts) >= 3 and parts[2].isdigit():
                            mod = int(parts[1]) if parts[1].isdigit() else 1
                            cp = int(parts[2])
                            return handle_modified_codepoint(cp, mod, 1)
                    return None

                # Kitty / Ghostty / tmux CSI-u: \x1b[key(:shifted(:base)?)?(;mod(:event)?)?(;text)?u
                if final == "u":
                    fields = params.split(";")
                    key_parts = fields[0].split(":")
                    if not key_parts[0].isdigit():
                        return None
                    cp = int(key_parts[0])
                    shifted_cp = (
                        int(key_parts[1])
                        if len(key_parts) >= 2 and key_parts[1].isdigit()
                        else None
                    )
                    mod = 1
                    ev_type = 1
                    if len(fields) >= 2 and fields[1]:
                        mod_parts = fields[1].split(":")
                        if mod_parts[0].isdigit():
                            mod = int(mod_parts[0])
                        if len(mod_parts) >= 2 and mod_parts[1].isdigit():
                            ev_type = int(mod_parts[1])
                    assoc_text = ""
                    if len(fields) >= 3 and fields[2]:
                        assoc_chars = []
                        for t_part in fields[2].split(":"):
                            if t_part.isdigit():
                                t_cp = int(t_part)
                                if 32 <= t_cp <= 0x10FFFF and not (
                                    0xE000 <= t_cp <= 0xF8FF
                                ):
                                    assoc_chars.append(chr(t_cp))
                        assoc_text = "".join(assoc_chars)
                    return handle_modified_codepoint(
                        cp, mod, ev_type, shifted_cp=shifted_cp, assoc_text=assoc_text
                    )

                # Standard CSI cursor & history navigation (\x1b[1;modD etc.)
                csi_parts = params.split(";")
                csi_mod = (
                    int(csi_parts[1].split(":")[0])
                    if len(csi_parts) >= 2 and csi_parts[1].split(":")[0].isdigit()
                    else 1
                )
                csi_bits = max(0, csi_mod - 1)
                if final == "D":  # Left
                    if csi_bits & 8:
                        cursor = 0
                    elif csi_bits & (2 | 4):
                        move_word_left()
                    elif cursor > 0:
                        cursor -= 1
                elif final == "C":  # Right
                    if csi_bits & 8:
                        cursor = len(buf)
                    elif csi_bits & (2 | 4):
                        move_word_right()
                    elif cursor < len(buf):
                        cursor += 1
                elif final == "H":
                    cursor = 0
                elif final == "F":
                    cursor = len(buf)
                elif final == "A":  # Up
                    history_prev()
                elif final == "B":  # Down
                    history_next()
                return None

            return None

        def handle_modified_codepoint(
            cp, mod, ev_type, *, shifted_cp=None, assoc_text=""
        ):
            nonlocal cursor
            if ev_type == 3:  # Key release event in Kitty protocol: ignore!
                return None
            bits = max(0, mod - 1)
            shift = bool(bits & 1)
            alt = bool(bits & 2)
            ctrl = bool(bits & 4)
            super_mod = bool(bits & 8)

            # Kitty functional keycodes (arrows, Home, End, Delete, KP_Enter)
            if cp == 57414:
                cp = 13
            elif cp == 57349:  # Forward Delete
                if cursor < len(buf):
                    buf.pop(cursor)
                return None
            elif cp == 57350:  # Left
                if super_mod:
                    cursor = 0
                elif alt or ctrl:
                    move_word_left()
                elif cursor > 0:
                    cursor -= 1
                return None
            elif cp == 57351:  # Right
                if super_mod:
                    cursor = len(buf)
                elif alt or ctrl:
                    move_word_right()
                elif cursor < len(buf):
                    cursor += 1
                return None
            elif cp == 57352:  # Up
                history_prev()
                return None
            elif cp == 57353:  # Down
                history_next()
                return None
            elif cp == 57356:  # Home
                cursor = 0
                return None
            elif cp == 57357:  # End
                cursor = len(buf)
                return None

            if ctrl and not (alt or super_mod):
                low_ch = chr(cp).lower() if 0 < cp < 128 else ""
                if low_ch == "c":
                    return "interrupt"
                if low_ch == "d":
                    if not buf:
                        return "eof"
                    if cursor < len(buf):
                        buf.pop(cursor)
                    return None
                if low_ch == "a":
                    cursor = 0
                    return None
                if low_ch == "e":
                    cursor = len(buf)
                    return None
                if low_ch == "u" or cp in (127, 8):
                    buf[:cursor] = []
                    cursor = 0
                    return None
                if low_ch == "k":
                    buf[cursor:] = []
                    return None
                if low_ch == "w":
                    delete_word_backward()
                    return None
                if low_ch == "p":
                    history_prev()
                    return None
                if low_ch == "n":
                    history_next()
                    return None
                if low_ch == "l":
                    clear_screen()
                    return None
                if low_ch == "h":
                    if cursor > 0:
                        buf.pop(cursor - 1)
                        cursor -= 1
                    return None
                if low_ch == "b":
                    if cursor > 0:
                        cursor -= 1
                    return None
                if low_ch == "f":
                    if cursor < len(buf):
                        cursor += 1
                    return None
                return None

            if cp in (13, 10):  # Enter
                if shift or alt or in_paste:
                    insert_text("\n")
                    return None
                return "submit"
            if cp == 9 and not (ctrl or alt or super_mod):  # Tab
                if in_paste:
                    insert_text("    ")
                else:
                    trigger_completion()
                return None
            if cp in (127, 8):  # Backspace
                if super_mod:
                    buf[:cursor] = []
                    cursor = 0
                elif alt:
                    delete_word_backward()
                elif cursor > 0:
                    buf.pop(cursor - 1)
                    cursor -= 1
                return None
            if alt and not (ctrl or super_mod) and 0 < cp < 128:
                low_alt = chr(cp).lower()
                if low_alt == "b":
                    move_word_left()
                    return None
                if low_alt == "f":
                    move_word_right()
                    return None
            if cp == 27 or super_mod or (0xE000 <= cp <= 0xF8FF):
                return None
            if assoc_text:
                insert_text(assoc_text)
                return None
            if shift and shifted_cp is not None and 32 <= shifted_cp <= 0x10FFFF:
                insert_text(chr(shifted_cp))
                return None
            if 32 <= cp <= 0x10FFFF:
                ch = chr(cp)
                if shift:
                    if "a" <= ch <= "z":
                        ch = ch.upper()
                    elif ch in self._CSI_U_SHIFT_MAP:
                        ch = self._CSI_U_SHIFT_MAP[ch]
                insert_text(ch)
            return None

        def trigger_completion():
            nonlocal cursor, rendered_cursor_row, rendered_end_row, prev_prefix_text
            before = "".join(buf[:cursor])
            token_start = (
                max(before.rfind(" "), before.rfind("\t"), before.rfind("\n")) + 1
            )
            prefix = before[token_start:]
            if not prefix:
                return
            matches = []
            state = 0
            while state < 64:
                cand = self.complete(prefix, state)
                if cand is None:
                    break
                matches.append(cand)
                state += 1
            if not matches:
                return
            if len(matches) == 1:
                replacement = matches[0]
            else:
                common = os.path.commonprefix(matches)
                if len(common) > len(prefix):
                    replacement = common
                else:
                    redraw(move_to_end=True)
                    out.write(
                        "\r\n  " + "  ".join(m.strip() for m in matches[:12]) + "\r\n"
                    )
                    out.flush()
                    rendered_cursor_row = 0
                    rendered_end_row = 0
                    prev_prefix_text = ""
                    return
            buf[token_start:cursor] = list(replacement)
            cursor = token_start + len(replacement)

        try:
            tty.setraw(fd, termios.TCSADRAIN)
            out.write("\x1b[?2004h")
            redraw()
            while True:
                if not pending:
                    chunk = os.read(fd, 65536)
                    if not chunk:
                        redraw(move_to_end=True)
                        out.write("\r\n")
                        out.flush()
                        raise EOFError()
                    pending.extend(chunk)

                while pending:
                    b = pending.pop(0)
                    if b == 0x1B:
                        text_piece = decoder.decode(b"", final=False)
                        if text_piece:
                            insert_text(text_piece)
                        action = consume_escape()
                        if action == "submit":
                            redraw(move_to_end=True)
                            out.write("\r\n")
                            out.flush()
                            return "".join(buf)
                        if action == "interrupt":
                            redraw(move_to_end=True)
                            out.write("^C\r\n")
                            out.flush()
                            raise KeyboardInterrupt()
                        if action == "eof":
                            redraw(move_to_end=True)
                            out.write("\r\n")
                            out.flush()
                            raise EOFError()
                        continue

                    if b < 0x20 or b == 0x7F:
                        if b in (0x0D, 0x0A):  # CR / LF
                            if in_paste:
                                insert_text("\n")
                                continue
                            redraw(move_to_end=True)
                            out.write("\r\n")
                            out.flush()
                            return "".join(buf)
                        if b == 0x03:  # Ctrl+C
                            redraw(move_to_end=True)
                            out.write("^C\r\n")
                            out.flush()
                            raise KeyboardInterrupt()
                        if b == 0x04:  # Ctrl+D
                            if not buf:
                                redraw(move_to_end=True)
                                out.write("\r\n")
                                out.flush()
                                raise EOFError()
                            if cursor < len(buf):
                                buf.pop(cursor)
                            continue
                        if b in (0x7F, 0x08):  # Backspace
                            if cursor > 0:
                                buf.pop(cursor - 1)
                                cursor -= 1
                            continue
                        if b == 0x09:  # Tab
                            if in_paste:
                                insert_text("    ")
                            else:
                                trigger_completion()
                            continue
                        if b == 0x01:  # Ctrl+A
                            cursor = 0
                            continue
                        if b == 0x05:  # Ctrl+E
                            cursor = len(buf)
                            continue
                        if b == 0x15:  # Ctrl+U
                            buf[:cursor] = []
                            cursor = 0
                            continue
                        if b == 0x0B:  # Ctrl+K
                            buf[cursor:] = []
                            continue
                        if b == 0x17:  # Ctrl+W
                            delete_word_backward()
                            continue
                        if b == 0x10:  # Ctrl+P
                            history_prev()
                            continue
                        if b == 0x0E:  # Ctrl+N
                            history_next()
                            continue
                        if b == 0x0C:  # Ctrl+L
                            clear_screen()
                            continue
                        continue

                    decoded_char = decoder.decode(bytes([b]), final=False)
                    if decoded_char:
                        insert_text(decoded_char)

                redraw()
        finally:
            try:
                out.write("\x1b[?2004l")
                out.flush()
            except OSError:
                pass
            termios.tcsetattr(fd, termios.TCSADRAIN, old_attrs)

    def _read_interactive_input(self, prompt_label, history_entries=None):
        if self.input is not input or not sys.stdin.isatty() or not sys.stdout.isatty():
            return self.input(prompt_label)
        result = self._tty_read_line(prompt_label, history_entries=history_entries)
        line_count = len(result.splitlines())
        if line_count > 1:
            print(
                f"  [absorbed {line_count}-line paste as 1 turn]",
                file=sys.stderr,
            )
        return result

    def _generate_triad(self):
        seed = self._last_user_seed()
        if not seed:
            raise Refused("triad requires a seed or whisper first")
        frame = self.session.settings["frame"]
        frame_lens = FRAME_GUIDES.get(frame, "")
        workspace = Path(self.session.cwd).name
        prev_board = self.session.settings.get("chalkboard", "").strip()
        dossiers = self._active_dossiers()
        counter = self._counter_backend()
        temp = self.session.settings["temp"]
        live_tty = self._is_live_tty()

        frame_seed = (
            frame_prefix(frame, self.session.cwd) + "\n\n" if frame != "raw" else ""
        )
        arena = (
            frame_seed + f"=== WITNESSED ARENA ({workspace} // frame: {frame}) ===\n"
            "Two technical minds ([proposer] and [skeptic]) spar in single-paragraph mechanism cuts; roleplay, filler, and vague nouns are banned.\n"
            f"Active Lens ({frame}): {frame_lens}\n"
            "[operator (whisper)]: why do naive retry storms collapse a distributed queue?\n"
            "[proposer]: Retry traffic multiplies arrival rate lambda by 1/(1 - p_timeout) right as service rate mu drops under lock contention, driving utilization rho = lambda_eff / mu past 1 into metastable congestion collapse even after upstream load returns to normal.\n"
            "[skeptic]: That assumes homogeneous timeouts; in practice jittered backoff still collapses if worker leases outlive client deadlines, because zombie work holds memory locks on requests the caller already abandoned.\n"
            "[proposer]: Enforce deadline-budget propagation with hard lease cancellation on client disconnect so abandoned work frees its slot in O(1) before any retry arrives.\n\n"
            f"Pinned Chalkboard:\n{prev_board or '(round 1 - empty)'}\n"
        )
        if dossiers:
            arena += f"\n{dossiers}\n"
        arena += f"\n[operator (whisper)]: {seed}\n[proposer]:"
        stops = [
            "\n",
            "[skeptic]:",
            "[proposer]:",
            "[operator",
            "===",
            "Pinned Chalkboard:",
            "(round ",
        ]

        if live_tty:
            print(
                f"=== INNER WHEEL ({self.backend.name} x {counter.name} · lens={frame}) ==="
            )
        v1 = self._clean_stage_slop(
            self.client.generate(self.backend, arena, stops, temp, 180).strip(), frame
        )
        if live_tty:
            print(visible(f"[proposer]: {v1}"))
        arena_v2 = f"{arena} {v1}\n[skeptic]:"
        v2 = self._clean_stage_slop(
            self.client.generate(
                counter, arena_v2, stops, min(1.35, max(0.85, temp)), 170
            ).strip(),
            frame,
        )
        if live_tty:
            print(visible(f"[skeptic]: {v2}"))
        arena_v3 = f"{arena} {v1}\n[skeptic]: {v2}\n[proposer]:"
        v3 = self._clean_stage_slop(
            self.client.generate(self.backend, arena_v3, stops, temp, 180).strip(),
            frame,
        )
        if live_tty:
            print(visible(f"[proposer]: {v3}"))

        board_material = (
            f"Previous Chalkboard:\n{prev_board or '(none)'}\n\n"
            f"Whisper: {seed}\n"
            f"[proposer]: {v1}\n[skeptic]: {v2}\n[proposer]: {v3}"
        )
        new_board, witness = self._witness_distill(
            "Maintain the 3-line Outside Witness Chalkboard. Output ONLY three compact lines starting with 'BEDROCK:', 'FAULT LINE:', and 'UNASKED:'. No preamble.",
            board_material,
            max_tokens=200,
        )
        rendered_text = (
            f"=== OUTSIDE WITNESS CHALKBOARD ({witness.name}) ===\n{new_board}\n"
            f"=== INNER WHEEL ({self.backend.name} x {counter.name}) ===\n"
            f"[proposer]: {v1}\n[skeptic]: {v2}\n[proposer]: {v3}"
        )
        snap = self._snapshot_state(chalkboard=new_board)
        self.session.configure(chalkboard=new_board)
        turn = self.session.add(
            "shoggoth",
            rendered_text,
            self.backend,
            candidates=[rendered_text],
            mode="triad",
            chalkboard=new_board,
            volleys=[v1, v2, v3],
            witness_backend=witness.name,
            counter_backend=counter.name,
            mode_state=snap,
        )
        if live_tty:
            print(
                visible(
                    f"=== OUTSIDE WITNESS CHALKBOARD ({witness.name}) ===\n{new_board}"
                )
            )
        else:
            self.output(visible(rendered_text))
        self._run_read_tools(rendered_text)
        return turn

    def _generate_slate(self):
        whisper = self._last_user_seed()
        if not whisper:
            raise Refused("slate requires a seed or whisper first")
        frame = self.session.settings["frame"]
        frame_lens = FRAME_GUIDES.get(frame, "")
        who = speaker(frame) or "slate"
        prev_slate = self.session.settings.get("slate", "").strip()
        rev = int(self.session.settings.get("slate_rev", 0)) + 1
        dossiers = self._active_dossiers()
        is_qwen_instruct = (
            self.backend.kind == "kobold" and "qwen3" in self.backend.model.lower()
        ) or self.backend.kind == "chat"
        frame_seed = frame_prefix(frame, self.session.cwd) if frame != "raw" else ""

        if is_qwen_instruct:
            sys_rule = (
                f"You maintain a 1-page Living Slate artifact under lens '{frame}' ({frame_lens}). "
                "You are NEVER a conversational assistant: never greet the user, never ask 'How can I help you today?', "
                "and never output chatty preamble or placeholders.\n"
                + (f"\nReference voice exemplar:\n{frame_seed}\n" if frame_seed else "")
            )
            if not prev_slate:
                instruction = (
                    sys_rule
                    + "\nSynthesize a sharp, structured 1-page Living Slate (12-26 lines: THESIS, GOVERNING MECHANISM, INVARIANTS, FAULT LINE) "
                    "directly from the user's seed using concrete mechanisms and exact operators."
                )
                material = (
                    f"{dossiers}\n\nSeed: {whisper}".strip() if dossiers else whisper
                )
            else:
                instruction = (
                    sys_rule
                    + "\nMorph CURRENT SLATE in place to apply STEERING WHISPER (<= 28 lines total). "
                    "Preserve valid untouched lines verbatim, cut dead weight, and output ONLY the updated Slate."
                )
                material = (
                    (f"{dossiers}\n\n" if dossiers else "")
                    + f"--- CURRENT SLATE ---\n{prev_slate}\n\n--- STEERING WHISPER ---\n{whisper}"
                )
            if self.backend.kind == "chat":
                slate_prompt = f"{instruction}\n\n{material}"
                slate_stops = []
            else:
                slate_prompt = (
                    f"<|im_start|>system\n{instruction}<|im_end|>\n"
                    f"<|im_start|>user\n{material}<|im_end|>\n"
                    "<|im_start|>assistant\n"
                )
                slate_stops = ["<|im_end|>"]
            new_slate = self.client.generate(
                self.backend,
                slate_prompt,
                slate_stops,
                min(self.session.settings["temp"], 0.85),
                650,
                scrub_dashes=(frame != "raw"),
            ).strip()
        else:
            exemplar_slate = (
                "[operator]: Draft Living Slate (rev 1): memory is not stored in static addresses, it is reconstructed from boundary constraints\n"
                f"[{who}]:\n"
                "# THESIS: BOUNDARY-RECONSTRUCTED MEMORY\n"
                "- Storage is not an archive of frozen slots; the medium tunes coupling weights so present boundary flux re-excites only eigenmodes compatible with past constraints.\n"
                "## GOVERNING MECHANISM\n"
                "- Recall = projection onto low-damping attractors of coupling operator K(x, x') under current boundary drive J_b.\n"
                "- Forgetting = spectral crowding when new constraints rotate overlapping eigenspaces faster than dissipation separates them.\n"
                "## FALSIFIABLE INVARIANT\n"
                "- Perturbing bulk nodes at fixed boundary holonomy leaves recall intact; perturbing boundary phase destroys recall globally.\n"
                "=== END SLATE ==="
            )
            if not prev_slate:
                prompt = (
                    (f"{frame_seed}\n\n" if frame_seed else "")
                    + f"=== LIVING SLATE ({Path(self.session.cwd).name} // lens: {frame}) ===\n"
                    + exemplar_slate
                    + "\n\n"
                    + (f"{dossiers}\n\n" if dossiers else "")
                    + f"[operator]: Draft Living Slate (rev 1): {whisper}\n"
                    + f"[{who}]:\n"
                )
            else:
                prompt = (
                    (f"{frame_seed}\n\n" if frame_seed else "")
                    + f"=== LIVING SLATE ({Path(self.session.cwd).name} // lens: {frame}) ===\n"
                    + (f"{dossiers}\n\n" if dossiers else "")
                    + f"--- CURRENT SLATE (rev {rev - 1}) ---\n{prev_slate}\n--- END CURRENT SLATE ---\n\n"
                    + f"[operator]: Morph CURRENT SLATE in place into rev {rev} (<= 28 lines, preserve valid lines verbatim, apply change directly with zero chatter): {whisper}\n"
                    + f"[{who}]:\n"
                )
            new_slate = self._clean_stage_slop(
                self.client.generate(
                    self.backend,
                    prompt,
                    [
                        "\n=== END SLATE",
                        "=== END SLATE",
                        "\n--- END",
                        "\n=== LIVING SLATE",
                        "\n[operator]:",
                        "\n[operator]",
                    ],
                    min(self.session.settings["temp"], 0.92),
                    650,
                    scrub_dashes=(frame != "raw"),
                ).strip(),
                frame,
            )
        if new_slate.startswith("```") and new_slate.endswith("```"):
            new_slate = "\n".join(new_slate.splitlines()[1:-1]).strip()

        prev_lines = set(
            line.strip() for line in prev_slate.splitlines() if line.strip()
        )
        marked_lines = []
        for line in new_slate.splitlines():
            prefix = (
                "+ "
                if (prev_slate and line.strip() and line.strip() not in prev_lines)
                else "  "
            )
            marked_lines.append(prefix + line)
        display = f"=== LIVING SLATE (rev {rev}) ===\n" + "\n".join(marked_lines)
        snap = self._snapshot_state(slate=new_slate, slate_rev=rev)
        self.session.configure(slate=new_slate, slate_rev=rev)
        turn = self.session.add(
            "shoggoth",
            display,
            self.backend,
            candidates=[new_slate],
            mode="slate",
            slate=new_slate,
            slate_rev=rev,
            mode_state=snap,
        )
        self.output(visible(display))
        self._run_read_tools(new_slate)
        return turn

    @staticmethod
    def _first_sentence(text):
        cleaned = " ".join(text.strip().splitlines()).strip()
        cleaned = re.sub(r"^(?:\[[^\]]+\]:\s*)+", "", cleaned).strip()
        if not cleaned:
            return ""
        match = re.search(r"^(.{12,}?[.!?])(?:\s+|$)", cleaned)
        return match.group(1).strip() if match else cleaned

    def _read_geiger_action(self):
        if self.input is input and sys.stdin.isatty():
            import select
            import termios
            import tty

            while True:
                fd = sys.stdin.fileno()
                old_attrs = termios.tcgetattr(fd)
                ch = ""
                try:
                    tty.setraw(fd, termios.TCSADRAIN)
                    sys.stdout.write(
                        "  [Space/Enter=hot | Tab/m=mutate | u=undo | s=splice | q=done] "
                    )
                    sys.stdout.flush()
                    while True:
                        raw_b = os.read(fd, 1)
                        if not raw_b:
                            ch = "\x04"
                            break
                        if raw_b != b"\x1b":
                            ch = raw_b.decode("latin1", errors="ignore")
                            break
                        # Bare Esc quits; CSI-u / OSC / focus sequences are drained cleanly.
                        if not select.select([fd], [], [], 0.025)[0]:
                            ch = "\x1b"
                            break
                        nxt = os.read(fd, 1)
                        if nxt in (b"]", b"P", b"_", b"^"):
                            deadline = time.monotonic() + 0.08
                            prev_esc = False
                            while (
                                time.monotonic() < deadline
                                and select.select([fd], [], [], 0.015)[0]
                            ):
                                b_osc = os.read(fd, 1)
                                if b_osc == b"\x07" or (prev_esc and b_osc == b"\\"):
                                    break
                                prev_esc = b_osc == b"\x1b"
                            continue
                        if nxt == b"[":
                            seq = bytearray()
                            final_ch = ""
                            deadline = time.monotonic() + 0.08
                            while (
                                time.monotonic() < deadline
                                and select.select([fd], [], [], 0.015)[0]
                            ):
                                b_csi = os.read(fd, 1)
                                if not b_csi:
                                    break
                                if 0x40 <= b_csi[0] <= 0x7E:
                                    final_ch = chr(b_csi[0])
                                    break
                                seq.append(b_csi[0])
                            if final_ch == "u":
                                fields = seq.decode("latin1", errors="ignore").split(
                                    ";"
                                )
                                cp_str = fields[0].split(":")[0]
                                ev_str = (
                                    fields[1].split(":")[1]
                                    if len(fields) >= 2 and ":" in fields[1]
                                    else "1"
                                )
                                if ev_str != "3" and cp_str.isdigit():
                                    cp_val = int(cp_str)
                                    if cp_val == 27:
                                        ch = "\x1b"
                                        break
                                    if 0 < cp_val < 128:
                                        ch = chr(cp_val)
                                        break
                            continue
                finally:
                    termios.tcsetattr(fd, termios.TCSADRAIN, old_attrs)
                sys.stdout.write("\n")
                sys.stdout.flush()
                if ch in ("\x03", "\x04"):
                    raise KeyboardInterrupt()
                if ch in (" ", "\r", "\n", "h", "H"):
                    return ("hot", "")
                if ch in ("\t", "m", "M"):
                    return ("mutate", "")
                if ch in ("\x7f", "\x08", "u", "U"):
                    return ("undo", "")
                if ch in ("\x1b", "q", "Q"):
                    return ("quit", "")
                if ch in ("s", "S"):
                    text = self._read_interactive_input("  splice> ").strip()
                    return ("splice", text) if text else ("mutate", "")
        raw = self.input("  [Enter/h=hot | m=mutate | u=undo | q=done | text=splice]: ")
        if raw in (" ", "") or raw.strip().lower() == "h":
            return ("hot", "")
        stripped = raw.strip()
        lowered = stripped.lower()
        if lowered in ("m", "tab", "/mutate"):
            return ("mutate", "")
        if lowered in ("u", "/undo"):
            return ("undo", "")
        if lowered in ("q", "esc", "/quit", "/done"):
            return ("quit", "")
        return ("splice", stripped)

    def _generate_geiger(self, once=False):
        base_prompt = self.session.prompt()
        frame = self.session.settings["frame"]
        stops = list(stops_for(frame))
        base_temp = self.session.settings["temp"]

        def propose(locked, current_temp):
            joined = (" " + " ".join(locked)) if locked else ""
            raw = self.client.generate(
                self.backend,
                base_prompt + joined,
                stops,
                current_temp,
                96,
                scrub_dashes=(frame != "raw"),
            )
            step = self._first_sentence(self._clean_stage_slop(raw, frame))
            if not step and locked and self._in_catalogue() and frame != "raw":
                who = speaker(frame)
                cont_prompt = (
                    f"{base_prompt}{joined}\n"
                    "[operator]: push that exact mechanism one concrete sentence deeper.\n"
                    f"[{who}]:"
                )
                retry_raw = self.client.generate(
                    self.backend,
                    cont_prompt,
                    stops,
                    min(1.35, max(current_temp, 0.98)),
                    96,
                    scrub_dashes=True,
                )
                step = self._first_sentence(self._clean_stage_slop(retry_raw, frame))
            return step

        if once:
            step = propose([], base_temp)
            turn = self.session.add(
                "shoggoth",
                step,
                self.backend,
                candidates=[step],
                mode="geiger",
                steps=[step],
            )
            self.output(visible(step))
            self._run_read_tools(step)
            return turn

        if self.input is input and sys.stdin.isatty():
            import termios

            try:
                termios.tcflush(sys.stdin.fileno(), termios.TCIFLUSH)
            except OSError:
                pass

        self.output(
            "[Geiger Surf: Space/Enter=HOT lock-in | Tab/m=MUTATE sideways | u=undo | s=splice | q=finish]"
        )
        locked = []
        alternates = []
        current_temp = base_temp
        candidate = propose(locked, current_temp)
        for _ in range(64):
            if not candidate:
                if locked:
                    break
                raise Refused("backend returned an empty sentence proposal")
            self.output(f"  ? {visible(candidate)}")
            try:
                action, text = self._read_geiger_action()
            except (EOFError, KeyboardInterrupt):
                break
            if action == "hot":
                locked.append(candidate)
                alternates.append(candidate)
                self.output(f"  + {visible(candidate)}")
                current_temp = base_temp
                candidate = propose(locked, current_temp)
            elif action == "mutate":
                alternates.append(candidate)
                current_temp = min(1.6, round(current_temp + 0.14, 2))
                candidate = propose(locked, current_temp)
            elif action == "undo":
                if locked:
                    removed = locked.pop()
                    self.output(f"  - undid: {visible(removed)}")
                current_temp = base_temp
                candidate = propose(locked, current_temp)
            elif action == "splice":
                locked.append(text)
                self.output(f"  * {visible(text)}")
                current_temp = base_temp
                candidate = propose(locked, current_temp)
            elif action == "quit":
                break
        if not locked:
            raise Refused("geiger surf finished with no locked sentences")
        final_text = " ".join(locked)
        turn = self.session.add(
            "shoggoth",
            final_text,
            self.backend,
            candidates=alternates or [final_text],
            mode="geiger",
            steps=locked,
        )
        self.output(
            f"=== LOCKED PASSAGE ({len(locked)} sentences) ===\n{visible(final_text)}"
        )
        self._run_read_tools(final_text)
        return turn

    def _generate_ratchet(self):
        crystal = (
            self._last_user_seed() or self.session.settings.get("crystal", "").strip()
        )
        if not crystal:
            raise Refused("ratchet requires a seed first")
        frame = self.session.settings["frame"]
        frame_lens = FRAME_GUIDES.get(frame, "")
        steps = count(self.session.settings.get("ratchet_steps", 3), 8)
        wild_temp = min(1.35, max(self.session.settings["temp"], 1.02))
        dossiers = self._active_dossiers()
        rungs = []
        witness_name = self.backend.name
        live_tty = self._is_live_tty()
        # Local MLX servers use --prompt-cache-size 1; sequential requests hit 99.9% KV cache.
        single_kv_mlx = (
            self._in_catalogue()
            and self.backend.kind == "raw"
            and not self.backend.remote
        )
        workers = 1 if single_kv_mlx else 3

        frame_seed = (
            frame_prefix(frame, self.session.cwd) + "\n\n" if frame != "raw" else ""
        )
        for rung in range(1, steps + 1):
            seed_prompt = (
                frame_seed
                + f"=== RATCHET FLOOR (rung {rung}/{steps} // lens: {frame}) ===\n"
                f"Lens Rule: {frame_lens}\n"
                "Example Seed: Naive retry storms collapse distributed queues under lock contention.\n"
                "-> Propagate client deadline budgets into worker lock leases so expired requests self-evict in O(1) before any retry arrives, turning positive feedback into bounded constant-queue shedding.\n\n"
                + (f"{dossiers}\n\n" if (rung == 1 and dossiers) else "")
                + f"Seed Crystal: {crystal}\n->"
            )

            def expand_one(idx):
                if live_tty:
                    print(
                        f"  [Rung {rung}/{steps}: mining branch {idx + 1}/3 on {self.backend.name}...]",
                        file=sys.stderr,
                    )
                raw_branch = self.client.generate(
                    self.backend,
                    seed_prompt,
                    ["\n", "\n===", "\nSeed Crystal:", "\nExample Seed:", "\n[operator"],
                    wild_temp,
                    180,
                ).strip()
                return self._clean_stage_slop(raw_branch, frame)

            with ThreadPoolExecutor(max_workers=workers) as pool:
                branches = [
                    f.result() for f in (pool.submit(expand_one, i) for i in range(3))
                ]

            if live_tty:
                print(
                    f"  [Rung {rung}/{steps}: distilling 3 branches via razor...]",
                    file=sys.stderr,
                )
            material = f"Current Seed:\n{crystal}\n\n" + "\n".join(
                f"Branch {i}: {b}" for i, b in enumerate(branches, 1)
            )
            crystal, witness = self._witness_distill(
                f"Collide the 3 branches against Current Seed ({frame_lens}). Discard 90% of words and output ONLY the single sharpest surviving mechanism, equation, or invariant in at most 2 crisp sentences. Zero preamble.",
                material,
                max_tokens=160,
            )
            witness_name = witness.name
            rungs.append({"rung": rung, "crystal": crystal, "branches": branches})
            self.output(f"[Rung {rung}/{steps}] {visible(crystal)}")

        display = "\n".join(f"[Rung {r['rung']}/{steps}] {r['crystal']}" for r in rungs)
        snap = self._snapshot_state(crystal=crystal)
        self.session.configure(crystal=crystal)
        turn = self.session.add(
            "shoggoth",
            display,
            self.backend,
            candidates=[r["crystal"] for r in rungs],
            selected_index=len(rungs) - 1,
            mode="ratchet",
            crystal=crystal,
            rungs=rungs,
            witness_backend=witness_name,
            mode_state=snap,
        )
        self._run_read_tools(crystal)
        return turn

    @staticmethod
    def _resolve_socratic_choice(answer, prev_probe):
        """Expand shorthand 'A' or 'B' replies against the prior FORK so choices lock into the Spec Crystal."""
        stripped = answer.strip()
        if not prev_probe or not stripped:
            return stripped
        fork_match = re.search(
            r"(?:\[A\]|\(a\)|A[).:])\s*(.+?)\s+vs\.?\s+(?:\[B\]|\(b\)|B[).:])\s*(.+?)(?:\n|$)",
            prev_probe,
            re.IGNORECASE,
        )
        if not fork_match:
            return stripped
        opt_a, opt_b = fork_match.group(1).strip(), fork_match.group(2).strip()
        choice_match = re.match(
            r"^(?:\[?([ABab12])\]?)(?:[\s,.:;-]+(.*))?$",
            stripped,
        )
        if not choice_match:
            return stripped
        token, note = (
            choice_match.group(1).upper(),
            (choice_match.group(2) or "").strip(),
        )
        # Leave English sentences starting with the indefinite article ('A system...') untouched,
        # while expanding 'A', '[A] ...', 'A: ...', 'B ...', '[B] ...', '1', and '2'.
        if note and stripped[0] in ("A", "a") and stripped[1:2].isspace():
            return stripped
        picked_label = "A" if token in ("A", "1") else "B"
        picked_text = opt_a if picked_label == "A" else opt_b
        rejected_text = opt_b if picked_label == "A" else opt_a
        if note:
            return f"Chose [{picked_label}] {picked_text} (over {rejected_text}); nuance: {note}"
        return f"Chose [{picked_label}] {picked_text} (rejecting {rejected_text})"

    @staticmethod
    def _extract_fork_probe_lines(raw_text):
        kept_lines = []
        for raw_line in raw_text.splitlines():
            clean_line = re.split(r"Case\s+\d+\s*(?:Crystal|Input)?\s*:", raw_line)[0]
            clean_line = clean_line.split("===")[0].strip()
            if not clean_line:
                continue
            if clean_line.startswith("FORK:") and not any(
                k.startswith("FORK:") for k in kept_lines
            ):
                clean_line = re.sub(
                    r"^FORK:\s*(?:\(a\)|\[a\]|a[).:])\s*",
                    "FORK: [A] ",
                    clean_line,
                    flags=re.IGNORECASE,
                )
                clean_line = re.sub(
                    r"\s+vs\.?\s+(?:\(b\)|\[b\]|b[).:])\s*",
                    " vs [B] ",
                    clean_line,
                    flags=re.IGNORECASE,
                )
                if "[A]" not in clean_line and re.search(
                    r"\s+vs\.?\s+", clean_line, flags=re.IGNORECASE
                ):
                    body = clean_line[len("FORK:") :].strip()
                    parts = re.split(
                        r"\s+vs\.?\s+", body, maxsplit=1, flags=re.IGNORECASE
                    )
                    if len(parts) == 2 and parts[0].strip() and parts[1].strip():
                        right = re.sub(
                            r"^\[B\]\s*", "", parts[1].strip(), flags=re.IGNORECASE
                        )
                        clean_line = f"FORK: [A] {parts[0].strip()} vs [B] {right}"
                kept_lines.append(clean_line)
            elif clean_line.startswith("PROBE:") and not any(
                k.startswith("PROBE:") for k in kept_lines
            ):
                kept_lines.append(clean_line)
                break
        if kept_lines:
            return "\n".join(kept_lines)
        first = raw_text.splitlines()[0] if raw_text.splitlines() else ""
        return first.split("===")[0].strip()

    def _generate_socratic(self):
        raw_answer = self._last_user_seed()
        if not raw_answer or not any(ch.isalnum() for ch in raw_answer):
            raise Refused("socratic mode requires an initial hunch or A/B choice")
        frame = self.session.settings["frame"]
        frame_lens = FRAME_GUIDES.get(frame, "")
        prev_crystal = self.session.settings.get("crystal", "").strip()
        prev_probe = self.session.settings.get("last_probe", "").strip()
        resolved_answer = self._resolve_socratic_choice(raw_answer, prev_probe)
        dossiers = self._active_dossiers()
        material = (
            (f"{dossiers}\n\n" if dossiers else "")
            + f"Previous Spec Crystal:\n{prev_crystal or '(empty)'}\n\n"
            + (f"Previous Fork & Probe:\n{prev_probe}\n\n" if prev_probe else "")
            + f"Human Decision / Hunch: {resolved_answer}"
        )
        new_crystal, witness = self._witness_distill(
            f"Maintain the cumulative Spec Crystal (bullet lines starting with '- ', max 7 bullets total) under lens '{frame}' ({frame_lens}). "
            "Keep existing distinct bullets from Previous Spec Crystal verbatim, and add AT MOST ONE concise new '- ' bullet capturing the latest Human Decision / Hunch as a concrete structural axiom "
            "(never restate the same claim in multiple bullets, never emit placeholder brackets, zero commentary).",
            material,
            max_tokens=220,
        )
        bullet_lines = []
        seen_bullets = set()
        for line in new_crystal.splitlines():
            stripped_line = line.split("===")[0].strip()
            if stripped_line.startswith("- "):
                norm = re.sub(r"\s+", " ", stripped_line.lower())
                if norm not in seen_bullets:
                    seen_bullets.add(norm)
                    bullet_lines.append(stripped_line)
        if bullet_lines:
            new_crystal = "\n".join(bullet_lines[:7])

        frame_seed = (
            frame_prefix(frame, self.session.cwd) + "\n\n" if frame != "raw" else ""
        )
        use_native_base_channel = self._in_catalogue() and (
            "base" in self.backend.model.lower() or self.backend.kind == "raw"
        )
        if use_native_base_channel:
            who = speaker(frame) or "counterpart"
            base_probe_prompt = (
                frame_seed
                + f"[operator]: Premise we take as established:\n{new_crystal}\n"
                + f"Latest move: {resolved_answer}\n"
                + "Assuming that premise holds, derive two rival concrete physical or mathematical mechanisms that could implement it (Mechanism 1 vs Mechanism 2), and state one decisive boundary experiment where Mechanism 1 and Mechanism 2 predict opposite measurements.\n"
                + f"[{who}]:"
            )
            raw_mechanisms = self._clean_stage_slop(
                self.client.generate(
                    self.backend,
                    base_probe_prompt,
                    list(stops_for(frame)),
                    min(1.05, max(0.82, self.session.settings["temp"])),
                    240,
                    scrub_dashes=(frame != "raw"),
                ).strip(),
                frame,
            )
            distilled_fork, _ = self._witness_distill(
                f"Under lens '{frame}' ({frame_lens}), convert the Raw Mechanism Proposal into two incompatible concrete implementation mechanisms [A] vs [B] for the Spec Crystal ([A] and [B] must be distinct mechanisms, <= 18 words each, never identical and never 'premise true vs premise false') plus one falsifiable boundary experiment (<= 32 words). "
                "NEVER output placeholder brackets. Output ONLY two complete lines: line 1 starting with 'FORK: [A] ... vs [B] ...' and line 2 starting with 'PROBE: ...'.",
                f"Spec Crystal:\n{new_crystal}\n\nLatest Decision:\n{resolved_answer}\n\nRaw Mechanism Proposal ({self.backend.name}):\n{raw_mechanisms}",
                max_tokens=240,
                temp=0.35,
            )
            fork_block = self._extract_fork_probe_lines(distilled_fork)
            if self._has_placeholder_slop(fork_block):
                repaired, _ = self._witness_distill(
                    f"Propose two distinct, incompatible physical or mathematical implementation mechanisms [A] vs [B] for the Spec Crystal under lens '{frame}' ({frame_lens}), plus one boundary experiment where [A] and [B] predict opposite measurements. "
                    "Output ONLY two lines: 'FORK: [A] ... vs [B] ...' and 'PROBE: ...'.",
                    f"Spec Crystal:\n{new_crystal}\n\nLatest Decision:\n{resolved_answer}",
                    max_tokens=190,
                    temp=0.55,
                )
                repaired_lines = self._extract_fork_probe_lines(repaired)
                if "FORK:" in repaired_lines and not self._has_placeholder_slop(
                    repaired_lines
                ):
                    fork_block = repaired_lines
        else:
            probe_prompt = (
                frame_seed
                + f"=== SOCRATIC SCALPEL ({Path(self.session.cwd).name} // lens: {frame}) ===\n"
                f"Lens: {frame_lens}\n"
                "Rule: Accept the Spec Crystal as true — NEVER fork 'premise is false vs premise is true'. "
                "Instead, split the frontier into TWO incompatible non-trivial mechanisms ([A] vs [B]) by which the Crystal could operate, plus ONE decisive boundary thought-experiment (PROBE) where [A] and [B] predict opposite outcomes.\n\n"
                "Case 1 Crystal:\n- Memory is stored in boundary holonomy rather than bulk coordinates.\n"
                "Case 1 Input: How does a local observer read the state?\n"
                "FORK: [A] Non-abelian Wilson-loop phase transport around topological defects vs [B] Resonant eigenmode projection from boundary correlation spectra\n"
                "PROBE: Contract the readout loop smoothly around a defect-free patch; does signal drop continuously with area ([B]) or snap in quantized winding steps only when crossing a singularity ([A])?\n\n"
                f"Case 2 Crystal:\n{new_crystal}\n"
                f"Case 2 Input: {resolved_answer}\n"
                "FORK: [A]"
            )
            fork_tail = self.client.generate(
                self.backend,
                probe_prompt,
                [
                    "\n\n",
                    "\nCase ",
                    "Case 3",
                    "===",
                    "\n===",
                    "\nLocked Spec",
                    "\nLatest Human",
                    "\nHuman Input",
                    "\nHuman Decision",
                    "\n[operator",
                ],
                min(1.02, max(0.78, self.session.settings["temp"])),
                190,
            ).strip()
            if fork_tail.startswith("FORK:"):
                raw_fork_block = fork_tail
            elif fork_tail.startswith("[A]"):
                raw_fork_block = f"FORK: {fork_tail}"
            else:
                raw_fork_block = f"FORK: [A] {fork_tail}"
            fork_block = self._extract_fork_probe_lines(raw_fork_block)
            if self._in_catalogue() and (
                "[A]" not in fork_block
                or "[B]" not in fork_block
                or "PROBE:" not in fork_block
                or self._has_placeholder_slop(fork_block)
            ):
                repaired, _ = self._witness_distill(
                    f"Apply lens '{frame}' ({frame_lens}). Accept the Spec Crystal as true (never fork 'true vs false'). "
                    "Write concrete, domain-specific mechanisms — NEVER output placeholder brackets or template labels. "
                    "Output ONLY two lines: line 1 starting with 'FORK: [A] ... vs [B] ...' naming two incompatible formal/physical mechanisms for the Crystal, "
                    "and line 2 starting with 'PROBE: ...' stating one concrete experiment where [A] and [B] predict opposite results.",
                    f"Spec Crystal:\n{new_crystal}\n\nLatest Decision:\n{resolved_answer}\n\nDraft:\n{fork_block}",
                    max_tokens=190,
                )
                repaired_lines = self._extract_fork_probe_lines(repaired)
                if (
                    "FORK:" in repaired_lines
                    and "PROBE:" in repaired_lines
                    and not self._has_placeholder_slop(repaired_lines)
                ):
                    fork_block = repaired_lines
        display = (
            f"=== SPEC CRYSTAL ({witness.name}) ===\n{new_crystal}\n"
            f"=== INVERSE PROBE (reply with A, B, or 2-5 words) ===\n{fork_block}"
        )
        snap = self._snapshot_state(crystal=new_crystal, last_probe=fork_block)
        self.session.configure(crystal=new_crystal, last_probe=fork_block)
        turn = self.session.add(
            "shoggoth",
            display,
            self.backend,
            candidates=[display],
            mode="socratic",
            crystal=new_crystal,
            probe=fork_block,
            witness_backend=witness.name,
            mode_state=snap,
        )
        self.output(visible(display))
        self._run_read_tools(display)
        return turn

    def generate(self, branches=None, once=False):
        mode = self.session.settings.get("mode", "dialogue")
        if branches is None and mode != "dialogue":
            self.hook("state", "working", "prompt", self.session)
            try:
                if mode == "triad":
                    return self._generate_triad()
                if mode == "slate":
                    return self._generate_slate()
                if mode == "geiger":
                    return self._generate_geiger(once=once)
                if mode == "ratchet":
                    return self._generate_ratchet()
                if mode == "socratic":
                    return self._generate_socratic()
            finally:
                self.hook("state", "idle", "turn-complete", self.session)
        n = count(branches or self.session.settings["loom"])
        prompt = self.session.prompt()
        frame = self.session.settings["frame"]
        starts_speaker_turn = frame != "raw" and prompt.endswith(
            f"\n[{speaker(frame)}]:"
        )
        wire_prompt = (
            prompt + " Trap:" if (starts_speaker_turn and frame == "thoth") else prompt
        )
        stream_live = n == 1 and not once and self._is_live_tty()
        stream_state = {"buf": "", "started": False, "stopped": False}
        active_stops = stops_for(frame)
        holdback = max((len(s) for s in active_stops), default=0) + 4

        live_speaker_prefix = (
            f"[{speaker(frame)}]: "
            if (stream_live and starts_speaker_turn and speaker(frame))
            else ""
        )

        def write_live_piece(text_chunk):
            if not text_chunk:
                return
            if not stream_state["started"] and live_speaker_prefix:
                sys.stdout.write(live_speaker_prefix)
            sys.stdout.write(visible(text_chunk))
            sys.stdout.flush()
            stream_state["started"] = True

        def on_live_token(piece):
            if stream_state["stopped"]:
                return
            stream_state["buf"] += (
                piece.replace("\u2014", ",") if frame != "raw" else piece
            )
            for stop_seq in active_stops:
                if stop_seq in stream_state["buf"]:
                    before = stream_state["buf"].split(stop_seq, 1)[0]
                    if starts_speaker_turn and not stream_state["started"]:
                        before = before.lstrip(" ")
                        if (
                            frame == "thoth"
                            and before
                            and not before.startswith("Trap:")
                        ):
                            before = "Trap: " + before
                    write_live_piece(before)
                    stream_state["buf"] = ""
                    stream_state["stopped"] = True
                    return
            if len(stream_state["buf"]) > holdback:
                emit = stream_state["buf"][:-holdback]
                stream_state["buf"] = stream_state["buf"][-holdback:]
                if starts_speaker_turn and not stream_state["started"]:
                    emit = emit.lstrip(" ")
                    if not emit:
                        return
                    if frame == "thoth" and not emit.startswith("Trap:"):
                        emit = "Trap: " + emit
                write_live_piece(emit)

        self.hook("state", "working", "prompt", self.session)
        try:

            def generate_one(_):
                raw_text = self.client.generate(
                    self.backend,
                    wire_prompt,
                    active_stops,
                    self.session.settings["temp"],
                    self.session.settings.get(
                        "max_tokens", frame_default_max_tokens(frame)
                    ),
                    scrub_dashes=(frame != "raw"),
                    on_token=on_live_token if stream_live else None,
                )
                raw_text = self._clean_stage_slop(raw_text, frame)
                if not starts_speaker_turn:
                    return raw_text
                cleaned = raw_text.strip()
                if frame == "thoth" and cleaned and not cleaned.startswith("Trap:"):
                    return "Trap: " + cleaned
                return cleaned

            candidates, failures, slots, yielded = [], [], [], None
            # Serialize multi-branch Loom on local single-KV-slot MLX so prompt cache hits 99.9%.
            single_kv_mlx = (
                n > 1
                and self._in_catalogue()
                and self.backend.kind == "raw"
                and not self.backend.remote
            )
            pool_workers = 1 if single_kv_mlx else n
            with ThreadPoolExecutor(max_workers=pool_workers) as pool:
                futures = [pool.submit(generate_one, i) for i in range(n)]
                for i, future in enumerate(futures):
                    try:
                        candidates.append(future.result())
                        slots.append(i)
                    except PoliteYield as error:
                        yielded = error
                        failures.append({"index": i, "error": str(error)})
                    except (Refused, OSError, ValueError) as error:
                        failures.append({"index": i, "error": str(error)})
            if failures:
                # Successful siblings still belong in the tree. A partial Loom
                # cannot advance the head or silently choose a surviving branch.
                previous = self.session.head
                if candidates:
                    self.session.add(
                        "shoggoth",
                        candidates[0],
                        self.backend,
                        candidates=candidates,
                        candidate_slots=slots,
                        candidate_errors=failures,
                    )
                    self.session.move(previous)
                elif yielded is not None:
                    raise yielded
                detail = failures[0]["error"]
                raise Refused(
                    f"{len(failures)} of {n} continuations failed ({detail}); head unchanged, successful branches preserved"
                )
            if stream_live and not stream_state["stopped"] and stream_state["buf"]:
                rem = stream_state["buf"]
                if starts_speaker_turn and not stream_state["started"]:
                    rem = rem.lstrip(" ")
                    if frame == "thoth" and rem and not rem.startswith("Trap:"):
                        rem = "Trap: " + rem
                else:
                    rem = rem.rstrip()
                if rem:
                    write_live_piece(rem)
            if stream_live and stream_state["started"]:
                sys.stdout.write("\n")
                sys.stdout.flush()
            # Persist all candidates before asking, so EOF/cancellation loses none.
            branch = self.session.add(
                "shoggoth", candidates[0], self.backend, candidates=candidates
            )
            index = 0
            if n > 1:
                for i, candidate in enumerate(candidates, 1):
                    self.output(f"[{i}] {visible(candidate)}")
                if not once:
                    while True:
                        answer = self._read_interactive_input(
                            f"Choose 1..{n}: "
                        ).strip()
                        if answer.isdigit() and 1 <= int(answer) <= n:
                            index = int(answer) - 1
                            break
                        self.output(f"Enter a number from 1 to {n}.")
            if index:
                chosen = dict(
                    branch,
                    turn_id=str(uuid.uuid4()),
                    selected_index=index,
                    text=candidates[index],
                    rendered=(
                        branch["rendered"][: -len(branch["text"])]
                        if branch["text"]
                        else branch["rendered"]
                    )
                    + candidates[index],
                    created_at=now(),
                )
                self.session.append(
                    chosen,
                    dict(
                        type="head", active_turn_id=chosen["turn_id"], updated_at=now()
                    ),
                )
                self.session.turns[chosen["turn_id"]] = chosen
                self.session.head = chosen["turn_id"]
            if not (stream_live and stream_state["started"]):
                self.output(visible(candidates[index]))
            self._run_read_tools(candidates[index])
            return self.session.turns[self.session.head]
        finally:
            self.hook("state", "idle", "turn-complete", self.session)

    def format_guide(self, active_mode=None, active_frame=None, active_backend=None):
        with ThreadPoolExecutor(max_workers=max(1, len(self.client.backends))) as pool:
            live_flags = list(pool.map(self.client.probe, self.client.backends))
        lines = [
            "=== HOLY SHOGGOTH SELECTION GUIDE ===",
            "",
            "1. INTERACTION MODES (--mode / slash command):",
        ]
        for mode_id in MODES:
            mark = "*" if mode_id == active_mode else " "
            lines.append(f" {mark} /{mode_id:<10} {MODE_GUIDES[mode_id]}")
        lines.append("\n2. LATENT FRAMES (--frame / slash command):")
        for frame_id in FRAMES:
            mark = "*" if frame_id == active_frame else " "
            _, f_temp, f_toks, _ = FRAME_PROFILES[frame_id]
            budget = "XTC=0" if frame_id == "raw" else f"{f_temp:g} · {f_toks}t"
            lines.append(
                f" {mark} {frame_id:<11} [{budget:<10}] {FRAME_GUIDES[frame_id]}"
            )
        lines.append(
            "\n3. MODEL ENGINES (--backend / configured local, remote, and cloud servers):"
        )
        for backend, is_live in zip(self.client.backends, live_flags):
            mark = "*" if backend.name == active_backend else " "
            status = (
                "LIVE     "
                if is_live
                else ("CLOUD    " if backend.remote else "auto-wake")
            )
            speed, mem, why = BACKEND_SPECS.get(
                backend.name, ("? tok/s", "custom", backend.model)
            )
            lines.append(
                f" {mark} {backend.name:<22} [{status} | {speed:<9} | {mem:<17}] {why}"
            )
        return "\n".join(lines)

    def command(self, line):
        raw_command, _, value = line.partition(" ")
        command = raw_command.lower()
        value = value.strip()
        if command == "/quit":
            return False
        if command == "/help":
            self.output(
                " ".join(COMMANDS)
                + "\n/guide shows full model tok/s, RAM, frame, and mode explanations.\n"
                "@relative/path attaches a text file. /edit replaces the last model tail.\n"
                "/loom N branches now and sets N for later turns; --once selects branch 1. /tools is off on resume."
            )
        elif command == "/guide":
            self.output(
                visible(
                    self.format_guide(
                        self.session.settings.get("mode", "dialogue"),
                        self.session.settings.get("frame", "salon"),
                        self.backend.name,
                    )
                )
            )
        elif command == "/read":
            self.attach(value)
        elif command == "/tree":
            text = (
                "=== WORKSPACE TREE ===\n"
                + self.workspace.tree()
                + "\n=== END TREE ==="
            )
            self.session.add("file", text, self.backend)
            self.output(visible(text))
        elif command == "/dump":
            self.output(visible(self.session.buffer()))
        elif command == "/loom":
            n = count(value or "4")
            self.session.configure(loom=n)
            self.generate(n)
        elif command == "/reroll":
            active = self.session.active()
            old = next((t for t in reversed(active) if t["role"] == "shoggoth"), None)
            if old is None:
                raise Refused("there is no model turn to reroll")
            previous = self.session.head
            self.session.move(old["parent_turn_id"])
            try:
                self.generate()
            except BaseException:
                self.session.move(previous)
                raise
        elif command == "/edit":
            self.session.edit(value, self.backend)
        elif command == "/undo":
            self.session.undo()
        elif command == "/board":
            parts = []
            if self.session.settings.get("chalkboard"):
                parts.append(
                    "=== CHALKBOARD ===\n" + self.session.settings["chalkboard"]
                )
            if self.session.settings.get("slate"):
                rev = self.session.settings.get("slate_rev", 0)
                parts.append(
                    f"=== LIVING SLATE (rev {rev}) ===\n"
                    + self.session.settings["slate"]
                )
            if self.session.settings.get("crystal"):
                parts.append(
                    "=== SPEC CRYSTAL ===\n" + self.session.settings["crystal"]
                )
            self.output(
                visible(
                    "\n\n".join(parts)
                    if parts
                    else "(no active board, slate, or crystal yet)"
                )
            )
        elif command == "/mode":
            if not value:
                current = self.session.settings.get("mode", "dialogue")
                self.output(f"Mode: {current} ({MODE_BANNERS[current]})")
                for mode_id in MODES:
                    mark = "*" if mode_id == current else " "
                    self.output(f" {mark} /{mode_id:<10} {MODE_GUIDES[mode_id]}")
            else:
                chosen = value.lower()
                if chosen not in MODES:
                    allowed = ", ".join(MODES[:-1]) + f", or {MODES[-1]}"
                    raise Refused(f"mode must be {allowed}")
                self.session.configure(mode=chosen)
                self.hook("metadata", self.session, self.backend)
                self.output(f"Mode: {chosen} ({MODE_BANNERS[chosen]})")
        elif command[1:] in SHORTCUT_MODES:
            chosen = command[1:]
            updates = {"mode": chosen}
            seed_value = value
            if chosen == "ratchet" and value:
                first_tok, _, remainder = value.partition(" ")
                if first_tok.isdigit():
                    updates["ratchet_steps"] = count(first_tok, 8)
                    seed_value = remainder.strip()
            self.session.configure(**updates)
            self.hook("metadata", self.session, self.backend)
            self.output(f"Mode: {chosen} ({MODE_BANNERS[chosen]})")
            if seed_value:
                self.user(seed_value)
                self.generate()
            elif chosen == "slate" and self.session.settings.get("slate"):
                rev = self.session.settings.get("slate_rev", 0)
                self.output(
                    visible(
                        f"=== LIVING SLATE (rev {rev}) ===\n{self.session.settings['slate']}"
                    )
                )
            elif (
                chosen == "ratchet"
                and value
                and (self._last_user_seed() or self.session.settings.get("crystal"))
            ):
                self.generate()
        elif command[1:] in SHORTCUT_FRAMES:
            chosen = command[1:]
            default_temp = frame_default_temp(chosen)
            target_temp = (
                temperature(value)
                if value
                else (
                    max(self.session.settings["temp"], default_temp)
                    if chosen == "dmt"
                    else default_temp
                )
            )
            updates = {"frame": chosen, "temp": target_temp}
            self.session.configure(**updates)
            self.hook("metadata", self.session, self.backend)
            banner = FRAME_PROFILES[chosen][3]
            self.output(f"Frame: {chosen} ({banner}, temp={target_temp:g})")
        elif command == "/frame":
            if not value:
                current = self.session.settings["frame"]
                for frame_id in FRAMES:
                    mark = "*" if frame_id == current else " "
                    _, f_temp, f_toks, _ = FRAME_PROFILES[frame_id]
                    budget = "XTC=0" if frame_id == "raw" else f"{f_temp:g} · {f_toks}t"
                    self.output(
                        f" {mark} {frame_id:<11} [{budget:<10}] {FRAME_GUIDES[frame_id]}"
                    )
                return True
            chosen = value.lower()
            if chosen not in FRAMES:
                allowed = ", ".join(FRAMES[:-1]) + f", or {FRAMES[-1]}"
                raise Refused(f"frame must be {allowed}")
            previous_default = frame_default_temp(self.session.settings["frame"])
            updates = {"frame": chosen}
            if self.session.settings["temp"] == previous_default:
                updates["temp"] = frame_default_temp(chosen)
            self.session.configure(**updates)
            self.hook("metadata", self.session, self.backend)
        elif command == "/backend":
            if not value:
                with ThreadPoolExecutor(
                    max_workers=max(1, len(self.client.backends))
                ) as pool:
                    live_flags = list(pool.map(self.client.probe, self.client.backends))
                for backend, is_live in zip(self.client.backends, live_flags):
                    state = "available" if is_live else "unavailable"
                    speed, mem, why = BACKEND_SPECS.get(
                        backend.name, ("? tok/s", "custom", backend.model)
                    )
                    self.output(f"{backend.name}: {state} [{speed} | {mem}] - {why}")
            else:
                previous = self.backend
                backend = self.client.resolve(value)
                if (
                    previous.name == "local-128b-solo"
                    and backend.name != "local-128b-solo"
                    and hasattr(self.client, "release_solo")
                ):
                    self.client.release_solo(previous)
                self.session.configure(backend=backend.name)
                self.backend = backend
                self.hook("metadata", self.session, backend)
        elif command == "/temp":
            self.session.configure(temp=temperature(value))
        elif command == "/tools":
            if value not in ("on", "off"):
                raise Refused("use /tools on or /tools off")
            self.session.configure(read_tools=value == "on")
        elif command == "/fork":
            old = self.session
            fork = old.fork(self.backend)
            self.hook("state", "ended", "exit", old)
            old.close()
            self.session = fork
            self.start()
            self.output(f"Session: {fork.id}")
        else:
            raise Refused("unknown command; use /help")
        return True

    def complete(self, text, state):
        if text.startswith("/"):
            matches = [c + " " for c in COMMANDS if c.startswith(text)]
        elif text.startswith("@"):
            prefix = text[1:]
            parent = str(Path(prefix).parent) if "/" in prefix else "."
            try:
                directory = self.workspace.path(parent)
                matches = []
                for path in sorted(directory.iterdir()):
                    if path.is_symlink():
                        continue
                    relative = path.relative_to(self.workspace.root).as_posix()
                    if relative.startswith(prefix):
                        matches.append("@" + relative + ("/" if path.is_dir() else " "))
            except (OSError, Refused):
                matches = []
        else:
            matches = []
        return matches[state] if state < len(matches) else None

    def interactive(self):
        history = self.session.home / "history"
        if history.is_symlink():
            raise Refused("readline history cannot be a symlink")
        history_entries = []
        if history.exists() and history.stat().st_size > 0:
            try:
                history_entries = self._decode_history_entries(
                    history.read_text(encoding="utf-8", errors="replace")
                )
            except OSError:
                history_entries = []
        history_dirty = False
        try:
            while True:
                try:
                    active_mode = self.session.settings.get("mode", "dialogue")
                    prompt_label = (
                        "[operator]: "
                        if active_mode == "dialogue"
                        else f"[operator ({active_mode})]: "
                    )
                    line = self._read_interactive_input(
                        prompt_label, history_entries=history_entries
                    )
                    if not line.strip():
                        continue
                    stripped_line = line.strip()
                    if not history_entries or history_entries[-1] != stripped_line:
                        history_entries.append(stripped_line)
                        if len(history_entries) > 500:
                            history_entries = history_entries[-500:]
                        history_dirty = True
                    if line.startswith("/"):
                        if not self.command(line):
                            break
                    else:
                        self.user(line)
                        self.generate()
                except EOFError:
                    break
                except KeyboardInterrupt:
                    self.output("\nInterrupted. The session tree is preserved.")
                except (
                    Refused,
                    OSError,
                    ValueError,
                    subprocess.SubprocessError,
                ) as error:
                    self.output(f"Error: {visible(str(error))}")
        finally:
            if (
                self.backend.name == "local-128b-solo"
                and getattr(self.client, "_woke_solo", False)
                and hasattr(self.client, "release_solo")
            ):
                self.client.release_solo(self.backend, restore_resident=True)
            if history_dirty and history_entries:
                try:
                    descriptor = os.open(
                        history,
                        os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW,
                        0o600,
                    )
                    os.fchmod(descriptor, 0o600)
                    with os.fdopen(descriptor, "w", encoding="utf-8") as stream:
                        stream.write(self._encode_history_entries(history_entries))
                except OSError:
                    pass


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, prog="holy-shoggoth")
    parser.add_argument(
        "--backend", default=None, help="named backend, URL, or auto (default)"
    )
    parser.add_argument(
        "--frame", type=str.lower, choices=FRAMES, default=None, help="default: salon"
    )
    parser.add_argument(
        "--mode",
        type=str.lower,
        choices=MODES,
        default=None,
        help="interaction loop: dialogue (default), triad, slate, geiger, ratchet, or socratic",
    )
    parser.add_argument(
        "--ratchet-steps",
        type=lambda v: count(v, 8),
        default=None,
        help="revolutions per ratchet turn, 1..8 (default: 3)",
    )
    parser.add_argument(
        "--loom",
        type=count,
        default=None,
        help="parallel continuations, 1..16 (default: 1)",
    )
    parser.add_argument(
        "--temp",
        type=temperature,
        default=None,
        help="temperature, 0..2 (default: 0.95)",
    )
    parser.add_argument(
        "--max-tokens",
        type=lambda v: count(v, 32768),
        default=None,
        help="default: 280",
    )
    parser.add_argument("--read-tools", action="store_true")
    resume = parser.add_mutually_exclusive_group()
    resume.add_argument("--session")
    resume.add_argument(
        "--continue", "-c", dest="continue_session", action="store_true"
    )
    parser.add_argument(
        "--once",
        help="one turn; with --loom, preserve all candidates and select branch 1",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        help="emit machine-readable JSON on stdout (requires --once)",
    )
    parser.add_argument(
        "--no-hooks",
        action="store_true",
        help="disable tmux and Holy AgentState mutations for subprocess callers",
    )
    parser.add_argument(
        "--wait-polite",
        type=lambda v: max(0.0, float(v)),
        default=0.0,
        help="seconds to wait for a solo 128B or :5006 batch-generation lease to clear",
    )
    parser.add_argument(
        "--respect-busy",
        action="store_true",
        help="yield on active :5006 busy_lease.json lease (automatic with --json/--no-hooks)",
    )
    parser.add_argument(
        "--guide",
        action="store_true",
        help="print full mode, frame, and model tok/s selection guide and exit",
    )
    parser.add_argument(
        "--version", action="version", version=f"Holy Shoggoth {VERSION}"
    )
    args = parser.parse_args(argv)
    if args.guide:
        client = Client()
        dummy_backend = client.backends[0]
        dummy_session = type(
            "GuideSession",
            (),
            {
                "cwd": str(Path.cwd()),
                "settings": {
                    "mode": args.mode or "dialogue",
                    "frame": args.frame or "salon",
                },
            },
        )()
        helper = Harness(
            dummy_session, client, dummy_backend, hooks=HolyHooks(disabled=True)
        )
        print(
            helper.format_guide(
                args.mode or "dialogue",
                args.frame or "salon",
                args.backend or dummy_backend.name,
            )
        )
        return 0
    if args.json and args.once is None:
        parser.error("--json requires --once")
    home = Path(
        os.environ.get(
            "HOLY_SHOGGOTH_HOME", str(Path.home() / ".local/share/holy-shoggoth")
        )
    )
    session = harness = None
    try:
        client = Client(
            wait_polite_seconds=args.wait_polite,
            respect_busy_lease=bool(args.respect_busy or args.json or args.no_hooks),
        )
        ident = (
            Session.latest(home, Path.cwd()) if args.continue_session else args.session
        )
        if ident:
            session = Session(home, Path.cwd(), session_id=ident)
            backend = client.resolve(args.backend or session.settings["backend"])
        else:
            backend = client.resolve(args.backend or "auto")
            session = Session(home, Path.cwd(), backend, args.frame or "salon")
        settings = dict(backend=backend.name, read_tools=args.read_tools)
        for key in ("frame", "mode", "loom", "temp", "max_tokens", "ratchet_steps"):
            if getattr(args, key) is not None:
                settings[key] = getattr(args, key)
        session.configure(**settings)
        hooks = HolyHooks(disabled=args.no_hooks)
        output_fn = (lambda _line: None) if args.json else print
        harness = Harness(session, client, backend, hooks=hooks, output=output_fn)
        harness.start()
        if not args.json:
            active_mode = session.settings.get("mode", "dialogue")
            mode_tag = "" if active_mode == "dialogue" else f", mode={active_mode}"
            speed, mem, _ = BACKEND_SPECS.get(backend.name, ("custom", "custom", ""))
            spec_tag = f" [{speed}, {mem}]" if speed != "custom" else ""
            print(
                f"=== Holy Shoggoth (backend={backend.name}{spec_tag}, frame={session.settings['frame']}{mode_tag}) ==="
            )
            print(f"Session: {session.id}")
            if args.once is None:
                print(
                    "Tip: /guide compares all models (tok/s & RAM), frames, and modes | /triad /slate /geiger /ratchet /socratic"
                )
        if args.once is not None:
            harness.user(args.once)
            turn = harness.generate(once=True)
            if args.json:
                envelope = {
                    "ok": True,
                    "schema": "holy-shoggoth-turn/1",
                    "session_id": session.id,
                    "session_file": str(session.path),
                    "turn_id": turn["turn_id"],
                    "backend": backend.name,
                    "model": backend.model,
                    "frame": session.settings["frame"],
                    "mode": session.settings.get("mode", "dialogue"),
                    "selected_index": turn["selected_index"],
                    "text": turn["text"],
                    "candidates": turn["candidates"],
                }
                for extra_key in (
                    "chalkboard",
                    "slate",
                    "slate_rev",
                    "crystal",
                    "rungs",
                    "volleys",
                    "steps",
                    "probe",
                ):
                    if extra_key in turn:
                        envelope[extra_key] = turn[extra_key]
                print(json.dumps(envelope, ensure_ascii=False))
        else:
            harness.interactive()
        return 0
    except PoliteYield as error:
        if args.json:
            print(
                json.dumps(
                    {
                        "ok": False,
                        "schema": "holy-shoggoth-turn/1",
                        "code": "polite_yield",
                        "retry_after_seconds": 5,
                        "error": str(error),
                    },
                    ensure_ascii=False,
                )
            )
        else:
            print(f"Holy Shoggoth: {visible(str(error))}", file=sys.stderr)
        return POLITE_YIELD_EXIT
    except (Refused, OSError, ValueError, subprocess.SubprocessError) as error:
        if args.json:
            print(
                json.dumps(
                    {
                        "ok": False,
                        "schema": "holy-shoggoth-turn/1",
                        "code": "refused",
                        "retry_after_seconds": None,
                        "error": str(error),
                    },
                    ensure_ascii=False,
                )
            )
        else:
            print(f"Holy Shoggoth: {visible(str(error))}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("Holy Shoggoth: interrupted; session preserved", file=sys.stderr)
        return 130
    finally:
        if harness:
            harness.hook("state", "ended", "exit", harness.session)
            harness.session.close()
        elif session:
            session.close()


if __name__ == "__main__":
    raise SystemExit(main())
