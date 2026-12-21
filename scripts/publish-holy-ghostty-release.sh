#!/bin/bash
# Publish a verified, Apple-notarized Holy Ghostty DMG from RELEASE-MANIFEST.json
# atomically to GitHub Releases (ovachiever/holy-ghostty) and ovachiever/homebrew-tap.
#
# Usage:
#   ./scripts/publish-holy-ghostty-release.sh [--dist-dir .dev/dist] [--notes-file path] [--skip-homebrew] [--dry-run]

set -euo pipefail

ROOT_DIR=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd -P)
REPO_DIR=${HOLY_PUBLISH_REPO_DIR:-"$ROOT_DIR"}
fail() { printf 'Holy Ghostty publish: %s\n' "$*" >&2; exit 1; }

DIST_DIR="$REPO_DIR/.dev/dist"
NOTES_FILE=""
SKIP_HOMEBREW=0
DRY_RUN=0
EXPECTED_REPO="ovachiever/holy-ghostty"
REMOTE_NAME=${HOLY_RELEASE_REMOTE:-upstream}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dist-dir) shift; DIST_DIR="${1:-}" ;;
    --dist-dir=*) DIST_DIR="${1#--dist-dir=}" ;;
    --notes-file) shift; NOTES_FILE="${1:-}" ;;
    --notes-file=*) NOTES_FILE="${1#--notes-file=}" ;;
    --skip-homebrew) SKIP_HOMEBREW=1 ;;
    --dry-run) DRY_RUN=1 ;;
    -h|--help)
      sed -n '2,6p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) fail "unknown argument: $1" ;;
  esac
  shift
done

GIT=${HOLY_PUBLISH_GIT:-/usr/bin/git}
GH=${HOLY_PUBLISH_GH:-gh}
STAPLER=${HOLY_PUBLISH_STAPLER:-/usr/bin/xcrun}
SPCTL=${HOLY_PUBLISH_SPCTL:-/usr/sbin/spctl}
CURL=${HOLY_PUBLISH_CURL:-/usr/bin/curl}
CASK_UPDATER=${HOLY_PUBLISH_CASK_UPDATER:-"$ROOT_DIR/scripts/update-homebrew-cask.sh"}

[[ -d "$DIST_DIR" && ! -L "$DIST_DIR" ]] || fail "missing dist directory: $DIST_DIR"
MANIFEST="$DIST_DIR/RELEASE-MANIFEST.json"
[[ -f "$MANIFEST" && ! -L "$MANIFEST" ]] || fail "missing release manifest: $MANIFEST"

# 1. Parse and validate RELEASE-MANIFEST.json invariants fail-closed.
PARSED=$(/usr/bin/python3 - "$MANIFEST" <<'PY'
import json, pathlib, re, sys

manifest_path = pathlib.Path(sys.argv[1])
data = json.loads(manifest_path.read_text(encoding="utf-8"))

if data.get("release_ready") is not True:
    sys.exit("manifest release_ready is not true")
if data.get("local_unsigned") is not False:
    sys.exit("manifest local_unsigned must be false for public release")
if data.get("testing") is not False:
    sys.exit("manifest testing must be false for public release")

version = str(data.get("version", ""))
if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
    sys.exit(f"invalid SemVer version in manifest: {version!r}")

artifact = str(data.get("artifact", ""))
expected_artifact = f"Holy-Ghostty-{version}.dmg"
if artifact != expected_artifact:
    sys.exit(f"artifact mismatch: expected {expected_artifact!r}, got {artifact!r}")

sha256 = str(data.get("sha256", "")).lower()
if not re.fullmatch(r"[0-9a-f]{64}", sha256):
    sys.exit(f"invalid sha256 in manifest: {sha256!r}")

git_commit = str(data.get("git_commit", "")).lower()
if not re.fullmatch(r"[0-9a-f]{40}", git_commit):
    sys.exit(f"invalid git_commit in manifest: {git_commit!r}")

min_agent_do = str(data.get("minimum_agent_do_ref", "v2"))
print(f"{version}\n{artifact}\n{sha256}\n{git_commit}\n{min_agent_do}")
PY
) || fail "manifest validation failed for $MANIFEST"

VERSION=$(printf '%s\n' "$PARSED" | /usr/bin/sed -n '1p')
ARTIFACT=$(printf '%s\n' "$PARSED" | /usr/bin/sed -n '2p')
SHA256=$(printf '%s\n' "$PARSED" | /usr/bin/sed -n '3p')
GIT_COMMIT=$(printf '%s\n' "$PARSED" | /usr/bin/sed -n '4p')
MIN_AGENT_DO=$(printf '%s\n' "$PARSED" | /usr/bin/sed -n '5p')
TAG="v$VERSION"

