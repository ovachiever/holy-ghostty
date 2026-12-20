#!/bin/bash
# Update Casks/holy-ghostty.rb in ovachiever/homebrew-tap after notarizing a DMG release.
#
# Usage:
#   ./scripts/update-homebrew-cask.sh --version 1.1.0 --sha256 <64-hex> [--tap-dir /path/to/homebrew-tap] [--push]

set -euo pipefail

VERSION=""
SHA256=""
TAP_DIR=""
PUSH="no"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version) shift; VERSION="${1:-}" ;;
    --version=*) VERSION="${1#--version=}" ;;
    --sha256) shift; SHA256="${1:-}" ;;
    --sha256=*) SHA256="${1#--sha256=}" ;;
    --tap-dir) shift; TAP_DIR="${1:-}" ;;
    --tap-dir=*) TAP_DIR="${1#--tap-dir=}" ;;
    --push) PUSH="yes" ;;
    -h|--help)
      sed -n '2,5p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "update-homebrew-cask: unknown argument: $1" >&2
      exit 2
      ;;
  esac
  shift
done

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "update-homebrew-cask: --version must be X.Y.Z (got '$VERSION')" >&2
  exit 2
fi
SHA256="$(printf '%s' "$SHA256" | tr 'A-F' 'a-f')"
if [[ ! "$SHA256" =~ ^[0-9a-f]{64}$ ]]; then
  echo "update-homebrew-cask: --sha256 must be 64 hex chars" >&2
  exit 2
fi

CLEANUP_DIR=""
if [[ -z "$TAP_DIR" ]]; then
  CLEANUP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/holy-tap.XXXXXX")"
  trap '[[ -n "$CLEANUP_DIR" ]] && rm -rf "$CLEANUP_DIR"' EXIT
  gh repo clone ovachiever/homebrew-tap "$CLEANUP_DIR/tap" -- --depth 1
  TAP_DIR="$CLEANUP_DIR/tap"
fi

CASK_FILE="$TAP_DIR/Casks/holy-ghostty.rb"
if [[ ! -f "$CASK_FILE" ]]; then
  echo "update-homebrew-cask: missing $CASK_FILE" >&2
  exit 1
fi

python3 - "$CASK_FILE" "$VERSION" "$SHA256" <<'PY'
import pathlib, re, sys
path = pathlib.Path(sys.argv[1])
ver, sha = sys.argv[2], sys.argv[3]
txt = path.read_text(encoding="utf-8")
txt, n1 = re.subn(r'version "[^"]+"', f'version "{ver}"', txt, count=1)
txt, n2 = re.subn(r'sha256 "[0-9a-f]{64}"', f'sha256 "{sha}"', txt, count=1)
assert n1 == 1 and n2 == 1, f"Failed to update version/sha256 in {path}"
path.write_text(txt, encoding="utf-8")
PY

echo "Updated $CASK_FILE -> version $VERSION ($SHA256)"

if [[ "$PUSH" == "yes" ]]; then
  cd "$TAP_DIR"
  if ! git diff --quiet -- Casks/holy-ghostty.rb; then
    git add -- Casks/holy-ghostty.rb
    git commit -m "holy-ghostty ${VERSION}"
    git push origin HEAD:main
    echo "Pushed holy-ghostty ${VERSION} to ovachiever/homebrew-tap"
  else
    echo "No changes to push in Casks/holy-ghostty.rb"
  fi
fi
