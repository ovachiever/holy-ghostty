#!/usr/bin/env python3
"""Execute an Xcode test selection and retain launch-focus evidence."""

import argparse
import json
from pathlib import Path
import subprocess
import time


def frontmost():
    value = subprocess.check_output(
        ["/usr/bin/lsappinfo", "front"], text=True
    ).strip()
    if not value.startswith("ASN:") or value == "ASN:0x0-0x0:":
        raise RuntimeError(f"No observable frontmost application: {value!r}")
    return value


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--source-root", type=Path, default=Path(__file__).resolve().parent.parent)
    parser.add_argument("--output", required=True, type=Path, help="New evidence directory")
    parser.add_argument("--derived-data", required=True, type=Path)
    parser.add_argument("xcode_args", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    root = args.source_root.resolve()
    output = args.output.resolve()
    extra = args.xcode_args
    if extra[:1] == ["--"]:
        extra = extra[1:]
    if not extra:
        parser.error("Provide an explicit -only-testing selection or an acceptance test plan")
    output.mkdir(parents=True, exist_ok=False)
    baseline = frontmost()
    baseline_info = subprocess.check_output(
        ["/usr/bin/lsappinfo", "info", "-only", "name,bundleID", baseline], text=True
    ).strip()
    command = [
        "/usr/bin/xcodebuild", "test", "-project", str(root / "macos/Ghostty.xcodeproj"),
        "-scheme", "Ghostty", "-destination", "platform=macOS",
        "-parallel-testing-enabled", "NO", "-skip-testing:GhosttyUITests",
        "-derivedDataPath", str(args.derived_data.resolve()),
        "-resultBundlePath", str(output / "tests.xcresult"), *extra,
    ]
    (output / "command.json").write_text(json.dumps(command, indent=2) + "\n")
    samples = []
    started = time.monotonic()

    def sample():
        row = {"elapsed_seconds": round(time.monotonic() - started, 3), "frontmost": frontmost()}
        samples.append(row)
        sample_log.write(json.dumps(row) + "\n")
        sample_log.flush()

    with (output / "frontmost.jsonl").open("w") as sample_log, (output / "xcodebuild.log").open("w") as log:
        sample()
        with subprocess.Popen(command, cwd=root / "macos", stdout=log, stderr=subprocess.STDOUT) as process:
            next_sample = time.monotonic()
            while process.poll() is None:
                sample()
                next_sample += 0.2
                time.sleep(max(0, next_sample - time.monotonic()))
            status = process.returncode
        sample()
    summary_result = subprocess.run(
        ["/usr/bin/xcrun", "xcresulttool", "get", "test-results", "summary",
         "--path", str(output / "tests.xcresult")], capture_output=True, text=True,
    )
    (output / "test-summary.json").write_text(summary_result.stdout)
    (output / "test-summary.stderr").write_text(summary_result.stderr)
    summary = json.loads(summary_result.stdout) if summary_result.returncode == 0 else {}
    changes = [row for row in samples if row["frontmost"] != baseline]
    passed = (status == 0 and summary.get("result") == "Passed"
              and summary.get("totalTestCount", 0) > 0 and not changes)
    receipt = {
        "passed": passed, "xcodebuild_status": status, "initial_frontmost": baseline,
        "initial_frontmost_info": baseline_info, "sampling_interval_seconds": 0.2,
        "sample_count": len(samples), "changed_sample_count": len(changes),
        "first_changed_samples": changes[:10], "test_result": summary.get("result"),
        "total_tests": summary.get("totalTestCount"), "passed_tests": summary.get("passedTests"),
        "failed_tests": summary.get("failedTests"), "skipped_tests": summary.get("skippedTests"),
    }
    (output / "receipt.json").write_text(json.dumps(receipt, indent=2) + "\n")
    print(json.dumps(receipt, indent=2), flush=True)
    return 0 if passed else 1


if __name__ == "__main__":
    raise SystemExit(main())