DMG_PATH="$DIST_DIR/$ARTIFACT"
SHA_PATH="$DIST_DIR/$ARTIFACT.sha256"
[[ -f "$DMG_PATH" && ! -L "$DMG_PATH" ]] || fail "missing DMG artifact: $DMG_PATH"
[[ -f "$SHA_PATH" && ! -L "$SHA_PATH" ]] || fail "missing checksum file: $SHA_PATH"

ACTUAL_SHA=$(/usr/bin/shasum -a 256 "$DMG_PATH" | /usr/bin/awk '{ print tolower($1) }')
[[ "$ACTUAL_SHA" == "$SHA256" ]] || fail "DMG sha256 ($ACTUAL_SHA) does not match manifest ($SHA256)"
FILE_SHA=$(/usr/bin/awk '{ print tolower($1) }' "$SHA_PATH")
[[ "$FILE_SHA" == "$SHA256" ]] || fail "$ARTIFACT.sha256 ($FILE_SHA) does not match manifest ($SHA256)"

# 2. Verify Apple notarization staple and Gatekeeper acceptance on the DMG itself.
if [[ "$STAPLER" == "/usr/bin/xcrun" ]]; then
  "$STAPLER" stapler validate "$DMG_PATH" >/dev/null || fail "stapler validation failed for $DMG_PATH"
else
  "$STAPLER" validate "$DMG_PATH" >/dev/null || fail "stapler validation failed for $DMG_PATH"
fi
"$SPCTL" -a -vvv -t open --context context:primary-signature "$DMG_PATH" >/dev/null 2>&1 \
  || fail "Gatekeeper spctl rejected $DMG_PATH"

# 3. Verify target remote is ovachiever/holy-ghostty (never upstream ghostty-org/ghostty)
#    and that git_commit is pushed on that remote's main branch.
REMOTE_URL=$("$GIT" -C "$REPO_DIR" remote get-url "$REMOTE_NAME" 2>/dev/null || true)
case "$REMOTE_URL" in
  *"github.com/ovachiever/holy-ghostty"*|*"github.com:ovachiever/holy-ghostty"*|*"/ovachiever/holy-ghostty.git") ;;
  *) fail "remote '$REMOTE_NAME' ($REMOTE_URL) is not $EXPECTED_REPO; refusing to push tags" ;;
esac

"$GIT" -C "$REPO_DIR" cat-file -e "${GIT_COMMIT}^{commit}" 2>/dev/null \
  || fail "manifest git_commit $GIT_COMMIT does not exist in local repository"
"$GIT" -C "$REPO_DIR" fetch --quiet "$REMOTE_NAME" main
"$GIT" -C "$REPO_DIR" merge-base --is-ancestor "$GIT_COMMIT" "$REMOTE_NAME/main" \
  || fail "manifest git_commit $GIT_COMMIT is not on $REMOTE_NAME/main; push main before publishing"

if [[ -n "$NOTES_FILE" ]]; then
  [[ -f "$NOTES_FILE" ]] || fail "notes file does not exist: $NOTES_FILE"
fi

if [[ "$DRY_RUN" == 1 ]]; then
  printf 'Dry run OK: %s (%s) commit=%s sha256=%s -> %s + homebrew-tap\n' \
    "$TAG" "$ARTIFACT" "$GIT_COMMIT" "$SHA256" "$EXPECTED_REPO"
  exit 0
fi

# 4. Create or verify git tag v<version> and push to ovachiever/holy-ghostty.
#    Inherited pre-fork upstream Ghostty tags (commits lacking macos/Sources/HolyGhostty
#    with no published GitHub Release on ovachiever/holy-ghostty) are reclaimed onto
#    manifest git_commit; existing Holy Ghostty tags are immutable.
if "$GIT" -C "$REPO_DIR" rev-parse -q --verify "refs/tags/$TAG" >/dev/null 2>&1; then
  EXISTING_TAG_COMMIT=$("$GIT" -C "$REPO_DIR" rev-list -n 1 "$TAG")
  if [[ "$EXISTING_TAG_COMMIT" != "$GIT_COMMIT" ]]; then
    if "$GIT" -C "$REPO_DIR" cat-file -e "${EXISTING_TAG_COMMIT}:macos/Sources/HolyGhostty" 2>/dev/null \
       || "$GH" release view "$TAG" --repo "$EXPECTED_REPO" >/dev/null 2>&1; then
      fail "existing Holy Ghostty tag $TAG points to $EXISTING_TAG_COMMIT instead of manifest commit $GIT_COMMIT"
    fi
    "$GIT" -C "$REPO_DIR" tag -f -a "$TAG" "$GIT_COMMIT" -m "Holy Ghostty $VERSION"
  fi
else
  "$GIT" -C "$REPO_DIR" tag -a "$TAG" "$GIT_COMMIT" -m "Holy Ghostty $VERSION"
fi

