#!/usr/bin/env python3
"""Execute an Xcode test selection and retain launch-focus evidence."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import shlex
import shutil
import signal
import subprocess
import time
import uuid


def private_file(path):
    return open(path, "x", opener=lambda name, flags: os.open(name, flags, 0o600))


def test_home_environment(test_home, search_path):
    test_home.mkdir(mode=0o700)
    # Discover tooling before isolating HOME. Keep the command's directory,
    # not its symlink target, so PATH still contains an entry named agent-do.
    paths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    agent_do = shutil.which("agent-do", path=search_path)
    if agent_do is not None:
        directory = os.path.dirname(os.path.abspath(agent_do))
        paths = [directory] + [path for path in paths if path != directory]
    test_path = os.pathsep.join(paths)
    # Owned login profiles expose only the selected tooling directory and the
    # baseline PATH, without reading the user's startup files.
    for profile in (".zprofile", ".profile"):
        with private_file(test_home / profile) as stream:
            stream.write("export PATH=" + shlex.quote(test_path) + "\n")
    return {
        "HOME": str(test_home), "CFFIXED_USER_HOME": str(test_home), "ZDOTDIR": str(test_home),
        "XDG_CONFIG_HOME": str(test_home / ".config"), "XDG_CACHE_HOME": str(test_home / ".cache"),
        "XDG_STATE_HOME": str(test_home / ".local/state"), "AGENT_DO_HOME": str(test_home / ".agent-do"),
        "CODEX_HOME": str(test_home / ".codex"), "HOLY_CODEX_HOME": str(test_home / ".codex"),
        "CLAUDE_CONFIG_DIR": str(test_home / ".claude"),
        "PATH": test_path,
    }


def json_lines(path):
    return [json.loads(line) for line in path.read_text().splitlines() if line.strip()]


def frontmost():
    value = subprocess.check_output(
        ["/usr/bin/lsappinfo", "front"], text=True
    ).strip()
    if not value.startswith("ASN:") or value == "ASN:0x0-0x0:":
        raise RuntimeError(f"No observable frontmost application: {value!r}")
    return value


def clipboard(output, name):
    result = subprocess.run(
        ["/usr/bin/pbpaste"], capture_output=True, check=True, timeout=10,
    )
    digest = hashlib.sha256(result.stdout).hexdigest()
    # Hash the exact bytes. Never persist or print clipboard contents.
    with private_file(output / name) as receipt:
        json.dump({"sha256": digest}, receipt)
        receipt.write("\n")
    return digest


def signal_run(process, sig):
    try:
        os.killpg(process.pid, sig)
    except ProcessLookupError:
        pass


def stop_test_host(derived_data):
    # LaunchServices may parent the host outside xcodebuild's process group.
    # Match only this run's exact executable, never an installed app or a peer.
    executable = str(derived_data / "Build/Products/Debug/Holy Ghostty.app/Contents/MacOS/holy-ghostty")
    processes = subprocess.check_output(["/bin/ps", "-axo", "pid=,comm="], text=True)
    stopped = []
    for line in processes.splitlines():
        fields = line.strip().split(None, 1)
        if len(fields) == 2 and fields[1] == executable:
            pid = int(fields[0])
            try:
                os.kill(pid, signal.SIGTERM)
                stopped.append(pid)
            except ProcessLookupError:
                pass
    return stopped


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-root", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument("--output", required=True, type=Path, help="New evidence directory")
    parser.add_argument("--derived-data", type=Path)
    parser.add_argument("--preflight-only", action="store_true", help="Record the clipboard hash without starting Xcode")
    parser.add_argument("xcode_args", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    root = args.source_root.resolve()
    output = args.output.resolve()
    extra = args.xcode_args
    if extra[:1] == ["--"]:
        extra = extra[1:]
    if not args.preflight_only and not extra:
        parser.error("Provide an explicit -only-testing selection or an acceptance test plan")
    if not args.preflight_only and args.derived_data is None:
        parser.error("--derived-data is required for a test run")
    output.mkdir(parents=True, exist_ok=False, mode=0o700)
    try:
        clipboard_before = clipboard(output, "pasteboard-before.json")
    except (OSError, subprocess.SubprocessError) as error:
        receipt = {
            "passed": False, "phase": "preflight", "xcodebuild_started": False,
            "failed_command": "/usr/bin/pbpaste", "error_type": type(error).__name__,
            "command_exit_code": getattr(error, "returncode", None),
        }
        (output / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n")
        print(json.dumps(receipt, indent=2), flush=True)
        return 1
    if args.preflight_only:
        receipt = {
            "passed": True, "phase": "preflight", "xcodebuild_started": False,
            "pasteboard_before_sha256": clipboard_before,
        }
        (output / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n")
        print(json.dumps(receipt, indent=2), flush=True)
        return 0
    derived_data = args.derived_data.resolve()
    enumeration = "-enumerate-tests" in extra
    # Compile a read-only command-line observer, not an application. Its bytes
    # come from pbpaste and only their hash is emitted, alongside changeCount.
    with (output / "sampler-build.log").open("w") as build_log:
        subprocess.run([
            "/usr/bin/xcrun", "swiftc", str(root / "scripts/holy-pasteboard-sample.swift"),
            "-module-cache-path", str(output / "ModuleCache"),
            "-o", str(output / "pasteboard-sampler"),
        ], stdout=build_log, stderr=subprocess.STDOUT, check=True)
    audit_path = output / "test-host-pasteboard.jsonl"
    with private_file(audit_path):
        pass
    environment = os.environ.copy()
    environment["TEST_RUNNER_HOLY_TEST_PASTEBOARD_AUDIT_PATH"] = str(audit_path)
    environment["HOLY_TEST_PASTEBOARD_AUDIT_PATH"] = str(audit_path)
    state_directory = output / "state"
    state_directory.mkdir(mode=0o700)
    test_run_id = str(uuid.uuid4())
    with private_file(state_directory / ".holy-test-run") as marker:
        marker.write(test_run_id + "\n")
    for key, value in {"HOLY_TEST_STATE_DIRECTORY": str(state_directory), "HOLY_TEST_RUN_ID": test_run_id}.items():
        environment[key] = value
        environment["TEST_RUNNER_" + key] = value
    test_home = state_directory / "home"
    for key, value in test_home_environment(test_home, environment.get("PATH", "")).items():
        environment["TEST_RUNNER_" + key] = value
    baseline = frontmost()
    baseline_info = subprocess.check_output(
        ["/usr/bin/lsappinfo", "info", "-only", "name,bundleID", baseline], text=True
    ).strip()
    command = [
        "/usr/bin/xcodebuild", "test", "-project", str(root / "macos/Ghostty.xcodeproj"),
        "-scheme", "Ghostty", "-destination", "platform=macOS",
        "-parallel-testing-enabled", "NO",
        "-derivedDataPath", str(derived_data),
        "-resultBundlePath", str(output / "tests.xcresult"), *extra,
    ]
    (output / "command.json").write_text(json.dumps(command, indent=2) + "\n")
    samples = []
    started = time.monotonic()
    abort_reason = None
    aborted_at = None
    stopped_host_pids = []

    def sample():
        nonlocal abort_reason
        row = {"elapsed_seconds": round(time.monotonic() - started, 3), "timestamp_unix": time.time()}
        try:
            row["frontmost"] = frontmost()
            if row["frontmost"] != baseline and abort_reason is None:
                abort_reason = "frontmost_changed"
        except (subprocess.SubprocessError, RuntimeError) as error:
            row["observation_error"] = str(error)
            if abort_reason is None:
                abort_reason = "frontmost_unobservable"
        samples.append(row)
        sample_log.write(json.dumps(row) + "\n")
        sample_log.flush()

    with (output / "frontmost.jsonl").open("w") as sample_log, (output / "xcodebuild.log").open("w") as log, \
            private_file(output / "pasteboard-samples.jsonl") as pasteboard_log, \
            private_file(output / "pasteboard-sampler.stderr") as pasteboard_errors:
        sampler = subprocess.Popen([str(output / "pasteboard-sampler")],
                                   stdout=pasteboard_log, stderr=pasteboard_errors, start_new_session=True)
        sample()
        status = None
        sampler_status = None
        try:
            # Require a successful sample before launching the expensive run.
            deadline = time.monotonic() + 10
            while (output / "pasteboard-samples.jsonl").stat().st_size == 0:
                if sampler.poll() is not None or time.monotonic() >= deadline:
                    raise RuntimeError("Pasteboard observer did not produce its first sample")
                time.sleep(0.05)
            if abort_reason is None:
                with subprocess.Popen(command, cwd=root / "macos", env=environment,
                                      stdout=log, stderr=subprocess.STDOUT, start_new_session=True) as process:
                    next_sample = time.monotonic()
                    while process.poll() is None:
                        sample()
                        if sampler.poll() is not None and abort_reason is None:
                            abort_reason = "pasteboard_observer_exited"
                        if time.time() - (output / "pasteboard-samples.jsonl").stat().st_mtime > 10 and abort_reason is None:
                            abort_reason = "pasteboard_observer_stalled"
                        if abort_reason is not None:
                            if aborted_at is None:
                                aborted_at = time.monotonic()
                                signal_run(process, signal.SIGINT)
                                stopped_host_pids = stop_test_host(derived_data)
                                (output / "abort.json").write_text(json.dumps({
                                    "reason": abort_reason, "sample": samples[-1],
                                    "signal": "SIGINT", "test_host_pids_terminated": stopped_host_pids,
                                }, indent=2) + "\n")
                            elif time.monotonic() - aborted_at >= 10:
                                signal_run(process, signal.SIGKILL)
                            elif time.monotonic() - aborted_at >= 5:
                                signal_run(process, signal.SIGTERM)
                        next_sample += 0.2
                        time.sleep(max(0, next_sample - time.monotonic()))
                    status = process.returncode
            sample()
            clipboard_after = clipboard(output, "pasteboard-after.json")
            sample()
        finally:
            sampler_status = sampler.poll()
            if sampler_status is None:
                signal_run(sampler, signal.SIGTERM)
            try:
                sampler.wait(timeout=10)
            except subprocess.TimeoutExpired:
                signal_run(sampler, signal.SIGKILL)
                sampler.wait()
    summary_result = subprocess.run(
        ["/usr/bin/xcrun", "xcresulttool", "get", "test-results", "summary",
         "--path", str(output / "tests.xcresult")], capture_output=True, text=True,
    )
    (output / "test-summary.json").write_text(summary_result.stdout)
    (output / "test-summary.stderr").write_text(summary_result.stderr)
    summary = json.loads(summary_result.stdout) if summary_result.returncode == 0 else {}
    changes = [row for row in samples if row.get("frontmost", baseline) != baseline]
    clipboard_changed = clipboard_before != clipboard_after
    clipboard_samples = json_lines(output / "pasteboard-samples.jsonl")
    host_audit = json_lines(audit_path)
    host_writes = [row for row in host_audit if row.get("event") == "write_api" and row.get("phase") == "before"]
    audit_ready = any(row.get("event") == "audit_ready" for row in host_audit)
    audit_error = "HOLY_PASTEBOARD_AUDIT_ERROR" in (output / "xcodebuild.log").read_text(errors="replace")
    transitions = []
    for previous, current in zip(clipboard_samples, clipboard_samples[1:]):
        if (previous["change_count_after"], previous["sha256"]) != (current["change_count_after"], current["sha256"]):
            transitions.append({
                "previous": previous, "current": current,
                "host_write_apis_in_interval": [row for row in host_writes
                    if previous["started_unix"] <= row["timestamp_unix"] <= current["finished_unix"]],
            })
    (output / "pasteboard-transitions.json").write_text(json.dumps(transitions, indent=2) + "\n")
    attribution_ok = bool(clipboard_samples) and sampler_status is None and not audit_error
    if not enumeration:
        attribution_ok = attribution_ok and audit_ready
    tests_passed = summary.get("result") == "Passed" and summary.get("totalTestCount", 0) > 0
    passed = (status == 0 and (enumeration or tests_passed) and abort_reason is None
              and not clipboard_changed and not host_writes and attribution_ok)
    receipt = {
        "passed": passed, "xcodebuild_status": status, "initial_frontmost": baseline,
        "aborted": abort_reason is not None, "abort_reason": abort_reason,
        "test_host_pids_terminated": stopped_host_pids,
        "initial_frontmost_info": baseline_info, "sampling_interval_seconds": 0.2,
        "console_locked": "com.apple.loginwindow" in baseline_info,
        "phase": "enumeration" if enumeration else "executed_tests",
        "sample_count": len(samples), "changed_sample_count": len(changes),
        "first_changed_samples": changes[:10], "test_result": summary.get("result"),
        "total_tests": summary.get("totalTestCount"), "passed_tests": summary.get("passedTests"),
        "failed_tests": summary.get("failedTests"), "skipped_tests": summary.get("skippedTests"),
        "pasteboard_changed": clipboard_changed,
        "pasteboard_before_sha256": clipboard_before,
        "pasteboard_after_sha256": clipboard_after,
        "pasteboard_sample_count": len(clipboard_samples), "pasteboard_transition_count": len(transitions),
        "test_host_audit_ready": audit_ready, "test_host_write_api_count": len(host_writes),
        "attribution_complete": attribution_ok,
        "attribution_scope": "NSPasteboard public mutation APIs in this test host; no contents recorded",
    }
    (output / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n")
    print(json.dumps(receipt, indent=2), flush=True)
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
