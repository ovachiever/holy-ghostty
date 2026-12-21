import Foundation

enum HolyClaudeUsageBridgeInstallOutcome: Equatable {
    case installed
    case alreadyInstalled
}

enum HolyClaudeUsageBridgeInstallationState: Equatable {
    case notInstalled
    case installed
    case needsRepair(String)
}

enum HolyClaudeUsageBridgeRemovalOutcome: Equatable {
    case removed
    case notInstalled
}

struct HolyClaudeUsageBridgePaths: Equatable, Sendable {
    let settingsURL: URL
    let probeURL: URL
    let guardURL: URL
    let usageDirectoryURL: URL
    var antigravitySettingsURL: URL?

    var policyURL: URL { usageDirectoryURL.appendingPathComponent("policy.json", isDirectory: false) }
    var latestURL: URL { usageDirectoryURL.appendingPathComponent("latest.json", isDirectory: false) }
    var sessionsDirectoryURL: URL { usageDirectoryURL.appendingPathComponent("sessions", isDirectory: true) }
    var accountsDirectoryURL: URL { usageDirectoryURL.appendingPathComponent("accounts", isDirectory: true) }
    var wrapUpRequestURL: URL { usageDirectoryURL.appendingPathComponent("wrap-up-requested.json", isDirectory: false) }

    static func currentUser(fileManager: FileManager = .default) -> HolyClaudeUsageBridgePaths {
        let homeDirectory = fileManager.homeDirectoryForCurrentUser
        let settingsURL = homeDirectory
            .appendingPathComponent(".claude", isDirectory: true)
            .appendingPathComponent("settings.json", isDirectory: false)
        let supportRoot = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
        let holyRoot = supportRoot.appendingPathComponent("Holy Ghostty", isDirectory: true)
        return HolyClaudeUsageBridgePaths(
            settingsURL: settingsURL,
            probeURL: holyRoot.appendingPathComponent("claude-usage-probe.py", isDirectory: false),
            guardURL: holyRoot.appendingPathComponent("claude-usage-guard.py", isDirectory: false),
            usageDirectoryURL: holyRoot.appendingPathComponent("usage", isDirectory: true),
            antigravitySettingsURL: homeDirectory.appendingPathComponent(".gemini/antigravity-cli/settings.json")
        )
    }
}

/// Installs the usage guard: a probe that reads the signed-in account's live
/// rate-limit windows, and a hook that tells every running Claude session to
/// wrap up before a window caps. Both are generated files owned by Holy;
/// installation touches only Holy-owned entries in `~/.claude/settings.json`.
enum HolyClaudeUsageBridge {
    static let ownerMarker = "com.holyghostty.claude-usage.v1"
    static let hookEvents = ["PreToolUse", "UserPromptSubmit"]

    static func currentUserInstallationState() -> HolyClaudeUsageBridgeInstallationState {
        let paths = HolyClaudeUsageBridgePaths.currentUser()
        do {
            return try installationState(paths: paths)
        } catch {
            AppDelegate.logger.error(
                "Reading Holy Claude usage guard state failed: \(error.localizedDescription, privacy: .public)"
            )
            return .notInstalled
        }
    }

