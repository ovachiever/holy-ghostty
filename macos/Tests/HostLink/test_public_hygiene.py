"""Keep every tracked public text file free of private literals."""
import re
import subprocess
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
# Construct tokens so the guard scans itself without granting a file exemption.
PRIVATE_TOKENS = (
    "192.168." + "50.",
    "/Users/" + "er" + "ik",
    "vers" + "ova",
    "aldebaran" + "-group",
    "IAM" + "theSTAR",
    "aldebaran" + " group",
    "aldebaran" + "group",
    "/home/" + "er" + "ik",
    "er" + "iks-mac",
    "holy" + "er" + "iksmac",
    "novelist" + "-serve",
    "novelist" + "-models",
    "behemoth" + "_lease",
    "shoggoth" + "_busy",
    "win" + "4090",
    "Er" + "ik",
)
# The legacy busy filename is forbidden; the supported HOLY_SHOGGOTH_BUSY_LEASE_FILE
# setting embeds those words inside a distinct identifier.
PATTERN = re.compile("|".join(
    (r"\b" + re.escape(token) + r"\b" if token == "Er" + "ik" else
     (r"(?<![A-Za-z0-9_])" if token == "shoggoth" + "_busy" else "") + re.escape(token))
    for token in PRIVATE_TOKENS
), re.IGNORECASE)


def violations(text):
    return [number for number, line in enumerate(text.splitlines(), 1) if PATTERN.search(line)]


def tracked_findings(root):
    tracked = subprocess.check_output(["git", "ls-files", "-z"], cwd=root).decode().split("\0")
    findings = []
    for name in filter(None, tracked):
        # Missing tracked files are an error, not an exemption. Staged deletions
        # disappear from ls-files; all remaining entries must be inspected.
        raw = (root / name).read_bytes()
        if b"\0" in raw:
            continue
        text = raw.decode("utf-8", errors="replace")
        findings.extend(f"{name}:{line}" for line in violations(text))
    return findings


class PublicHygieneTests(unittest.TestCase):
    def test_guard_detects_private_tokens_and_accepts_neutral_fixtures(self):
        for token in PRIVATE_TOKENS:
            self.assertEqual(violations("safe\n" + token.upper()), [2])
        self.assertEqual(violations("/Users/operator/Custom_Coding/acme-app 198.51.100.10 alice@example.com"), [])
        self.assertEqual(violations("HOLY_SHOGGOTH_BUSY_LEASE_FILE"), [])
        self.assertEqual(violations("/leases/" + "shoggoth" + "_busy.json"), [1])
        self.assertEqual(violations("// " + "Er" + "ik requested this."), [1])

    def test_scan_covers_entire_index_and_skips_only_binary_contents(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            subprocess.run(["git", "init", "-q", directory], check=True)
            subprocess.run(["git", "config", "core.excludesFile", "/dev/null"], cwd=root, check=True)
            names = ["README.md", ".github/workflows/check.yml", ".dev/notes.txt",
                     "src/core.zig", "macos/Sources/example.swift", "macos/Tests/example.py",
                     "scripts/example.sh", "docs/guide.md", "other/with spaces\nand newline.txt"]
            for name in names:
                path = root / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text("safe\n" + PRIVATE_TOKENS[0])
            (root / "image.bin").write_bytes(b"\0" + PRIVATE_TOKENS[0].encode())
            (root / "legacy.txt").write_bytes(b"\xff\n" + PRIVATE_TOKENS[0].encode())
            subprocess.run(["git", "add", "--", *names, "image.bin", "legacy.txt"], cwd=root, check=True)
            (root / "untracked.txt").write_text(PRIVATE_TOKENS[0])
            self.assertCountEqual(tracked_findings(root), [f"{name}:2" for name in names + ["legacy.txt"]])
            subprocess.run(["git", "rm", "--cached", "-q", "README.md"], cwd=root, check=True)
            self.assertNotIn("README.md:2", tracked_findings(root))
            (root / "legacy.txt").unlink()
            with self.assertRaises(FileNotFoundError):
                tracked_findings(root)

    def test_tracked_public_files_have_no_private_literals(self):
        findings = tracked_findings(ROOT)
        self.assertEqual(findings, [], "Private literals in tracked public files:\n" + "\n".join(findings))


if __name__ == "__main__":
    unittest.main()