REMOTE_TAG_COMMIT=$("$GIT" -C "$REPO_DIR" ls-remote --tags "$REMOTE_NAME" "refs/tags/$TAG" "refs/tags/$TAG^{}" 2>/dev/null \
  | /usr/bin/tail -n 1 | /usr/bin/awk '{ print $1 }')
if [[ -n "$REMOTE_TAG_COMMIT" && "$REMOTE_TAG_COMMIT" != "$GIT_COMMIT" ]]; then
  if ( "$GIT" -C "$REPO_DIR" cat-file -e "${REMOTE_TAG_COMMIT}^{commit}" 2>/dev/null \
       && "$GIT" -C "$REPO_DIR" cat-file -e "${REMOTE_TAG_COMMIT}:macos/Sources/HolyGhostty" 2>/dev/null ) \
     || "$GH" release view "$TAG" --repo "$EXPECTED_REPO" >/dev/null 2>&1; then
    fail "remote Holy Ghostty tag $TAG points to $REMOTE_TAG_COMMIT instead of manifest commit $GIT_COMMIT"
  fi
  # Delete the pre-fork upstream Ghostty remote tag first so pre-push evaluates
  # the new tag against remote branches (0 unpushed commits) rather than diffing
  # years of upstream Ghostty history between the pre-fork tag and HEAD.
  "$GIT" -C "$REPO_DIR" push "$REMOTE_NAME" ":refs/tags/$TAG"
fi
"$GIT" -C "$REPO_DIR" push "$REMOTE_NAME" "refs/tags/$TAG"

# 5. Create or update the GitHub Release and upload DMG + .sha256.
NOTES_TMP=""
cleanup() {
  [[ -z "$NOTES_TMP" ]] || /bin/rm -f "$NOTES_TMP"
}
trap cleanup EXIT

if [[ -z "$NOTES_FILE" ]]; then
  NOTES_TMP=$(/usr/bin/mktemp "${TMPDIR:-/tmp}/holy-release-notes.XXXXXX")
  PREV_COMMIT=""
  while IFS= read -r candidate_tag; do
    [[ -n "$candidate_tag" && "$candidate_tag" != "$TAG" ]] || continue
    cand_sha=$("$GIT" -C "$REPO_DIR" rev-list -n 1 "$candidate_tag" 2>/dev/null || true)
    if [[ -n "$cand_sha" ]] && "$GIT" -C "$REPO_DIR" cat-file -e "${cand_sha}:macos/Sources/HolyGhostty" 2>/dev/null \
       && "$GIT" -C "$REPO_DIR" merge-base --is-ancestor "$cand_sha" "$GIT_COMMIT" 2>/dev/null; then
      PREV_COMMIT="$cand_sha"
      break
    fi
  done < <("$GIT" -C "$REPO_DIR" tag --list 'v[0-9]*.[0-9]*.[0-9]*' --sort=-version:refname)
  {
    printf '## Holy Ghostty %s\n\n' "$VERSION"
    printf 'Requires **[agent-do %s+](https://github.com/ovachiever/agent-do)**.\n\n' "$MIN_AGENT_DO"
    printf '### Changes\n\n'
    if [[ -n "$PREV_COMMIT" ]]; then
      "$GIT" -C "$REPO_DIR" log --no-merges --format='- %s (`%h`)' "${PREV_COMMIT}..${GIT_COMMIT}"
    else
      "$GIT" -C "$REPO_DIR" log -n 10 --no-merges --format='- %s (`%h`)' "$GIT_COMMIT"
    fi
  } > "$NOTES_TMP"
  NOTES_FILE="$NOTES_TMP"
fi

if "$GH" release view "$TAG" --repo "$EXPECTED_REPO" >/dev/null 2>&1; then
  "$GH" release upload "$TAG" "$DMG_PATH" "$SHA_PATH" --clobber --repo "$EXPECTED_REPO"
else
  "$GH" release create "$TAG" "$DMG_PATH" "$SHA_PATH" \
    --repo "$EXPECTED_REPO" \
    --verify-tag \
    --title "Holy Ghostty $VERSION" \
    --notes-file "$NOTES_FILE"
fi

# 6. Prove the public GitHub Release download URL resolves before updating Homebrew.
DOWNLOAD_URL="https://github.com/$EXPECTED_REPO/releases/download/$TAG/$ARTIFACT"
"$CURL" -fsSLI "$DOWNLOAD_URL" >/dev/null \
  || fail "GitHub Release asset URL did not resolve: $DOWNLOAD_URL"

# 7. Atomically bump Casks/holy-ghostty.rb in ovachiever/homebrew-tap.
if [[ "$SKIP_HOMEBREW" == 0 ]]; then
  "$CASK_UPDATER" --version "$VERSION" --sha256 "$SHA256" --push
fi

printf 'Published Holy Ghostty %s (%s) -> %s\n' "$VERSION" "$SHA256" "$DOWNLOAD_URL"