    @discardableResult
    static func installForCurrentUser(policy: HolyClaudeUsagePolicy) -> HolyClaudeUsageBridgeInstallOutcome? {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return nil
        }
        let paths = HolyClaudeUsageBridgePaths.currentUser()
        do {
            let outcome = try install(paths: paths, policy: policy)
            if outcome == .installed {
                AppDelegate.logger.notice("Installed Holy Claude usage guard")
            }
            NotificationCenter.default.post(name: .holyClaudeUsageBridgeDidChange, object: nil)
            return outcome
        } catch {
            AppDelegate.logger.error(
                "Holy Claude usage guard installation failed: \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }

    @discardableResult
    static func removeForCurrentUser() -> HolyClaudeUsageBridgeRemovalOutcome? {
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return nil
        }
        let paths = HolyClaudeUsageBridgePaths.currentUser()
        do {
            let outcome = try remove(paths: paths)
            // The probe published the green-bar segment as a server-global
            // option; without this the last value would outlive the guard.
            clearTmuxUsageSegment()
            NotificationCenter.default.post(name: .holyClaudeUsageBridgeDidChange, object: nil)
            return outcome
        } catch {
            AppDelegate.logger.error(
                "Holy Claude usage guard removal failed: \(error.localizedDescription, privacy: .public)"
            )
            return nil
        }
    }

    static func install(
        paths: HolyClaudeUsageBridgePaths,
        policy: HolyClaudeUsagePolicy,
        fileManager: FileManager = .default
    ) throws -> HolyClaudeUsageBridgeInstallOutcome {
        var settings = try loadSettings(at: paths.settingsURL, fileManager: fileManager)
        let alreadyCurrent = try installationState(paths: paths, fileManager: fileManager) == .installed
            && (try? policyIsCurrent(paths: paths, policy: policy)) == true
        if alreadyCurrent {
            let updated = (try? updateAntigravityStatusLine(paths: paths, removing: false, fileManager: fileManager)) ?? false
            return updated ? .installed : .alreadyInstalled
        }

        for directory in [paths.usageDirectoryURL, paths.sessionsDirectoryURL, paths.accountsDirectoryURL] {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
        try writeHelper(probeScript, to: paths.probeURL, fileManager: fileManager)
        try writeHelper(guardScript, to: paths.guardURL, fileManager: fileManager)
        try writePolicy(policy, paths: paths)

        let command = shellQuote(paths.guardURL.path)
        for event in hookEvents {
            try replaceOwnedHooks(
                in: &settings,
                event: event,
                paths: paths,
                replacement: [
                    "matcher": "",
                    "hooks": [["type": "command", "command": command]],
                ]
            )
        }
        try writeSettings(settings, to: paths.settingsURL, fileManager: fileManager)
        // A malformed, foreign or unavailable Gemini configuration must not
        // stop the already-installed Claude/Codex collection pipeline.
        _ = try? updateAntigravityStatusLine(paths: paths, removing: false, fileManager: fileManager)
        return .installed
    }

    static func remove(
        paths: HolyClaudeUsageBridgePaths,
        fileManager: FileManager = .default
    ) throws -> HolyClaudeUsageBridgeRemovalOutcome {
        var settings = try loadSettings(at: paths.settingsURL, fileManager: fileManager)
        var removedAnything = false
        for event in hookEvents {
            removedAnything = try replaceOwnedHooks(
                in: &settings,
                event: event,
                paths: paths,
                replacement: nil
            ) || removedAnything
        }
        if removedAnything {
            try writeSettings(settings, to: paths.settingsURL, fileManager: fileManager)
        }
        removedAnything = ((try? updateAntigravityStatusLine(
            paths: paths, removing: true, fileManager: fileManager
        )) ?? false) || removedAnything
        for helper in [paths.probeURL, paths.guardURL] where fileManager.fileExists(atPath: helper.path) {
            if let contents = try? String(contentsOf: helper, encoding: .utf8), isOwnedHelper(contents) {
                try fileManager.removeItem(at: helper)
                removedAnything = true
            }
        }
        // The usage directory holds nothing secret (numbers, reset times,
        // account e-mail) and its per-account readings are what make the
        // meter useful again on re-enable, so it stays.
        return removedAnything ? .removed : .notInstalled
    }

    static func installationState(
        paths: HolyClaudeUsageBridgePaths,
        fileManager: FileManager = .default
    ) throws -> HolyClaudeUsageBridgeInstallationState {
        let settings = try loadSettings(at: paths.settingsURL, fileManager: fileManager)
        let command = shellQuote(paths.guardURL.path)
        var hookedEvents = 0
        for event in hookEvents {
            let owned = try ownedHandlers(in: settings, event: event, paths: paths)
            if owned.count == 1, owned[0]["command"] as? String == command {
                hookedEvents += 1
            } else if !owned.isEmpty {
                return .needsRepair("Holy's \(event) usage hook is present but not current")
            }
        }
        let probeCurrent = (try? String(contentsOf: paths.probeURL, encoding: .utf8)) == probeScript
        let guardCurrent = (try? String(contentsOf: paths.guardURL, encoding: .utf8)) == guardScript
        if hookedEvents == 0, !probeCurrent, !guardCurrent {
            return .notInstalled
        }
        if hookedEvents == hookEvents.count, probeCurrent, guardCurrent {
            return .installed
        }
        return .needsRepair("Holy's usage guard files or hooks are out of date")
    }

    @discardableResult
    private static func updateAntigravityStatusLine(
        paths: HolyClaudeUsageBridgePaths,
        removing: Bool,
        fileManager: FileManager
    ) throws -> Bool {
        guard let url = paths.antigravitySettingsURL,
              fileManager.fileExists(atPath: url.deletingLastPathComponent().path) else { return false }
        var settings = try loadSettings(at: url, fileManager: fileManager)
        let command = "HOLY_USAGE_DIR=" + shellQuote(paths.usageDirectoryURL.path)
            + " " + shellQuote(paths.probeURL.path) + " --antigravity-statusline"
        let existing = settings["statusLine"] as? [String: Any]
        let owned = existing?["command"] as? String == command
        if removing {
            guard owned else { return false }
            settings.removeValue(forKey: "statusLine")
        } else {
            guard settings["statusLine"] == nil || owned else { return false }
            let desired: [String: Any] = [
                "type": "command", "command": command,
                "enabled": true, "stack_with_default": true,
            ]
            if let existing, NSDictionary(dictionary: existing).isEqual(to: desired) { return false }
            settings["statusLine"] = desired
        }
        try writeSettings(settings, to: url, fileManager: fileManager)
        return true
    }

    static func writePolicy(_ policy: HolyClaudeUsagePolicy, paths: HolyClaudeUsageBridgePaths) throws {
        try FileManager.default.createDirectory(at: paths.usageDirectoryURL, withIntermediateDirectories: true)
        try policy.policyFileJSON().write(to: paths.policyURL, options: .atomic)
    }

    static func policyIsCurrent(paths: HolyClaudeUsageBridgePaths, policy: HolyClaudeUsagePolicy) throws -> Bool {
        guard let data = try? Data(contentsOf: paths.policyURL) else { return false }
        return data == (try policy.policyFileJSON())
    }

    // MARK: - Wrap-up request

    struct WrapUpRequest: Equatable, Codable, Sendable {
        let requestedAt: Date
        let expiresAt: Date
        let accountEmail: String?
        let reason: String

        private enum CodingKeys: String, CodingKey {
            case requestedAt = "requested_at"
            case expiresAt = "expires_at"
            case accountEmail = "account_email"
            case reason
        }
    }

    /// Asks every running Claude session to pause on its next tool call, for
    /// the policy's lead window, regardless of the numbers. Used when the operator is
    /// about to switch accounts and wants nothing in flight.
    static func requestWrapUp(
        paths: HolyClaudeUsageBridgePaths,
        policy: HolyClaudeUsagePolicy,
        accountEmail: String?,
        reason: String,
        now: Date = .now
    ) throws {
        let request = WrapUpRequest(
            requestedAt: now,
            expiresAt: now.addingTimeInterval(policy.leadMinutes * 60),
            accountEmail: accountEmail,
            reason: reason
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: paths.usageDirectoryURL, withIntermediateDirectories: true)
        try encoder.encode(request).write(to: paths.wrapUpRequestURL, options: .atomic)
    }

    static func cancelWrapUp(paths: HolyClaudeUsageBridgePaths) throws {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: paths.wrapUpRequestURL.path) else { return }
        try fileManager.removeItem(at: paths.wrapUpRequestURL)
    }

    static func activeWrapUpRequest(paths: HolyClaudeUsageBridgePaths, now: Date = .now) -> WrapUpRequest? {
        guard let data = try? Data(contentsOf: paths.wrapUpRequestURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        guard let request = try? decoder.decode(WrapUpRequest.self, from: data),
              request.expiresAt > now else { return nil }
        return request
    }

    // MARK: - Generated helpers

    static func isOwnedHelper(_ contents: String) -> Bool {
        contents.contains("Owner: \(ownerMarker)")
    }

    /// Polls Anthropic's OAuth usage endpoint with the keychain token and writes
    /// `usage/latest.json` and `usage/accounts/<email>.json`.
    /// The token is read over a pipe and sent only as a header: it never
    /// appears in a command line.
    static let probeScript = #"""
    #!/usr/bin/python3
    # Generated by Holy Ghostty. Owner: com.holyghostty.claude-usage.v1
    #
    # Reads the signed-in Claude Code account's OAuth token from the macOS
    # keychain, asks Anthropic's OAuth usage endpoint for the live rate-limit
    # windows, and writes a normalized snapshot that Holy's sidebar meter and the
    # usage guard hook both read. The token never leaves this process: it is read
    # from `security` over a pipe and sent only as a request header, never placed
    # in a command line.
    import contextlib
    import datetime as _datetime
    import fcntl
    import glob
    import json
    import math
    import os
    import re
    import subprocess
    import sys
    import threading
    import time
    import urllib.error
    import urllib.request
    from datetime import datetime

    SCHEMA = 1
    USAGE_URL = "https://api.anthropic.com/api/oauth/usage"
    KEYCHAIN_SERVICE = "Claude Code-credentials"
    CLAUDE_CONFIG = os.path.expanduser("~/.claude.json")
    # The endpoint's two window lengths, from its own bucket names. The weekly
    # window bounds how old a codex rollout snapshot may be before it is
    # ignored. The session window bounds per-session files: a session silent
    # for a whole window has nothing current to say. Neither projects
    # time-to-cap: the probe reports percent and reset times only.
    WEEKLY_WINDOW_SECONDS = 7 * 24 * 60 * 60
    SESSION_WINDOW_SECONDS = 5 * 60 * 60
    # A probe must finish inside one poll period so runs never pile up; the
    # keychain read gets a quarter of that period and the request the rest.
    KEYCHAIN_SHARE_OF_DEADLINE = 0.25
    GEMINI_INPUT_LIMIT = 65536
    GEMINI_MAX_AGE = 120
    GEMINI_CLI_CACHE_SECONDS = 180
    GEMINI_CREDITS_ACTIVE_CACHE_SECONDS = 60


    def usage_dir():
        override = os.environ.get("HOLY_USAGE_DIR")
        if override:
            return override
        return os.path.join(
            os.path.expanduser("~/Library/Application Support/Holy Ghostty"), "usage"
        )


    def load_policy(root):
        defaults = {
            "warn_percent": __WARN_PERCENT__,
            "restrain_percent": __RESTRAIN_PERCENT__,
            "critical_percent": __CRITICAL_PERCENT__,
            "lead_minutes": __LEAD_MINUTES__,
            "poll_seconds": __POLL_SECONDS__,
        }
        try:
            with open(os.path.join(root, "policy.json"), "r", encoding="utf-8") as handle:
                stored = json.load(handle)
        except (OSError, ValueError):
            stored = {}
        policy = dict(defaults)
        for key in policy:
            value = stored.get(key)
            if isinstance(value, (int, float)) and not isinstance(value, bool) and value > 0:
                policy[key] = float(value)
        if policy["restrain_percent"] < policy["warn_percent"]:
            policy["restrain_percent"] = policy["warn_percent"]
        if policy["critical_percent"] < policy["restrain_percent"]:
            policy["critical_percent"] = policy["restrain_percent"]
        return policy


    def read_keychain_token(deadline_seconds):
        try:
            out = subprocess.run(
                ["/usr/bin/security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"],
                capture_output=True,
                text=True,
                timeout=deadline_seconds,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired) as error:
            return None, "keychain read failed: %s" % error
        if out.returncode != 0:
            return None, "keychain item missing (is Claude Code logged in?)"
        try:
            blob = json.loads(out.stdout.strip())
        except ValueError:
            return None, "keychain item is not JSON"
        oauth = blob.get("claudeAiOauth") or {}
        token = oauth.get("accessToken")
        if not token:
            return None, "keychain item has no OAuth access token"
        meta = {
            "subscription": oauth.get("subscriptionType"),
            "tier": oauth.get("rateLimitTier"),
            "token_expires_at": _ms_to_s(oauth.get("expiresAt")),
        }
        return token, meta


    def _ms_to_s(value):
        if isinstance(value, (int, float)):
            return int(value / 1000)
        return None


    def read_account():
        try:
            with open(CLAUDE_CONFIG, "r", encoding="utf-8") as handle:
                config = json.load(handle)
        except (OSError, ValueError):
            return {}
        account = config.get("oauthAccount") or {}
        return {
            "email": account.get("emailAddress"),
            "account_uuid": account.get("accountUuid"),
            "organization": account.get("organizationName"),
        }


    def fetch_usage(token, deadline_seconds):
        request = urllib.request.Request(
            USAGE_URL,
            headers={
                "Authorization": "Bearer " + token,
                "anthropic-beta": "oauth-2025-04-20",
                "Accept": "application/json",
                "User-Agent": "holy-ghostty-usage-probe/1",
            },
        )
        try:
            with urllib.request.urlopen(request, timeout=deadline_seconds) as response:
                return json.loads(response.read().decode("utf-8")), None
        except urllib.error.HTTPError as error:
            detail = ""
            try:
                body = json.loads(error.read().decode("utf-8", "replace"))
                detail = str((body.get("error") or {}).get("message") or "")
            except Exception:
                detail = ""
            return None, ("HTTP %d from usage endpoint" % error.code) + (": " + detail if detail else "")
        except (urllib.error.URLError, OSError, ValueError) as error:
            return None, "usage endpoint unreachable: %s" % error


    def parse_iso(value):
        if not isinstance(value, str):
            return None
        text = value.strip()
        if text.endswith("Z"):
            text = text[:-1] + "+00:00"
        try:
            return int(datetime.fromisoformat(text).timestamp())
        except ValueError:
            return None


    def normalize(raw):
        """Turn the endpoint's `limits[]` (or the older flat fields) into buckets."""
        buckets = []
        limits = raw.get("limits")
        if isinstance(limits, list) and limits:
            for limit in limits:
                kind = limit.get("kind")
                scope = limit.get("scope") or {}
                model = ((scope.get("model") or {}).get("display_name")) if scope else None
                if kind == "session":
                    key, label, window = "session", "Session (5h)", SESSION_WINDOW_SECONDS
                elif kind == "weekly_all":
                    key, label, window = "weekly_all", "Week (all models)", WEEKLY_WINDOW_SECONDS
                elif kind == "weekly_scoped":
                    name = model or "scoped"
                    key, label, window = "weekly_scoped:" + name, "Week (%s)" % name, WEEKLY_WINDOW_SECONDS
                else:
                    key, label, window = str(kind), str(kind), WEEKLY_WINDOW_SECONDS
                buckets.append(
                    {
                        "key": key,
                        "label": label,
                        "percent": _number(limit.get("percent")),
                        "severity": limit.get("severity"),
                        "resets_at": parse_iso(limit.get("resets_at")),
                        "window_seconds": window,
                        "is_active": bool(limit.get("is_active")),
                    }
                )
        else:
            for key, label, window in (
                ("five_hour", "Session (5h)", SESSION_WINDOW_SECONDS),
                ("seven_day", "Week (all models)", WEEKLY_WINDOW_SECONDS),
            ):
                entry = raw.get(key)
                if not isinstance(entry, dict):
                    continue
                buckets.append(
                    {
                        "key": "session" if key == "five_hour" else "weekly_all",
                        "label": label,
                        "percent": _number(entry.get("utilization")),
                        "severity": None,
                        "resets_at": parse_iso(entry.get("resets_at")),
                        "window_seconds": window,
                        "is_active": True,
                    }
                )
        extra = raw.get("extra_usage") or {}
        return buckets, {
            "enabled": bool(extra.get("is_enabled")),
            "spend_limit_reached": bool(extra.get("spend_limit_reached")),
        }


    def _number(value):
        if isinstance(value, bool):
            return None
        if isinstance(value, (int, float)):
            try:
                value = float(value)
                return value if math.isfinite(value) else None
            except (OverflowError, ValueError):
                return None
        return None


    def provider_for(bucket):
        key = str(bucket.get("key") or "")
        if key.startswith("codex:"):
            return "codex"
        if key.startswith("gemini:"):
            return "gemini"
        if key in ("session", "weekly_all") or key.startswith("weekly_scoped:"):
            return "claude"
        return None


    def _gemini_buckets_from_quota(quota, now):
        buckets = []
        for pool, entry in sorted(quota.items()):
            # Antigravity's Claude/GPT pool is not a Gemini allowance and is
            # not the independent Claude subscription displayed by Holy.
            if not isinstance(pool, str) or not pool.startswith("gemini-") or len(pool) > 128:
                continue
            if not isinstance(entry, dict):
                continue
            short = "wk" if pool == "gemini-weekly" else sanitize_plain(pool[7:])[:16] or "pool"
            window_name = entry.get("window")
            if pool == "gemini-weekly" or window_name == "weekly":
                window_seconds = WEEKLY_WINDOW_SECONDS
            elif pool == "gemini-5h" or window_name == "5h":
                window_seconds = SESSION_WINDOW_SECONDS
            else:
                window_seconds = 0
            bucket = {"key": "gemini:" + sanitize_plain(pool), "label": "Gemini " + short,
                      "short": short, "percent": None, "resets_at": None,
                      "window_seconds": window_seconds,
                      "is_active": False, "status": "unavailable"}
            if entry.get("disabled") is True:
                bucket["status"] = "disabled"
            else:
                fraction = _number(entry.get("remaining_fraction"))
                reset = parse_iso(entry.get("reset_time"))
                relative = _number(entry.get("reset_in_seconds"))
                if "reset_time" not in entry and relative is not None and relative >= 0:
                    reset = now + relative
                bucket["resets_at"] = reset
                if fraction is not None and 0 <= fraction <= 1:
                    bucket["percent"] = (1 - fraction) * 100
                    bucket["is_active"] = True
                    bucket["status"] = "current"
                elif _number(entry.get("remaining_amount")) is not None and entry["remaining_amount"] >= 0:
                    # The public contract does not specify this amount's unit.
                    # Retain the reported amount, never invent tokens/requests.
                    bucket["remaining_amount"] = _number(entry["remaining_amount"])
                    bucket["status"] = "unit_unknown"
            buckets.append(bucket)
        return buckets


    def normalize_gemini(payload, now):
        """Official Antigravity statusLine JSON, not context_window or API
        billing. remaining_fraction is headroom for ONE named pool; convert
        it to used percent without combining pools or guessing a window.
        Contract: https://antigravity.google/docs/cli/statusline/
        """
        result = {"source": "antigravity-statusline", "observed_at": now,
                  "status": "unavailable", "buckets": []}
        if not isinstance(payload, dict) or payload.get("product") != "antigravity":
            return result
        if payload.get("agent_state") in ("authenticating", "initializing", "error"):
            return result
        account_obj = payload.get("account")
        email = payload.get("email") or (account_obj.get("email") if isinstance(account_obj, dict) else None)
        if not isinstance(email, str) or not re.fullmatch(r"[^\s@]{1,128}@[^\s@]{1,128}", email):
            result["status"] = "signed_out"
            return result
        result["account_email"] = email
        result["cli_version"] = sanitize_plain(str(payload.get("version") or ""))[:32]
        quota = payload.get("quota")
        if not isinstance(quota, dict) or len(quota) > 64:
            return result
        result["buckets"] = _gemini_buckets_from_quota(quota, now)
        result["status"] = "current" if result["buckets"] else "unsupported"
        return result


    def normalize_gemini_cli_usage(payload, now):
        """Official `agy --settings '{"disableSlashCommands":false}' --output-format json -p /usage`
        response: zero turns, zero tokens, structured `command.data.groups[].buckets[]`."""
        result = {"source": "antigravity-cli", "observed_at": now,
                  "status": "unavailable", "buckets": []}
        if not isinstance(payload, dict) or payload.get("status") != "SUCCESS":
            return result
        command = payload.get("command")
        data = command.get("data") if isinstance(command, dict) and command.get("name") == "usage" else None
        groups = data.get("groups") if isinstance(data, dict) else None
        if not isinstance(groups, list) or len(groups) > 32:
            return result
        quota = {}
        for group in groups:
            if not isinstance(group, dict):
                continue
            entries = group.get("buckets")
            if not isinstance(entries, list) or len(entries) > 64:
                continue
            for entry in entries:
                if not isinstance(entry, dict):
                    continue
                pool = entry.get("id")
                if isinstance(pool, str) and pool.startswith("gemini-") and len(pool) <= 128:
                    quota[pool] = entry
        result["buckets"] = _gemini_buckets_from_quota(quota, now)
        result["status"] = "current" if result["buckets"] else "unsupported"
        return result


    def agy_binary():
        override = os.environ.get("HOLY_AGY_BIN")
        if override is not None:
            return override if (override and os.access(override, os.X_OK)) else None
        candidates = [
            os.path.expanduser("~/.local/bin/agy"),
            os.path.expanduser("~/.gemini/antigravity-cli/bin/agy"),
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
        ]
        for candidate in candidates:
            if candidate and os.access(candidate, os.X_OK):
                return candidate
        from shutil import which
        return which("agy")


    def read_authoritative_gemini_email(antigravity_home=None):
        home = antigravity_home or os.environ.get("HOLY_ANTIGRAVITY_HOME", "~/.gemini/antigravity-cli")
        path = os.path.join(os.path.expanduser(home), "antigravity-oauth-token-unified")
        try:
            with open(path, "rb") as handle:
                data = handle.read(16384)
            parsed = json.loads(data) if len(data) < 16384 else None
            email = parsed.get("id_token_email") if isinstance(parsed, dict) else None
            if isinstance(email, str) and re.fullmatch(r"[^\s@]{1,128}@[^\s@]{1,128}", email):
                return email, "signed_in"
        except FileNotFoundError:
            return None, "missing"
        except (OSError, ValueError):
            pass
        # Never expose credential contents or accept pane identity on a failed read.
        return None, "unavailable"


    def gemini_metadata_timestamp(value):
        try:
            if value.startswith("0x"):
                value = bytes.fromhex(value[2:]).decode("ascii").rstrip("\x00")
            value = re.sub(r"\\000$", "", value)
            return _datetime.datetime.strptime(value, "%Y%m%d%H%M%SZ").replace(tzinfo=_datetime.timezone.utc).timestamp()
        except (ValueError, UnicodeError):
            return None


    def read_gemini_keychain_generation():
        """Return generation, status and UTC mdat using metadata only."""
        override = os.environ.get("HOLY_GEMINI_KEYCHAIN_STATE")
        if override is not None:
            if override in ("missing", "signed_out"):
                return None, "signed_out", None
            generation, sep, epoch = override[5:].partition("@") if override.startswith("cdat:") else ("", "", "")
            if re.fullmatch(r"[A-Za-z0-9:._-]{1,128}", generation):
                try:
                    mdat = float(epoch) if sep else gemini_metadata_timestamp(generation.split(":", 1)[1]) if ":" in generation else None
                    if mdat is not None and (not math.isfinite(mdat) or mdat < 0):
                        raise ValueError()
                    return generation, "signed_in", mdat
                except ValueError:
                    pass
            return None, "unavailable", None
        if os.environ.get("HOLY_ANTIGRAVITY_HOME") or os.environ.get("XCTestConfigurationFilePath"):
            return None, "disabled", None
        if not os.path.exists("/usr/bin/security"):
            return None, "unavailable", None
        try:
            probe = subprocess.run(
                ["/usr/bin/security", "find-generic-password", "-s", "gemini", "-a", "antigravity-unified"],
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                text=True, timeout=2,
            )
            if probe.returncode == 44:
                return None, "signed_out", None
            if probe.returncode != 0 or len(probe.stdout) > 16384:
                return None, "unavailable", None
            attributes = {}
            for line in probe.stdout.splitlines():
                match = re.fullmatch(r'\s*"(cdat|mdat)"<timedate>=(?:0x[0-9A-Fa-f]+\s+)?"([A-Za-z0-9:._-]{1,64})(?:\\000)?"\s*', line)
                if not match:
                    match = re.fullmatch(r'\s*"(cdat|mdat)"<timedate>=(0x[0-9A-Fa-f]{1,62})\s*', line)
                if match:
                    attributes[match[1]] = match[2]
            cdat, mdat = attributes.get("cdat"), attributes.get("mdat")
            generation = (cdat + ":" + mdat) if cdat and mdat else cdat
            if generation and len(generation) <= 128:
                return generation, "signed_in", gemini_metadata_timestamp(mdat) if mdat else None
        except (OSError, subprocess.SubprocessError, UnicodeError):
            pass
        return None, "unavailable", None


    def gemini_process_start_epoch(pid):
        """Kernel birth time, rendered in a fixed locale and UTC by ps."""
        if not isinstance(pid, int) or pid <= 0:
            return None
        try:
            probe = subprocess.run(
                ["/bin/ps", "-p", str(pid), "-o", "lstart="],
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                text=True, timeout=2, env=dict(os.environ, LC_ALL="C", TZ="UTC"),
            )
            if probe.returncode == 0:
                return _datetime.datetime.strptime(probe.stdout.strip(), "%a %b %d %H:%M:%S %Y").replace(tzinfo=_datetime.timezone.utc).timestamp()
        except (OSError, subprocess.SubprocessError, ValueError):
            pass
        return None


    def calling_agy_start_epoch():
        """Prefer the actual callback ancestor; accept only one pane descendant."""
        try:
            probe = subprocess.run(
                ["/bin/ps", "-axo", "pid=,ppid=,comm="], stdin=subprocess.DEVNULL,
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, timeout=2,
            )
            if probe.returncode != 0:
                return None
            procs = {}
            for line in probe.stdout.splitlines():
                parts = line.strip().split(None, 2)
                if len(parts) == 3 and parts[0].isdigit() and parts[1].isdigit():
                    procs[int(parts[0])] = (int(parts[1]), os.path.basename(parts[2]))
            def ancestors(pid):
                seen = set()
                while pid in procs and pid not in seen:
                    seen.add(pid)
                    yield pid
                    pid = procs[pid][0]
            for pid in ancestors(os.getppid()):
                if procs[pid][1] == "agy":
                    return gemini_process_start_epoch(pid)
            pane = os.environ.get("TMUX_PANE", "")
            socket = os.environ.get("TMUX", "").split(",", 1)[0]
            if not re.fullmatch(r"%[0-9]+", pane) or not socket:
                return None
            probe = subprocess.run(
                ["tmux", "-S", socket, "display-message", "-p", "-t", pane, "#{pane_pid}"],
                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                text=True, timeout=2,
            )
            if probe.returncode != 0 or not probe.stdout.strip().isdigit():
                return None
            pane_pid = int(probe.stdout.strip())
            candidates = [pid for pid, (_, name) in procs.items() if name == "agy" and pane_pid in ancestors(pid)]
            return gemini_process_start_epoch(candidates[0]) if len(candidates) == 1 else None
        except (OSError, subprocess.SubprocessError):
            return None


    @contextlib.contextmanager
    def gemini_account_lock(root):
        os.makedirs(root, mode=0o700, exist_ok=True)
        with open(os.path.join(root, ".antigravity-account.lock"), "a") as handle:
            try:
                fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                yield False
                return
            try:
                yield True
            finally:
                fcntl.flock(handle, fcntl.LOCK_UN)


    def valid_gemini_panes(values):
        if not isinstance(values, list):
            return []
        return list(dict.fromkeys(p for p in values if isinstance(p, str) and re.fullmatch(r"%[0-9]+", p)))[:64]


    def read_gemini_account_state(root):
        try:
            with open(os.path.join(root, "antigravity-last-account.json"), "r", encoding="utf-8") as handle:
                data = handle.read(16384)
            parsed = json.loads(data) if len(data) < 16384 else None
            if not isinstance(parsed, dict):
                return {}
            out = {"logout_armed": bool(parsed.get("logout_armed"))}
            email = parsed.get("active_email") or parsed.get("account_email")
            if isinstance(email, str) and re.fullmatch(r"[^\s@]{1,128}@[^\s@]{1,128}", email):
                out["active_email"] = email
            for key, pattern in (("keychain_gen", r"[A-Za-z0-9:._-]{1,128}"), ("logout_pane", r"%[0-9]+")):
                value = parsed.get(key)
                if isinstance(value, str) and re.fullmatch(pattern, value):
                    out[key] = value
            switched_at = _number(parsed.get("switched_at"))
            if switched_at is not None:
                out["switched_at"] = switched_at
            out["pending_panes"] = valid_gemini_panes(parsed.get("pending_panes"))
            attempts = parsed.get("last_straggler_attempt_at")
            out["last_straggler_attempt_at"] = {
                pane: _number(attempts.get(pane)) for pane in out["pending_panes"]
                if isinstance(attempts, dict) and _number(attempts.get(pane)) is not None
            }
            return out
        except (OSError, ValueError):
            return {}


    def write_gemini_account_state(root, record):
        write_atomic(os.path.join(root, "antigravity-last-account.json"), json.dumps(record) + "\n")


    def sync_authoritative_gemini_account(root, state, email, now):
        changed = bool(state.get("active_email") and state["active_email"] != email)
        if changed:
            clear_gemini_caches(root)
            state["switched_at"] = now
            state["last_straggler_attempt_at"] = {}
        state.update(active_email=email, account_email=email, logout_armed=False)
        write_gemini_account_state(root, state)
        if changed:
            spawn_agy_rotate_reload()
        return changed


    def retry_gemini_stragglers(root, state, now, only_panes=None):
        pending = valid_gemini_panes(state.get("pending_panes"))
        attempts = state.get("last_straggler_attempt_at") or {}
        due = [pane for pane in pending if (only_panes is None or pane in only_panes)
               and (pane not in attempts or now - attempts[pane] >= 15)]
        if due:
            state["last_straggler_attempt_at"] = dict(attempts, **{pane: now for pane in due})
            write_gemini_account_state(root, state)
            spawn_agy_rotate_reload(due)


    def capture_gemini_status(root, now):
        """Bounded local observation; disk identity wins over cached pane identity."""
        try:
            data = sys.stdin.buffer.read(GEMINI_INPUT_LIMIT + 1)
            payload = json.loads(data) if len(data) <= GEMINI_INPUT_LIMIT else None
        except (OSError, ValueError):
            payload = None
        result = normalize_gemini(payload, now)
        with gemini_account_lock(root) as locked:
            if not locked:
                return 0
            auth_email, auth_status = read_authoritative_gemini_email()
            if auth_status == "unavailable":
                return 0
            state = read_gemini_account_state(root)
            new_email = result.get("account_email")
            status_path = os.path.join(root, "antigravity-status.json")
            if auth_email:
                # Observe a real switch even if the first callback is a straggler.
                sync_authoritative_gemini_account(root, state, auth_email, now)
                if new_email and new_email != auth_email:
                    pane = os.environ.get("TMUX_PANE", "")
                    state["pending_panes"] = valid_gemini_panes(state.get("pending_panes", []) + [pane])
                    write_gemini_account_state(root, state)
                    retry_gemini_stragglers(root, state, now, [pane])
                    return 0
                if new_email != auth_email:
                    return 0
                write_atomic(status_path, json.dumps(result) + "\n")
                return 0

            # Keychain metadata proves login generations, never account email.
            # Pair it with the callback identity without letting stale RAM
            # consume the logout latch during browser OAuth.
            kc_gen, kc_status, kc_mdat_epoch = read_gemini_keychain_generation()
            pane = os.environ.get("TMUX_PANE", "")
            caller_pane = pane if re.fullmatch(r"%[0-9]+", pane) else None
            previous = read_gemini_status(root)
            active_email = state.get("active_email")
            logout_armed = bool(state.get("logout_armed"))
            bound_gen = state.get("keychain_gen")
            if kc_status == "signed_out" and result.get("status") != "signed_out":
                return 0
            if result.get("status") == "signed_out":
                if kc_status == "signed_in" and bound_gen and kc_gen == bound_gen:
                    return 0
                clear_gemini_caches(root)
                write_atomic(status_path, json.dumps(result) + "\n")
                state.update(active_email=previous.get("account_email") or active_email, logout_armed=True)
                if caller_pane:
                    state["logout_pane"] = caller_pane
                else:
                    state.pop("logout_pane", None)
                write_gemini_account_state(root, state)
                return 0
            if kc_status == "signed_in" and kc_mdat_epoch is not None:
                proc_start_epoch = calling_agy_start_epoch()
                if new_email and proc_start_epoch is not None and proc_start_epoch >= kc_mdat_epoch - 2.0:
                    # Birth after mdat proves this callback read the current credential.
                    state["keychain_gen"] = kc_gen
                    state.pop("logout_pane", None)
                    state["pending_panes"] = [p for p in state.get("pending_panes", []) if p != caller_pane]
                    state.get("last_straggler_attempt_at", {}).pop(caller_pane, None)
                    sync_authoritative_gemini_account(root, state, new_email, now)
                    write_atomic(status_path, json.dumps(result) + "\n")
                    return 0
                # Old or unverified processes cannot bind a generation or define its account.
                if new_email and active_email and new_email != active_email and caller_pane:
                    state["pending_panes"] = valid_gemini_panes(state.get("pending_panes", []) + [caller_pane])
                    write_gemini_account_state(root, state)
                    retry_gemini_stragglers(root, state, now, [caller_pane])
                if new_email != active_email or bound_gen != kc_gen or logout_armed:
                    return 0
                write_atomic(status_path, json.dumps(result) + "\n")
                return 0
            generation_changed = bool(kc_status == "signed_in" and kc_gen and bound_gen and kc_gen != bound_gen)
            if generation_changed and new_email:
                if new_email != active_email or (caller_pane and caller_pane == state.get("logout_pane")):
                    state["keychain_gen"] = kc_gen
                    state.pop("logout_pane", None)
                    changed = sync_authoritative_gemini_account(root, state, new_email, now)
                    write_atomic(status_path, json.dumps(result) + "\n")
                    if not changed:
                        spawn_agy_rotate_reload()
                    return 0
                if logout_armed:
                    return 0
                # An unchanged account can refresh mdat without a fleet reload.
                state["keychain_gen"] = kc_gen
            if (logout_armed and state.get("logout_pane") and caller_pane
                    and caller_pane != state["logout_pane"]
                    and (kc_status != "signed_in" or kc_gen == bound_gen)):
                return 0
            if kc_status == "signed_in" and not bound_gen and not logout_armed:
                state["keychain_gen"] = kc_gen
            if active_email and not logout_armed and new_email and new_email != active_email:
                state["pending_panes"] = valid_gemini_panes(state.get("pending_panes", []) + [caller_pane])
                write_gemini_account_state(root, state)
                retry_gemini_stragglers(root, state, now, [caller_pane])
                return 0
            old_email = previous.get("account_email") or active_email
            email_changed = bool(old_email and new_email and old_email != new_email)
            if email_changed:
                clear_gemini_caches(root)
            write_atomic(status_path, json.dumps(result) + "\n")
            if new_email:
                state.update(active_email=new_email, account_email=new_email, logout_armed=False)
                state.pop("logout_pane", None)
                if kc_status == "signed_in":
                    state["keychain_gen"] = kc_gen
                if logout_armed and email_changed:
                    state["switched_at"] = now
                    state["last_straggler_attempt_at"] = {}
                write_gemini_account_state(root, state)
            if logout_armed and email_changed:
                spawn_agy_rotate_reload()
        return 0


    def agy_rotate_binary():
        override = os.environ.get("HOLY_AGY_ROTATE_BIN")
        if override is not None:
            return override if (override and os.access(override, os.X_OK)) else None
        if os.environ.get("HOLY_ANTIGRAVITY_HOME") or os.environ.get("XCTestConfigurationFilePath"):
            return None
        candidate = os.path.expanduser("~/.local/bin/agy-rotate")
        return candidate if os.access(candidate, os.X_OK) else None


    def spawn_agy_rotate_reload(only_panes=()):
        rotator = agy_rotate_binary()
        if not rotator:
            return
        cmd = [rotator, "reload"]
        env = dict(os.environ)
        if only_panes:
            cmd.append("--no-notify")
            for pane in only_panes:
                cmd.extend(["--only-pane", pane])
            # A statusLine retry targets its own now-idle pane. The rotator
            # still independently enforces visibility, draft and work holds.
            env.pop("TMUX_PANE", None)
        caller_pane = (os.environ.get("TMUX_PANE") or "").strip()
        if caller_pane and not only_panes:
            cmd.extend(["--exclude-pane", caller_pane])
        try:
            subprocess.Popen(
                cmd,
                env=env,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
        except OSError:
            pass


    def read_gemini_status(root):
        try:
            with open(os.path.join(root, "antigravity-status.json"), "r", encoding="utf-8") as handle:
                data = handle.read(GEMINI_INPUT_LIMIT + 1)
            result = json.loads(data) if len(data) <= GEMINI_INPUT_LIMIT else None
            if isinstance(result, dict) and result.get("source") == "antigravity-statusline":
                return result
        except (OSError, ValueError):
            pass
        return {}


    def clear_gemini_caches(root):
        for name in ("antigravity-cli.json", "antigravity-credits.json"):
            try:
                os.unlink(os.path.join(root, name))
            except FileNotFoundError:
                pass


    def _validate_gemini_reading(result, expected_source, max_age, now):
        unavailable = {"source": expected_source, "status": "unavailable", "buckets": []}
        if not isinstance(result, dict) or result.get("source") != expected_source:
            return unavailable, False
        observed = _number(result.get("observed_at"))
        if observed is None or observed > now + 5 or now - observed > max_age:
            return dict(unavailable, status="stale", observed_at=observed), False
        if result.get("status") not in ("current", "signed_out", "unsupported", "unavailable"):
            return unavailable, False
        buckets = result.get("buckets")
        if not isinstance(buckets, list) or len(buckets) > 64:
            return unavailable, False
        cleaned_buckets = []
        for bucket in buckets:
            if not isinstance(bucket, dict) or provider_for(bucket) != "gemini":
                return unavailable, False
            copy = dict(bucket)
            reset = _number(copy.get("resets_at"))
            if reset is not None and reset <= now:
                copy["percent"] = None
                copy.pop("remaining_amount", None)
                copy["status"] = "stale"
            cleaned_buckets.append(copy)
        out = {k: v for k, v in result.items() if k != "token_fp"}
        out["buckets"] = cleaned_buckets
        return out, True


    def collect_gemini_cli(root, now, deadline_seconds, account_email=None, force=False):
        """Poll `agy --output-format json -p /usage` (0 turns, 0 tokens) when no
        fresh statusLine callback exists. `agy` stores credentials in macOS
        Keychain unless SSH_* variables force file-only mode, and `agy models`
        provides a fast non-interactive auth check that never opens OAuth."""
        antigravity_home = os.path.expanduser(
            os.environ.get("HOLY_ANTIGRAVITY_HOME", "~/.gemini/antigravity-cli")
        )
        if not os.path.isdir(antigravity_home) and os.environ.get("HOLY_AGY_BIN") is None:
            return None
        binary = agy_binary()
        if not binary:
            return None
        cache_path = os.path.join(root, "antigravity-cli.json")

        cached = None
        try:
            with open(cache_path, "r", encoding="utf-8") as handle:
                raw_cached = handle.read(GEMINI_INPUT_LIMIT + 1)
            if len(raw_cached) <= GEMINI_INPUT_LIMIT:
                parsed_cached = json.loads(raw_cached)
                if isinstance(parsed_cached, dict):
                    cached = parsed_cached
        except (OSError, ValueError):
            cached = None

        if cached and account_email and cached.get("account_email") != account_email:
            # Untagged legacy caches cannot prove ownership either.
            cached = None
            try:
                os.unlink(cache_path)
            except FileNotFoundError:
                pass

        if cached and not force:
            validated, fresh = _validate_gemini_reading(cached, "antigravity-cli", GEMINI_CLI_CACHE_SECONDS, now)
            if fresh and validated.get("status") == "current" and all(
                b.get("status") != "stale" for b in validated.get("buckets") or []
            ):
                return validated

        env = {k: v for k, v in os.environ.items() if not k.startswith("ANTIGRAVITY_")}
        env["PATH"] = env.get("PATH", "/usr/bin:/bin") + os.pathsep + os.path.dirname(binary)
        # Antigravity switches from macOS Keychain to file-only token storage
        # when SSH_* variables are inherited (e.g. from a tmux server started
        # over SSH). Clear them on macOS so Keychain login resolves cleanly.
        if sys.platform == "darwin":
            for ssh_var in ("SSH_CLIENT", "SSH_CONNECTION", "SSH_TTY"):
                env.pop(ssh_var, None)

        budget = max(8.0, float(deadline_seconds))
        try:
            models_proc = subprocess.run(
                [binary, "models"],
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=min(6.0, budget * 0.45),
                check=False,
                env=env,
            )
        except (OSError, subprocess.TimeoutExpired):
            models_proc = None

        if models_proc is None:
            if cached:
                observed = _number(cached.get("observed_at"))
                if observed is not None and 0 <= now - observed <= SESSION_WINDOW_SECONDS:
                    return {"source": "antigravity-cli", "observed_at": observed, "status": "stale", "buckets": []}
            return None

        if models_proc.returncode != 0:
            models_text = ((models_proc.stdout or "") + "\n" + (models_proc.stderr or "")).lower()
            if "sign in" in models_text or "not logged" in models_text or "unauthenticated" in models_text:
                try:
                    os.remove(cache_path)
                except OSError:
                    pass
                return {"source": "antigravity-cli", "observed_at": now, "status": "signed_out", "buckets": []}
            if cached:
                observed = _number(cached.get("observed_at"))
                if observed is not None and 0 <= now - observed <= SESSION_WINDOW_SECONDS:
                    return {"source": "antigravity-cli", "observed_at": observed, "status": "stale", "buckets": []}
            return None

        try:
            proc = subprocess.run(
                [binary, "--settings", '{"disableSlashCommands":false}', "--output-format", "json", "-p", "/usage"],
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=min(12.0, max(6.0, budget * 0.65)),
                check=False,
                env=env,
            )
        except (OSError, subprocess.TimeoutExpired):
            proc = None

        if proc is not None:
            combined = ((proc.stdout or "") + "\n" + (proc.stderr or "")).lower()
            if proc.returncode != 0 and ("sign in" in combined or "unauthenticated" in combined or "not logged" in combined):
                try:
                    os.remove(cache_path)
                except OSError:
                    pass
                return {"source": "antigravity-cli", "observed_at": now, "status": "signed_out", "buckets": []}
            if proc.returncode == 0 and len(proc.stdout or "") <= GEMINI_INPUT_LIMIT:
                try:
                    payload = json.loads(proc.stdout)
                except ValueError:
                    payload = None
                reading = normalize_gemini_cli_usage(payload, now)
                if reading.get("status") in ("current", "unsupported"):
                    if account_email:
                        reading["account_email"] = account_email
                    os.makedirs(root, mode=0o700, exist_ok=True)
                    write_atomic(cache_path, json.dumps(reading) + "\n")
                    return reading

        if cached:
            observed = _number(cached.get("observed_at"))
            if observed is not None and 0 <= now - observed <= SESSION_WINDOW_SECONDS:
                return {"source": "antigravity-cli", "observed_at": observed, "status": "stale", "buckets": []}
        return None


    def normalize_gemini_cli_credits(payload):
        """Official `agy --settings '{"disableSlashCommands":false}' --output-format json -p /credits`
        response: zero turns, zero tokens, structured `command.data.remaining_credits`."""
        if not isinstance(payload, dict) or payload.get("status") != "SUCCESS":
            return None
        command = payload.get("command")
        data = command.get("data") if isinstance(command, dict) and command.get("name") == "credits" else None
        if not isinstance(data, dict):
            return None
        remaining = _decimal(data.get("remaining_credits"))
        if remaining is None or remaining < 0:
            return None
        return remaining


    def read_gemini_overage_enabled(antigravity_home=None):
        home = antigravity_home or os.path.expanduser(
            os.environ.get("HOLY_ANTIGRAVITY_HOME", "~/.gemini/antigravity-cli")
        )
        try:
            with open(os.path.join(home, "settings.json"), "r", encoding="utf-8") as handle:
                raw = handle.read(GEMINI_INPUT_LIMIT + 1)
            if len(raw) <= GEMINI_INPUT_LIMIT:
                settings = json.loads(raw)
                if isinstance(settings, dict) and isinstance(settings.get("useG1Credits"), bool):
                    return settings["useG1Credits"]
        except (OSError, ValueError):
            pass
        return False


    def gemini_credits_meta(remaining_credits, overage_enabled, buckets):
        """Gemini AI Premium credit balance beside the plan windows, and whether
        Antigravity is actively drawing on it right now (`useG1Credits: true`
        with a funded balance and any active Gemini quota window at 100%)."""
        balance = _decimal(remaining_credits)
        if balance is None or balance < 0:
            return None
        has = balance > 0
        enabled = True if overage_enabled is None else bool(overage_enabled)
        spent = any(
            b.get("status") == "current"
            and isinstance(b.get("percent"), (int, float))
            and b["percent"] >= 100
            for b in (buckets or [])
        )
        return {
            "balance": balance,
            "has": has,
            "unlimited": False,
            "overage_enabled": enabled,
            "on_credits": bool(has and enabled and spent),
        }


    def collect_gemini_credits(root, now, deadline_seconds, account_email=None, spending=False, force=False):
        """Poll `agy --output-format json -p /credits` (0 turns, 0 tokens).
        Cached for 3m while plan windows pay, and 60s once any Gemini window hits
        100% so active credit consumption ticks down promptly."""
        antigravity_home = os.path.expanduser(
            os.environ.get("HOLY_ANTIGRAVITY_HOME", "~/.gemini/antigravity-cli")
        )
        if not os.path.isdir(antigravity_home) and os.environ.get("HOLY_AGY_BIN") is None:
            return None
        binary = agy_binary()
        if not binary:
            return None
        cache_path = os.path.join(root, "antigravity-credits.json")
        ttl = GEMINI_CREDITS_ACTIVE_CACHE_SECONDS if spending else GEMINI_CLI_CACHE_SECONDS

        cached = None
        try:
            with open(cache_path, "r", encoding="utf-8") as handle:
                raw_cached = handle.read(GEMINI_INPUT_LIMIT + 1)
            if len(raw_cached) <= GEMINI_INPUT_LIMIT:
                parsed = json.loads(raw_cached)
                if isinstance(parsed, dict):
                    cached = parsed
        except (OSError, ValueError):
            cached = None

        if cached is not None:
            cached_email = cached.get("account_email")
            if account_email and account_email != cached_email:
                cached = None
                try:
                    os.remove(cache_path)
                except OSError:
                    pass

        if cached is not None and not force:
            observed = _number(cached.get("observed_at"))
            remaining = _decimal(cached.get("remaining_credits"))
            if observed is not None and remaining is not None and remaining >= 0 and -5 <= now - observed <= ttl:
                return remaining

        env = {k: v for k, v in os.environ.items() if not k.startswith("ANTIGRAVITY_")}
        env["PATH"] = env.get("PATH", "/usr/bin:/bin") + os.pathsep + os.path.dirname(binary)
        if sys.platform == "darwin":
            for ssh_var in ("SSH_CLIENT", "SSH_CONNECTION", "SSH_TTY"):
                env.pop(ssh_var, None)

        budget = max(6.0, float(deadline_seconds))
        try:
            proc = subprocess.run(
                [binary, "--settings", '{"disableSlashCommands":false}', "--output-format", "json", "-p", "/credits"],
                stdin=subprocess.DEVNULL,
                capture_output=True,
                text=True,
                timeout=min(10.0, max(5.0, budget * 0.5)),
                check=False,
                env=env,
            )
        except (OSError, subprocess.TimeoutExpired):
            proc = None

        if proc is not None:
            combined = ((proc.stdout or "") + "\n" + (proc.stderr or "")).lower()
            if proc.returncode != 0 and ("sign in" in combined or "unauthenticated" in combined or "not logged" in combined):
                try:
                    os.remove(cache_path)
                except OSError:
                    pass
                return None
            if proc.returncode == 0 and len(proc.stdout or "") <= GEMINI_INPUT_LIMIT:
                try:
                    payload = json.loads(proc.stdout)
                except ValueError:
                    payload = None
                remaining = normalize_gemini_cli_credits(payload)
                if remaining is not None:
                    record = {"observed_at": now, "remaining_credits": remaining}
                    if account_email:
                        record["account_email"] = account_email
                    os.makedirs(root, mode=0o700, exist_ok=True)
                    write_atomic(cache_path, json.dumps(record) + "\n")
                    return remaining

        if cached is not None:
            observed = _number(cached.get("observed_at"))
            remaining = _decimal(cached.get("remaining_credits"))
            if observed is not None and remaining is not None and remaining >= 0 and 0 <= now - observed <= SESSION_WINDOW_SECONDS:
                return remaining
        return None


    def _attach_gemini_credits(root, result, now, deadline_seconds, force=False):
        if not isinstance(result, dict):
            return result
        if result.get("status") == "signed_out":
            try:
                os.remove(os.path.join(root, "antigravity-credits.json"))
            except OSError:
                pass
            out = dict(result)
            out.pop("credits", None)
            return out
        if result.get("status") != "current" or not deadline_seconds or deadline_seconds <= 0:
            return result
        buckets = result.get("buckets") or []
        overage_enabled = read_gemini_overage_enabled()
        spending = any(
            b.get("status") == "current"
            and isinstance(b.get("percent"), (int, float))
            and b["percent"] >= 100
            for b in buckets
        )
        remaining = collect_gemini_credits(
            root, now, deadline_seconds,
            account_email=result.get("account_email"),
            spending=spending, force=force,
        )
        meta = gemini_credits_meta(remaining, overage_enabled, buckets)
        if meta is None:
            return result
        out = dict(result)
        out["credits"] = meta
        return out


    def collect_gemini(root, now, deadline_seconds=0, force=False):
        """Read a fresh statusLine callback first (`0 ms`); when absent or stale
        during an active probe cycle (`deadline_seconds > 0`), fall back to the
        read-only `agy -p /usage` query so existing/idle sessions and shells
        always display live Gemini headroom.
        """
        unavailable = {"source": "antigravity-statusline", "status": "unavailable", "buckets": []}
        auth_email, auth_status = read_authoritative_gemini_email()
        if auth_status == "unavailable":
            return unavailable
        if deadline_seconds and deadline_seconds > 0:
            with gemini_account_lock(root) as locked:
                if locked:
                    state = read_gemini_account_state(root)
                    if auth_email:
                        sync_authoritative_gemini_account(root, state, auth_email, now)
                    retry_gemini_stragglers(root, state, now)
        raw_status = read_gemini_status(root)
        if auth_email and raw_status.get("account_email") != auth_email:
            raw_status = dict(unavailable, account_email=auth_email)
        statusline_result, fresh = _validate_gemini_reading(
            raw_status, "antigravity-statusline", GEMINI_MAX_AGE, now
        )
        signed_out = raw_status.get("status") == "signed_out"
        account_email = auth_email or (None if signed_out else raw_status.get("account_email"))
        if not isinstance(account_email, str) or not re.fullmatch(r"[^\s@]{1,128}@[^\s@]{1,128}", account_email):
            account_email = None
        if signed_out:
            # Logout is an identity boundary, even after the callback ages out.
            # Only an explicitly forced, successful CLI query can cross it.
            clear_gemini_caches(root)
            statusline_result = dict(unavailable, status="signed_out", observed_at=raw_status.get("observed_at"))
            if not force:
                return statusline_result
        # Idle TUIs can redraw quotas whose reset time has already passed.
        elif fresh and not force and (
            statusline_result.get("status") != "current"
            or all(b.get("status") != "stale" for b in statusline_result.get("buckets") or [])
        ):
            return _attach_gemini_credits(root, statusline_result, now, deadline_seconds)

        if deadline_seconds and deadline_seconds > 0:
            cli_result = collect_gemini_cli(root, now, deadline_seconds, account_email=account_email, force=force)
            if signed_out and (cli_result or {}).get("status") not in ("current", "unsupported"):
                return statusline_result
            if cli_result is not None:
                if not signed_out and statusline_result.get("cli_version") and not cli_result.get("cli_version"):
                    cli_result = dict(cli_result, cli_version=statusline_result["cli_version"])
                return _attach_gemini_credits(root, cli_result, now, deadline_seconds, force=force)
        return statusline_result


    def _decimal(value):
        """A number the app server may send as a decimal string
        ("58467.7903000000" for the credit balance)."""
        number = _number(value)
        if number is not None:
            return number
        if isinstance(value, str):
            try:
                return float(value.strip())
            except ValueError:
                return None
        return None


    def codex_credits_meta(credits, ordinary_usage_allowed, buckets):
        """The credit balance beside the plan windows, and whether Codex is
        drawing on it right now. The app server says so outright
        (ordinaryUsageAllowed false once the plan window is spent, credits
        then pay for every turn: 2026-11-02, the balance began falling in the
        same minute the weekly window hit 100). A rollout snapshot carries the
        balance but no such flag, so there "on credits" is the balance plus a
        spent primary window."""
        if not isinstance(credits, dict):
            return None
        balance = _decimal(credits.get("balance"))
        has = bool(credits.get("hasCredits", credits.get("has_credits")))
        unlimited = bool(credits.get("unlimited"))
        funded = has and (unlimited or (balance or 0) > 0)
        if isinstance(ordinary_usage_allowed, bool):
            on_credits = funded and not ordinary_usage_allowed
        else:
            spent = any(
                (b.get("key") or "").endswith(":primary") and isinstance(b.get("percent"), (int, float))
                and b["percent"] >= 100
                for b in buckets
            )
            on_credits = funded and spent
        return {
            "balance": balance,
            "has": has,
            "unlimited": unlimited,
            "on_credits": on_credits,
        }


    def sanitize_plain(text):
        """Text bound for the tmux #{E:...} sink: plain alphabet only."""
        return re.sub(r"[^A-Za-z0-9 ._+-]", "", str(text or ""))[:48]


    def _window_short(minutes):
        if minutes == 300:
            return "5h"
        if minutes == 10080:
            return "wk"
        return "%dm" % int(minutes or 0)


    def codex_binary():
        override = os.environ.get("HOLY_CODEX_BIN")
        candidates = [override] if override else []
        # Prefer the vendored native binary: the npm bin/codex is a Node
        # shim, and the app's environment has no node on PATH.
        for root in ("~/.nvm/versions/node/*/lib/node_modules", "/opt/homebrew/lib/node_modules", "/usr/local/lib/node_modules"):
            candidates += sorted(glob.glob(os.path.expanduser(
                root + "/@openai/codex/node_modules/@openai/codex-*/vendor/*/bin/codex"
            )), reverse=True)
        candidates += sorted(
            glob.glob(os.path.expanduser("~/.nvm/versions/node/*/bin/codex")), reverse=True
        )
        candidates += ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"]
        for candidate in candidates:
            if candidate and os.access(candidate, os.X_OK):
                return candidate
        from shutil import which
        return which("codex")


    def codex_rpc(deadline_seconds):
        """One codex app-server round trip: rate limits plus the usage summary.

        The app server answers from codex's own auth (token refresh included)
        without spending any model tokens. Marked experimental upstream, so
        every failure degrades to (None, None) and the rollout fallback."""
        binary = codex_binary()
        if not binary:
            return None, None
        try:
            # A shim binary resolves `node` from its own directory; make sure
            # that directory is on PATH even in the app's minimal environment.
            env = dict(os.environ)
            env["PATH"] = (env.get("PATH", "/usr/bin:/bin") + os.pathsep + os.path.dirname(binary))
            proc = subprocess.Popen(
                [binary, "app-server"],
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                text=True,
                env=env,
            )
        except OSError:
            return None, None
        replies = {}

        def reader():
            try:
                for line in proc.stdout:
                    try:
                        message = json.loads(line)
                    except ValueError:
                        continue
                    if isinstance(message, dict) and "id" in message:
                        replies[message["id"]] = message
            except Exception:
                pass

        thread = threading.Thread(target=reader, daemon=True)
        thread.start()
        try:
            def send(request_id, method, params):
                proc.stdin.write(json.dumps({
                    "jsonrpc": "2.0", "id": request_id, "method": method, "params": params,
                }) + "\n")
                proc.stdin.flush()

            deadline = time.time() + deadline_seconds
            send(1, "initialize", {"clientInfo": {
                "name": "holy-ghostty-usage", "title": "Holy Ghostty", "version": "1",
            }})
            while 1 not in replies and time.time() < deadline:
                time.sleep(0.05)
            if 1 not in replies:
                return None, None
            send(2, "account/rateLimits/read", {})
            send(3, "account/usage/read", {})
            while 2 not in replies and time.time() < deadline:
                time.sleep(0.05)
            limits = (replies.get(2) or {}).get("result")
            # The usage summary is garnish: take it only if it is already in.
            usage = (replies.get(3) or {}).get("result")
            return (limits if isinstance(limits, dict) else None,
                    usage if isinstance(usage, dict) else None)
        except (OSError, ValueError):
            return None, None
        finally:
            try:
                proc.kill()
            except OSError:
                pass


    def _codex_bucket(limit_id, slot, name, percent, minutes, resets_at):
        window = _window_short(minutes)
        if limit_id == "codex":
            label = "Codex (%s)" % ("week" if window == "wk" else window)
            short, on_bar = window, True
        else:
            display = name or sanitize_plain(limit_id)
            model = display[4:] if display.upper().startswith("GPT-") else display
            label = "Codex %s (%s)" % (display, "week" if window == "wk" else window)
            # Model chips earn bar space only while they carry real usage;
            # the popover always lists them all.
            short, on_bar = "%s %s" % (model, window), percent > 0
        return {
            "key": "codex:%s:%s" % (sanitize_plain(limit_id) or "limit", slot),
            "label": label,
            "percent": float(percent),
            "severity": None,
            "resets_at": int(resets_at) if isinstance(resets_at, (int, float)) else None,
            "window_seconds": int(minutes or 0) * 60,
            "is_active": percent > 0,
            "short": short,
            "bar": on_bar,
        }


    def normalize_codex(raw):
        """rateLimits/read result (camelCase) into buckets, dynamically: every
        limit id the endpoint reports is rendered, so a future top model
        appears without a code change."""
        limits = raw.get("rateLimitsByLimitId") or {}
        if not limits and isinstance(raw.get("rateLimits"), dict):
            limits = {"codex": raw["rateLimits"]}
        buckets = []
        for limit_id in sorted(limits):
            entry = limits[limit_id] or {}
            name = sanitize_plain(entry.get("limitName") or "")
            for slot in ("primary", "secondary"):
                window = entry.get(slot)
                if not isinstance(window, dict):
                    continue
                percent = _number(window.get("usedPercent"))
                if percent is None:
                    continue
                buckets.append(_codex_bucket(
                    limit_id, slot, name, percent,
                    window.get("windowDurationMins") or 0, window.get("resetsAt"),
                ))
        return buckets


    def codex_fallback_snapshot(now):
        """Last-known rate_limits snapshot from the newest session rollout
        file: codex writes it (snake_case) on every token_count event."""
        home = os.path.expanduser(os.environ.get("HOLY_CODEX_HOME", "~/.codex"))
        pattern = os.path.join(home, "sessions", "*", "*", "*", "rollout-*.jsonl")
        newest, newest_mtime = None, 0
        for path in glob.glob(pattern):
            try:
                mtime = os.path.getmtime(path)
            except OSError:
                continue
            if mtime > newest_mtime:
                newest, newest_mtime = path, mtime
        if newest is None or now - newest_mtime > WEEKLY_WINDOW_SECONDS:
            return None
        try:
            with open(newest, "rb") as handle:
                handle.seek(0, os.SEEK_END)
                handle.seek(max(0, handle.tell() - 262144))
                tail = handle.read().decode("utf-8", "replace")
        except OSError:
            return None
        snapshot = None
        for line in tail.split("\n"):
            if '"rate_limits"' not in line:
                continue
            try:
                payload = json.loads(line).get("payload") or {}
            except ValueError:
                continue
            if isinstance(payload.get("rate_limits"), dict):
                snapshot = payload["rate_limits"]
        return snapshot


    def codex_fallback_buckets(now, snapshot=None):
        snapshot = snapshot if snapshot is not None else codex_fallback_snapshot(now)
        if snapshot is None:
            return []
        buckets = []
        limit_id = sanitize_plain(snapshot.get("limit_id") or "codex") or "codex"
        name = sanitize_plain(snapshot.get("limit_name") or "")
        for slot in ("primary", "secondary"):
            window = snapshot.get(slot)
            if not isinstance(window, dict):
                continue
            percent = _number(window.get("used_percent"))
            if percent is None:
                continue
            buckets.append(_codex_bucket(
                limit_id, slot, name, percent,
                window.get("window_minutes") or 0, window.get("resets_at"),
            ))
        return buckets


    def collect_codex(now, deadline_seconds):
        """(buckets, meta): live RPC first, rollout tail as the fallback, and
        an honest ([], None) when there is no codex on this machine at all."""
        raw, usage = codex_rpc(deadline_seconds)
        if raw is None:
            snapshot = codex_fallback_snapshot(now)
            buckets = codex_fallback_buckets(now, snapshot)
            if not buckets:
                return [], None
            return buckets, {
                "source": "rollout",
                "stale_since": now,
                "plan": sanitize_plain((snapshot or {}).get("plan_type") or "") or None,
                "credits": codex_credits_meta((snapshot or {}).get("credits"), None, buckets),
            }
        limits = raw.get("rateLimits") or {}
        summary = (usage or {}).get("summary") if isinstance(usage, dict) else None
        buckets = normalize_codex(raw)
        ordinary = raw.get("ordinaryUsageAllowed")
        meta = {
            "source": "rpc",
            "plan": sanitize_plain(limits.get("planType") or "") or None,
            "spend_control_reached": bool(limits.get("spendControlReached")),
            "reset_credits": ((raw.get("rateLimitResetCredits") or {}).get("availableCount")),
            "ordinary_usage_allowed": ordinary if isinstance(ordinary, bool) else None,
            "limit_reached": sanitize_plain(limits.get("rateLimitReachedType") or "") or None,
            "credits": codex_credits_meta(limits.get("credits"), ordinary, buckets),
            "summary": {
                key: summary.get(key)
                for key in ("lifetimeTokens", "peakDailyTokens", "currentStreakDays")
            } if isinstance(summary, dict) else None,
        }
        return buckets, meta


    def bucket_level(bucket, policy, now):
        """Mirror of HolyClaudeUsageEvaluator (also mirrored in the guard).
        Percent and provider severity only: never a projected time-to-cap."""
        percent = bucket.get("percent")
        if not isinstance(percent, (int, float)):
            return "normal"
        if percent >= 100:
            return "capped"
        if percent >= policy["critical_percent"]:
            return "critical"
        if percent >= policy["restrain_percent"]:
            return "restrain"
        if percent >= policy["warn_percent"]:
            return "warn"
        severity = (bucket.get("severity") or "").lower()
        if severity and severity != "normal":
            return "warn"
        return "normal"


    def short_label(key):
        if key == "session":
            return "5h"
        if key == "weekly_all":
            return "wk"
        if key.startswith("weekly_scoped:"):
            label = key.split(":", 1)[1]
        else:
            label = key
        # The scoped-model name arrives from the API response and ends up
        # inside a tmux option that the status format expands with #{E:...},
        # where #(...) runs a command. Only this app's own style directives
        # may carry tmux syntax: strip everything outside a plain alphabet,
        # bounded like the status line's model label (48).
        label = re.sub(r"[^A-Za-z0-9 ._+-]", "", label)[:48]
        return label or "?"


    def credits_chip(credits):
        """`credits 58,242` dim while the plan pays; a yellow
        `on credits 58,242` chip once it does not. When a provider
        gates credit fallback behind a setting that is currently off, tag it
        `(off)` so a funded balance never implies automatic spillover."""
        if not isinstance(credits, dict) or not credits.get("has"):
            return None
        if credits.get("unlimited"):
            amount = "unlimited"
        else:
            balance = credits.get("balance")
            if not isinstance(balance, (int, float)):
                return None
            amount = "{:,}".format(int(balance))
        if credits.get("on_credits"):
            return "#[fg=black,bg=yellow,bold] on credits %s #[default]" % amount
        if credits.get("overage_enabled") is False:
            return "#[dim]credits %s (off)#[nodim]" % amount
        return "#[dim]credits %s#[nodim]" % amount


    def compose_segment(buckets, policy, now, stale_seconds=None, wrap_up=False, codex_resets=None,
                        codex_credits=None, gemini=None, compact=False):
        """The green-bar segment, one ⌁-prefixed group per vendor. Styled for
        tmux's stock black-on-green bar: calm windows stay plain, a warn
        window becomes a yellow chip, critical/capped a red one. The identical
        value in every session marks it as machine-global, not this session's."""
        def chips_for(group):
            chips = []
            omitted = 0
            if compact and len(group) > 1:
                omitted = len(group) - 1
                group = sorted(group, key=lambda b: _number(b.get("percent")) or 0, reverse=True)[:1]
            for bucket in group:
                percent = _number(bucket.get("percent"))
                if percent is None:
                    continue
                # tmux strftimes the fully expanded status line, so a literal
                # percent sign must arrive doubled or it is eaten as a (bad)
                # conversion. The sanitized label alphabet excludes %.
                short = sanitize_plain(bucket.get("short") or short_label(bucket.get("key") or "?"))
                if compact:
                    short = short if len(short) <= 4 else short[:3] + "~"
                text = ("%s%d%%%%" if compact else "%s %d%%%%") % (short, int(round(percent)))
                if omitted:
                    text += "+%d" % omitted
                level = bucket_level(bucket, policy, now)
                if level in ("critical", "capped"):
                    chips.append("#[fg=white,bg=red,bold] %s #[default]" % text)
                elif level in ("warn", "restrain"):
                    chips.append("#[fg=black,bg=yellow,bold] %s #[default]" % text)
                else:
                    chips.append(text)
            return chips
        parts = []
        prefix = "" if compact else "⌁ "
        claude_chips = chips_for([b for b in buckets if provider_for(b) == "claude"])
        if claude_chips:
            group = "#[dim]" + prefix + "claude#[nodim] " + " · ".join(claude_chips)
            if isinstance(stale_seconds, (int, float)) and stale_seconds > 0:
                group += " #[dim](stale %dm)#[nodim]" % max(1, int(stale_seconds / 60))
            parts.append(group)
        codex_chips = chips_for([b for b in buckets if provider_for(b) == "codex" and b.get("bar", True)])
        if codex_chips:
            group = "#[dim]" + prefix + "codex#[nodim] " + " · ".join(codex_chips)
            chip = credits_chip(codex_credits)
            if chip:
                if compact:
                    chip = chip.replace("credits ", "cr ")
                group += " " + chip
            # The reset-credit counter: how many free window refills are
            # banked. Rendered whenever the RPC reports a number, so a spent
            # last credit shows ↻0 rather than silently vanishing.
            if isinstance(codex_resets, (int, float)) and not isinstance(codex_resets, bool):
                group += " #[dim]↻%d#[nodim]" % int(codex_resets)
            parts.append(group)
        if gemini is not None:
            status = gemini.get("status")
            gemini_chips = []
            if status == "current":
                for bucket in gemini.get("buckets") or []:
                    if bucket.get("status") == "current":
                        gemini_chips.extend(chips_for([bucket]))
                    else:
                        label = sanitize_plain(bucket.get("short"))[:16] or "pool"
                        state = {"disabled": "disabled", "stale": "stale", "unit_unknown": "unit?"}.get(
                            bucket.get("status"), "unavailable")
                        gemini_chips.append(label + " " + state)
            if compact and len(gemini_chips) > 1:
                # Name the actual most-used pool, never aggregate unlike pools.
                ordered = sorted(gemini.get("buckets") or [],
                                 key=lambda b: _number(b.get("percent")) or 0, reverse=True)
                if ordered and ordered[0].get("status") == "current":
                    gemini_chips = chips_for(ordered)
            text = " · ".join(gemini_chips) or {
                "signed_out": "signed out", "stale": "stale", "unsupported": "unsupported",
            }.get(status, "unavailable")
            group = "#[dim]" + prefix + "gemini#[nodim] " + text
            if status == "current":
                chip = credits_chip(gemini.get("credits"))
                if chip:
                    if compact:
                        chip = chip.replace("credits ", "cr ")
                    group += " " + chip
            parts.append(group)
        if not parts:
            return ""
        segment = (" " if compact else "  ").join(parts)
        if wrap_up:
            segment = "#[fg=white,bg=red,bold] ⏸ WRAP UP #[default] " + segment
        return segment


    def tmux_binary():
        override = os.environ.get("HOLY_TMUX_BIN")
        candidates = [override] if override else []
        candidates += ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"]
        for candidate in candidates:
            if candidate and os.access(candidate, os.X_OK):
                return candidate
        from shutil import which
        return which("tmux")


    def publish_tmux(root, snapshot, policy, now, deadline_seconds):
        tmux = tmux_binary()
        if not tmux:
            return
        stale_since = snapshot.get("stale_since")
        stale_seconds = (now - stale_since) if isinstance(stale_since, (int, float)) else None
        wrap = read_wrap_up(root, snapshot, now)
        def segment(compact):
            return compose_segment(
                snapshot.get("buckets") or [], policy, now,
                stale_seconds=stale_seconds, wrap_up=wrap,
                codex_resets=(snapshot.get("codex") or {}).get("reset_credits"),
                codex_credits=(snapshot.get("codex") or {}).get("credits"),
                gemini=snapshot.get("gemini"), compact=compact,
            )
        full, compact = segment(False), segment(True)
        def columns(text):
            return len(re.sub(r"#\[[^]]*\]", "", text).replace("%%", "%"))
        # Clock + separators + eight columns reserved for window navigation.
        values = {"@holy_usage_v1": full, "@holy_usage_compact_v1": compact,
                  "@holy_usage_full_width_v1": str(columns(full) + 26),
                  "@holy_usage_compact_width_v1": str(columns(compact) + 16)}
        # At widths too small for honest labeled numbers, retain all provider
        # names and explicitly elide detail instead of clipping off Gemini.
        values["@holy_usage_tiny_v1"] = " ".join(
            name + "…" for name in ("claude", "codex", "gemini") if name in full)
        socket = os.environ.get("HOLY_TMUX_SOCKET", "holy")
        try:
            commands = []
            for name, value in values.items():
                if commands:
                    commands.append(";")
                commands += ["set-option", "-g", name, value]
            subprocess.run(
                [tmux, "-L", socket] + commands,
                capture_output=True,
                timeout=deadline_seconds,
                check=False,
            )
        except (OSError, subprocess.TimeoutExpired):
            pass


    def read_wrap_up(root, snapshot, now):
        try:
            with open(os.path.join(root, "wrap-up-requested.json"), "r", encoding="utf-8") as handle:
                request = json.load(handle)
        except (OSError, ValueError):
            return False
        expires = request.get("expires_at")
        if not isinstance(expires, (int, float)) or expires <= now:
            return False
        wanted = request.get("account_email")
        current = (snapshot.get("account") or {}).get("email")
        if wanted and current and wanted != current:
            return False
        return True


    def prune_session_files(root, now):
        sessions_dir = os.path.join(root, "sessions")
        try:
            names = os.listdir(sessions_dir)
        except OSError:
            return
        for name in names:
            path = os.path.join(sessions_dir, name)
            try:
                if now - os.path.getmtime(path) > SESSION_WINDOW_SECONDS:
                    os.remove(path)
            except OSError:
                pass


    def write_atomic(path, data):
        tmp = path + ".tmp.%d" % os.getpid()
        with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as handle:
            handle.write(data)
        os.replace(tmp, path)


    def main():
        started = time.time()
        now = int(started)
        root = usage_dir()
        if "--antigravity-statusline" in sys.argv:
            return capture_gemini_status(root, now)
        accounts_dir = os.path.join(root, "accounts")
        os.makedirs(accounts_dir, mode=0o700, exist_ok=True)
        latest_path = os.path.join(root, "latest.json")
        policy = load_policy(root)
        deadline = policy["poll_seconds"]

        try:
            with open(latest_path, "r", encoding="utf-8") as handle:
                previous = json.load(handle)
        except (OSError, ValueError):
            previous = None
        account = read_account()
        # A previous snapshot describes whichever account was signed in when
        # it was taken. Once the keychain moves (/login), its numbers are
        # someone else's headroom: neither the backoff nor the stale
        # carry-forward may serve them.
        previous_email = ((previous or {}).get("account") or {}).get("email")
        account_changed = bool(
            previous_email and account.get("email") and previous_email != account.get("email")
        )
        # A 429 from the endpoint set a backoff; honor it by serving the last
        # snapshot instead of knocking again. --force (the app's manual
        # Refresh) and an account change break through.
        force = "--force" in sys.argv
        backoff = (previous or {}).get("backoff_until")
        if (
            isinstance(backoff, (int, float))
            and backoff > now
            and not force
            and not account_changed
        ):
            previous["gemini"] = collect_gemini(root, now, max(14.0, deadline * 0.5), force=force)
            write_atomic(latest_path, json.dumps(previous, indent=1) + "\n")
            publish_tmux(root, previous, policy, now, deadline * KEYCHAIN_SHARE_OF_DEADLINE)
            if "--print" in sys.argv:
                sys.stdout.write(json.dumps(previous, indent=1) + "\n")
            return 1

        snapshot = {
            "schema": SCHEMA,
            "fetched_at": now,
            "account": account,
            "buckets": [],
            "extra_usage": None,
            "error": None,
            "gemini": {"source": "antigravity-statusline", "status": "unavailable", "buckets": []},
        }

        codex_holder = [([], None)]
        gemini_holder = [snapshot["gemini"]]

        def run_codex():
            codex_holder[0] = collect_codex(now, max(5.0, deadline * KEYCHAIN_SHARE_OF_DEADLINE))

        def run_gemini():
            gemini_holder[0] = collect_gemini(root, now, max(14.0, deadline * 0.5), force=force)

        codex_thread = threading.Thread(target=run_codex, daemon=True)
        gemini_thread = threading.Thread(target=run_gemini, daemon=True)
        codex_thread.start()
        gemini_thread.start()

        token, meta = read_keychain_token(deadline * KEYCHAIN_SHARE_OF_DEADLINE)
        if token is None:
            snapshot["error"] = meta
        else:
            snapshot["account"].update(meta)
            remaining = max(deadline - (time.time() - started), deadline * KEYCHAIN_SHARE_OF_DEADLINE)
            raw, error = fetch_usage(token, remaining)
            if error:
                snapshot["error"] = error
            else:
                buckets, extra = normalize(raw)
                snapshot["buckets"] = buckets
                snapshot["extra_usage"] = extra

        codex_thread.join(timeout=max(5.5, deadline * KEYCHAIN_SHARE_OF_DEADLINE + 0.5))
        gemini_thread.join(timeout=max(14.5, deadline * 0.5 + 0.5))
        snapshot["gemini"] = gemini_holder[0]

        # Codex rides the same snapshot but is a different vendor: its fetch
        # is independent of the Anthropic account and of Claude's errors.
        codex_buckets, codex_meta = codex_holder[0]
        if codex_buckets:
            snapshot["buckets"] = [
                b for b in snapshot["buckets"] if provider_for(b) == "claude"
            ] + codex_buckets
        if codex_meta is not None:
            snapshot["codex"] = codex_meta

        if snapshot["error"] is None:
            email = account.get("email")
            if email:
                safe = "".join(c if c.isalnum() or c in "@._-" else "_" for c in email)
                write_atomic(os.path.join(accounts_dir, safe + ".json"), json.dumps(snapshot, indent=1) + "\n")
        else:
            # Keep the last good buckets visible, marked stale, so a transient
            # network failure does not blank the meter or silence the guard.
            if previous and not account_changed and (previous.get("error") is None or previous.get("stale_since")):
                # Carry the Claude buckets forward but keep this run's fresh
                # codex readings: the vendors fail independently.
                fresh_codex = [
                    b for b in snapshot["buckets"] if (b.get("key") or "").startswith("codex:")
                ]
                carried = [
                    b for b in previous.get("buckets", [])
                    if provider_for(b) == "claude"
                ]
                snapshot["buckets"] = carried + fresh_codex
                snapshot["extra_usage"] = previous.get("extra_usage")
                snapshot["stale_since"] = previous.get("stale_since") or previous.get("fetched_at")
            if "429" in (snapshot["error"] or ""):
                # The endpoint judged the current cadence too hot. Five quiet
                # poll periods drops the offered rate well under the one that
                # tripped it while the guard stays within minutes of fresh.
                snapshot["backoff_until"] = now + policy["poll_seconds"] * 5

        write_atomic(latest_path, json.dumps(snapshot, indent=1) + "\n")
        prune_session_files(root, now)
        publish_tmux(root, snapshot, policy, now, deadline * KEYCHAIN_SHARE_OF_DEADLINE)
        if "--print" in sys.argv:
            sys.stdout.write(json.dumps(snapshot, indent=1) + "\n")
        return 0 if snapshot["error"] is None else 1


    if __name__ == "__main__":
        sys.exit(main())
    """#
    .replacingOccurrences(of: "__WARN_PERCENT__", with: String(Int(HolyClaudeUsagePolicy.default.warnPercent)))
    .replacingOccurrences(of: "__RESTRAIN_PERCENT__", with: String(Int(HolyClaudeUsagePolicy.default.restrainPercent)))
    .replacingOccurrences(of: "__CRITICAL_PERCENT__", with: String(Int(HolyClaudeUsagePolicy.default.criticalPercent)))
    .replacingOccurrences(of: "__LEAD_MINUTES__", with: String(Int(HolyClaudeUsagePolicy.default.leadMinutes)))
    .replacingOccurrences(of: "__POLL_SECONDS__", with: String(Int(HolyClaudeUsagePolicy.default.pollSeconds)))

    /// The hook. Runs on PreToolUse (every tool) and UserPromptSubmit, reads
    /// the probe snapshot plus the session's own status-line reading, and
    /// injects a wrap-up instruction when a window is near its cap. At the
    /// critical level it also denies new subagent spawns so they cannot die
    /// mid-work. It never blocks by exit code; every decision is JSON.
    static let guardScript = #"""
    #!/usr/bin/python3
    # Generated by Holy Ghostty. Owner: com.holyghostty.claude-usage.v1
    #
    # Claude Code hook (PreToolUse, UserPromptSubmit). Reads Holy's usage snapshot
    # and this session's own rate-limit reading, mirrors HolyClaudeUsageEvaluator
    # exactly, and tells the session to wrap up before a cap kills its work.
    # Output is always JSON on stdout with exit 0; the hook never reads prompts,
    # tool inputs, or anything beyond session_id, tool_name, and the event name.
    import json
    import os
    import subprocess
    import sys
    import time

    SESSION_WINDOW_SECONDS = 5 * 60 * 60
    WEEKLY_WINDOW_SECONDS = 7 * 24 * 60 * 60
    DEFAULT_POLICY = {
        "warn_percent": __WARN_PERCENT__,
        "restrain_percent": __RESTRAIN_PERCENT__,
        "critical_percent": __CRITICAL_PERCENT__,
        "lead_minutes": __LEAD_MINUTES__,
        "poll_seconds": __POLL_SECONDS__,
    }
    SPAWN_TOOLS = {"Agent", "Task", "Workflow"}
    LEVELS = ["normal", "warn", "restrain", "critical", "capped"]


    def usage_dir():
        override = os.environ.get("HOLY_USAGE_DIR")
        if override:
            return override
        return os.path.join(
            os.path.expanduser("~/Library/Application Support/Holy Ghostty"), "usage"
        )


    def read_json(path):
        try:
            with open(path, "r", encoding="utf-8") as handle:
                return json.load(handle)
        except (OSError, ValueError):
            return None


    def load_policy(root):
        policy = dict(DEFAULT_POLICY)
        stored = read_json(os.path.join(root, "policy.json")) or {}
        for key in policy:
            value = stored.get(key)
            if isinstance(value, (int, float)) and not isinstance(value, bool) and value > 0:
                policy[key] = float(value)
        if policy["restrain_percent"] < policy["warn_percent"]:
            policy["restrain_percent"] = policy["warn_percent"]
        if policy["critical_percent"] < policy["restrain_percent"]:
            policy["critical_percent"] = policy["restrain_percent"]
        return policy


    def fmt_percent(value):
        return "%d%%" % int(round(value))


    def fmt_clock(stamp):
        if not isinstance(stamp, (int, float)):
            return "unknown"
        return time.strftime("%a %-I:%M%p", time.localtime(stamp)).replace("AM", "am").replace("PM", "pm")


    def level_for(bucket, policy, now):
        """Mirror of HolyClaudeUsageEvaluator.level(for:policy:now:).
        Percent and provider severity only: never a projected time-to-cap,
        because a usage percentage says nothing about how long it lasts."""
        percent = bucket.get("percent")
        if not isinstance(percent, (int, float)):
            return None
        label = bucket.get("label") or bucket.get("key")
        if percent >= 100:
            return "capped", "%s is at %s" % (label, fmt_percent(percent))
        if percent >= policy["critical_percent"]:
            return "critical", "%s at %s" % (label, fmt_percent(percent))
        if percent >= policy["restrain_percent"]:
            return "restrain", "%s at %s" % (label, fmt_percent(percent))
        if percent >= policy["warn_percent"]:
            return "warn", "%s at %s" % (label, fmt_percent(percent))
        severity = (bucket.get("severity") or "").lower()
        if severity and severity != "normal":
            return "warn", "%s reported severity %s at %s" % (label, severity, fmt_percent(percent))
        return "normal", "%s at %s" % (label, fmt_percent(percent))


    def assess(buckets, policy, now):
        worst = None
        for bucket in buckets:
            verdict = level_for(bucket, policy, now)
            if verdict is None:
                continue
            level, reason = verdict
            rank = LEVELS.index(level)
            if worst is None or rank > worst[0] or (
                rank == worst[0] and (bucket.get("percent") or 0) > (worst[1].get("percent") or 0)
            ):
                worst = (rank, bucket, reason)
        if worst is None:
            return "normal", None, None
        return LEVELS[worst[0]], worst[1], worst[2]


    def session_buckets(root, session_id, now):
        if not session_id:
            return []
        reading = read_json(os.path.join(root, "sessions", session_id + ".json"))
        if not isinstance(reading, dict):
            return []
        buckets = []
        for key, bucket_key, label, window in (
            ("five_hour", "session", "Session (5h)", SESSION_WINDOW_SECONDS),
            ("seven_day", "weekly_all", "Week (all models)", WEEKLY_WINDOW_SECONDS),
        ):
            entry = reading.get(key)
            if not isinstance(entry, dict):
                continue
            percent = entry.get("percent")
            resets_at = entry.get("resets_at")
            if not isinstance(percent, (int, float)):
                continue
            if isinstance(resets_at, (int, float)) and resets_at <= now:
                continue
            buckets.append(
                {
                    "key": bucket_key,
                    "label": label,
                    "percent": float(percent),
                    "resets_at": resets_at,
                    "window_seconds": window,
                    "source": "session",
                }
            )
        return buckets


    def merged_buckets(latest, own, now):
        """This session's own 5h/weekly reading outranks the machine-wide one:
        it comes from this session's API responses, so it is right even when
        the keychain has moved to another account."""
        own_keys = {b["key"] for b in own}
        merged = list(own)
        for bucket in (latest or {}).get("buckets") or []:
            key = bucket.get("key") or ""
            if key in own_keys:
                continue
            if key not in ("session", "weekly_all") and not key.startswith("weekly_scoped:"):
                # Only named Claude windows can drive this guard. Gemini,
                # Codex and future providers must never restrain Claude.
                continue
            resets_at = bucket.get("resets_at")
            if isinstance(resets_at, (int, float)) and resets_at <= now:
                # The window this number described has reset since the probe
                # last ran (Holy closed, machine asleep): it is nobody's
                # headroom now, and the refresh requested above replaces it.
                continue
            copy = dict(bucket)
            copy["source"] = "machine"
            merged.append(copy)
        return merged


    def current_account_email():
        """The account the keychain token belongs to, as Claude records it."""
        config = read_json(os.path.expanduser("~/.claude.json"))
        if not isinstance(config, dict):
            return None
        return (config.get("oauthAccount") or {}).get("emailAddress")


    def maybe_refresh(root, latest, policy, now, force=False):
        """If Holy is not polling (snapshot stale), run the probe in the
        background so the next tool call sees fresh numbers. Rate-limited by a
        stamp file so a burst of tool calls spawns one probe. `force` skips
        the freshness check and breaks the probe through a 429 backoff."""
        fetched = (latest or {}).get("fetched_at")
        poll = policy["poll_seconds"]
        if not force and isinstance(fetched, (int, float)) and now - fetched <= poll * 2:
            return
        stamp = os.path.join(root, "refresh-requested")
        try:
            if now - os.path.getmtime(stamp) <= poll:
                return
        except OSError:
            pass
        probe = os.path.join(os.path.dirname(os.path.abspath(__file__)), "claude-usage-probe.py")
        if not os.access(probe, os.X_OK):
            return
        try:
            with open(stamp, "w", encoding="utf-8") as handle:
                handle.write(str(now))
            subprocess.Popen(
                [probe] + (["--force"] if force else []),
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
                env=dict(os.environ, HOLY_USAGE_DIR=root),
            )
        except OSError:
            pass


    def wrap_up_request(root, current_email, now):
        request = read_json(os.path.join(root, "wrap-up-requested.json"))
        if not isinstance(request, dict):
            return None
        expires = request.get("expires_at")
        if not isinstance(expires, (int, float)) or expires <= now:
            return None
        wanted = request.get("account_email")
        # The request was about one account; once the keychain moves on, the
        # sessions that follow it are on fresh headroom and must not be paused.
        if wanted and current_email and wanted != current_email:
            return None
        return request


    def describe(buckets):
        parts = []
        for bucket in buckets:
            percent = bucket.get("percent")
            if not isinstance(percent, (int, float)):
                continue
            text = "%s %s" % (bucket.get("label") or bucket.get("key"), fmt_percent(percent))
            resets = bucket.get("resets_at")
            if isinstance(resets, (int, float)):
                text += " (resets %s)" % fmt_clock(resets)
            parts.append(text)
        return "; ".join(parts) if parts else "no usage numbers available"


    def message(level, reason, buckets, account_email, now, wrap_up):
        account = account_email or "unknown account"
        summary = describe(buckets)
        if wrap_up:
            head = "HOLY USAGE GUARD — the user asked every session to pause now (%s)." % (wrap_up.get("reason") or "usage")
        elif level == "capped":
            head = "HOLY USAGE GUARD — Claude usage cap REACHED: %s." % reason
        elif level == "critical":
            head = "HOLY USAGE GUARD — wrap up NOW, Claude usage cap imminent: %s." % reason
        elif level == "restrain":
            head = "HOLY USAGE GUARD — no new subagents, Claude usage high: %s." % reason
        else:
            head = "HOLY USAGE NOTICE — Claude usage: %s." % reason
        if level in ("critical", "capped") or wrap_up:
            body = (
                " Account %s: %s. Wrap up NOW. Immediately: (1) finish or abort the current step at a safe point;"
                " (2) commit or write all state to disk; (3) reply with a short note that begins 'PAUSED (usage cap):'"
                " listing what is done, what is in flight, and the exact next step to resume;"
                " (4) end your turn and do nothing further until the user says to continue."
                " New subagent spawns are denied while this stands. The user will log in under a different"
                " Fable account with lower usage and tell you to resume."
            ) % (account, summary)
        elif level == "restrain":
            body = (
                " Account %s: %s. Keep the work in hand moving, but start no new subagents, workflows, or long"
                " tasks: spawns are denied while this stands. Prefer small steps that leave state committed."
                " Mention the limit to the user in your next reply; whether to switch accounts is their call."
            ) % (account, summary)
        else:
            body = (
                " Account %s: %s. This is information, not an instruction: keep working exactly as you were."
                " Mention the limit to the user in your next reply so they can plan an account switch;"
                " do not slow down, skip work, or pause on your own."
            ) % (account, summary)
        return head + body


    def should_announce(root, account_email, level, bucket, now):
        """warn/restrain: once per level per account, shared by every session,
        until the window that raised it resets; a higher level announces anew.
        critical/capped: every call, because the instruction is to stop."""
        if level in ("critical", "capped"):
            return True
        state_dir = os.path.join(root, "guard-state")
        os.makedirs(state_dir, mode=0o700, exist_ok=True)
        path = os.path.join(state_dir, "announced.json")
        state = read_json(path) or {}
        until = state.get("until")
        if (
            state.get("account") == account_email
            and state.get("level") in LEVELS
            and LEVELS.index(state["level"]) >= LEVELS.index(level)
            and (not isinstance(until, (int, float)) or now < until)
        ):
            return False
        try:
            with open(path, "w", encoding="utf-8") as handle:
                json.dump({
                    "account": account_email,
                    "level": level,
                    "until": (bucket or {}).get("resets_at"),
                    "announced_at": now,
                }, handle)
        except OSError:
            pass
        return True


    def emit(payload):
        sys.stdout.write(json.dumps(payload))
        sys.stdout.write("\n")


    def main():
        try:
            hook_input = json.load(sys.stdin)
        except ValueError:
            hook_input = {}
        if not isinstance(hook_input, dict):
            hook_input = {}
        event = hook_input.get("hook_event_name") or ""
        session_id = str(hook_input.get("session_id") or "")
        session_id = "".join(c for c in session_id if c.isalnum() or c in "-_")
        tool_name = str(hook_input.get("tool_name") or "")
        now = time.time()
        root = usage_dir()
        if not os.path.isdir(root):
            return 0

        policy = load_policy(root)
        latest = read_json(os.path.join(root, "latest.json"))
        current_email = current_account_email()
        latest_email = ((latest or {}).get("account") or {}).get("email")
        if current_email and latest_email and current_email != latest_email:
            # The keychain moved to another account since the last probe: its
            # numbers describe someone else's headroom. Drop them, ask for a
            # fresh read, and judge by this session's own windows meanwhile.
            latest = None
            maybe_refresh(root, None, policy, now, force=True)
        else:
            maybe_refresh(root, latest, policy, now)
        account_email = current_email or latest_email
        own = session_buckets(root, session_id, now)
        buckets = merged_buckets(latest, own, now)
        level, bucket, reason = assess(buckets, policy, now)
        wrap_up = wrap_up_request(root, account_email, now)
        if wrap_up and LEVELS.index(level) < LEVELS.index("critical"):
            level = "critical"
            reason = wrap_up.get("reason") or "user requested pause"

        if level == "normal":
            return 0

        text = message(level, reason, buckets, account_email, now, wrap_up)
        output = {"hookEventName": event or "PreToolUse"}
        if event == "PreToolUse" and level in ("restrain", "critical", "capped") and tool_name in SPAWN_TOOLS:
            output["permissionDecision"] = "deny"
            if level == "restrain":
                output["permissionDecisionReason"] = (
                    "Holy usage guard: %s. No new subagents from here; keep the work in hand moving"
                    " in this session and tell the user about the limit." % reason
                )
            else:
                output["permissionDecisionReason"] = (
                    "Holy usage guard: %s. Subagent spawns are denied so they do not die mid-work. "
                    "Wrap up and pause with a 'PAUSED (usage cap):' note." % reason
                )
            output["additionalContext"] = text
        elif should_announce(root, account_email, level, bucket, now):
            output["additionalContext"] = text
        else:
            return 0
        emit({"hookSpecificOutput": output})
        return 0


    if __name__ == "__main__":
        try:
            sys.exit(main())
        except Exception:
            # A guard that crashes must never take a tool call down with it.
            sys.exit(0)
    """#
    .replacingOccurrences(of: "__WARN_PERCENT__", with: String(Int(HolyClaudeUsagePolicy.default.warnPercent)))
    .replacingOccurrences(of: "__RESTRAIN_PERCENT__", with: String(Int(HolyClaudeUsagePolicy.default.restrainPercent)))
    .replacingOccurrences(of: "__CRITICAL_PERCENT__", with: String(Int(HolyClaudeUsagePolicy.default.criticalPercent)))
    .replacingOccurrences(of: "__LEAD_MINUTES__", with: String(Int(HolyClaudeUsagePolicy.default.leadMinutes)))
    .replacingOccurrences(of: "__POLL_SECONDS__", with: String(Int(HolyClaudeUsagePolicy.default.pollSeconds)))

    // MARK: - Settings plumbing

    private static func writeHelper(_ contents: String, to url: URL, fileManager: FileManager) throws {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
    }

    private static func loadSettings(at url: URL, fileManager: FileManager) throws -> [String: Any] {
        guard fileManager.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        guard !data.isEmpty else { return [:] }
        guard let dictionary = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        return dictionary
    }

    private static func writeSettings(_ settings: [String: Any], to settingsURL: URL, fileManager: FileManager) throws {
        var writeURL = settingsURL
        if let destination = try? fileManager.destinationOfSymbolicLink(atPath: settingsURL.path) {
            writeURL = URL(fileURLWithPath: destination, relativeTo: settingsURL.deletingLastPathComponent())
                .standardizedFileURL
        }
        let existingPermissions = try? fileManager.attributesOfItem(atPath: writeURL.path)[.posixPermissions]
        try fileManager.createDirectory(at: writeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys])
            + Data("\n".utf8)
        try data.write(to: writeURL, options: .atomic)
        if let existingPermissions {
            try fileManager.setAttributes([.posixPermissions: existingPermissions], ofItemAtPath: writeURL.path)
        }
    }

    private static func ownedHandlers(
        in settings: [String: Any],
        event: String,
        paths: HolyClaudeUsageBridgePaths
    ) throws -> [[String: Any]] {
        guard let hooksValue = settings["hooks"] else { return [] }
        guard let hooks = hooksValue as? [String: Any] else { throw CocoaError(.propertyListReadCorrupt) }
        guard let groupsValue = hooks[event] else { return [] }
        guard let groups = groupsValue as? [[String: Any]] else { throw CocoaError(.propertyListReadCorrupt) }
        var owned: [[String: Any]] = []
        for group in groups {
            guard let handlers = group["hooks"] as? [[String: Any]] else { throw CocoaError(.propertyListReadCorrupt) }
            owned.append(contentsOf: handlers.filter { isOwnedHandler($0, paths: paths) })
        }
        return owned
    }

    /// Returns true when an owned handler was present before the call.
    @discardableResult
    private static func replaceOwnedHooks(
        in settings: inout [String: Any],
        event: String,
        paths: HolyClaudeUsageBridgePaths,
        replacement: [String: Any]?
    ) throws -> Bool {
        var hooks: [String: Any]
        if let hooksValue = settings["hooks"] {
            guard let existing = hooksValue as? [String: Any] else { throw CocoaError(.propertyListReadCorrupt) }
            hooks = existing
        } else {
            hooks = [:]
        }
        var retainedGroups: [[String: Any]] = []
        var removedOwned = false
        if let groupsValue = hooks[event] {
            guard let groups = groupsValue as? [[String: Any]] else { throw CocoaError(.propertyListReadCorrupt) }
            for group in groups {
                guard let handlers = group["hooks"] as? [[String: Any]] else {
                    throw CocoaError(.propertyListReadCorrupt)
                }
                let retained = handlers.filter { !isOwnedHandler($0, paths: paths) }
                if retained.count != handlers.count { removedOwned = true }
                guard !retained.isEmpty else { continue }
                var retainedGroup = group
                retainedGroup["hooks"] = retained
                retainedGroups.append(retainedGroup)
            }
        }
        if let replacement {
            retainedGroups.append(replacement)
        }
        if retainedGroups.isEmpty {
            hooks.removeValue(forKey: event)
        } else {
            hooks[event] = retainedGroups
        }
        if hooks.isEmpty {
            settings.removeValue(forKey: "hooks")
        } else {
            settings["hooks"] = hooks
        }
        return removedOwned
    }

    private static func isOwnedHandler(_ handler: [String: Any], paths: HolyClaudeUsageBridgePaths) -> Bool {
        guard let command = handler["command"] as? String else { return false }
        let candidates = [paths.guardURL.path, shellQuote(paths.guardURL.path)]
        if candidates.contains(command) { return true }
        // A helper from another bundle id (debug vs release) is still Holy's.
        return command.hasSuffix("claude-usage-guard.py'") || command.hasSuffix("claude-usage-guard.py")
    }

    static func shellQuote(_ value: String) -> String {
        "'\(value.replacingOccurrences(of: "'", with: "'\"'\"'"))'"
    }

    @discardableResult
    static func clearTmuxUsageSegment(
        socketName: String = HolySessionTmuxSpec.defaultSocketName
    ) -> Bool {
        let script = "unset TMUX TMUX_PANE TMUX_TMPDIR; "
            + "tmux -L \(shellQuote(socketName)) "
            + ["@holy_usage_v1", "@holy_usage_compact_v1", "@holy_usage_tiny_v1",
               "@holy_usage_full_width_v1", "@holy_usage_compact_width_v1"]
                .map { "set-option -gu \($0)" }.joined(separator: " \\; ")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", script]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            let deadline = Date().addingTimeInterval(5)
            while process.isRunning, Date() < deadline {
                Thread.sleep(forTimeInterval: 0.025)
            }
            guard !process.isRunning else {
                process.terminate()
                return false
            }
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }
}

extension Notification.Name {
    static let holyClaudeUsageBridgeDidChange = Notification.Name("holy.claudeUsage.bridgeDidChange")
}
