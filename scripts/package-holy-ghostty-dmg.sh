#!/bin/bash
# Build only. Never install, register, stop, or open a desktop app.
# Usage: HOLY_DEVELOPER_ID_APPLICATION='Developer ID Application: ...' \
#   HOLY_NOTARY_PROFILE=profile HOLY_AGENT_DO_MIN_REF=<commit-or-tag> \
#   scripts/package-holy-ghostty-dmg.sh 1.0.0
# Local layout only: append --skip-notarize --local-unsigned. This output is
# deliberately kept under .dev, never published as a notarized release.
set -euo pipefail

ROOT_DIR=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd -P)
fail() { printf 'Holy Ghostty package: %s\n' "$*" >&2; exit 1; }
VERSION=${1:-}
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail 'usage: package-holy-ghostty-dmg.sh <major.minor.patch> [--skip-notarize --local-unsigned]'
shift
SKIP_NOTARIZE=0
LOCAL_UNSIGNED=0
for arg in "$@"; do
  case "$arg" in
    --skip-notarize) SKIP_NOTARIZE=1 ;;
    --local-unsigned) LOCAL_UNSIGNED=1 ;;
    *) fail "unknown argument: $arg" ;;
  esac
done
[[ "$SKIP_NOTARIZE" = "$LOCAL_UNSIGNED" ]] || fail '--skip-notarize and --local-unsigned must be used together'
IDENTITY=${HOLY_DEVELOPER_ID_APPLICATION:-}
PROFILE=${HOLY_NOTARY_PROFILE:-}
NOTARY_KEYCHAIN=${HOLY_NOTARY_KEYCHAIN:-}
MIN_AGENT_DO=${HOLY_AGENT_DO_MIN_REF:-}
[[ "$MIN_AGENT_DO" =~ ^[A-Za-z0-9][A-Za-z0-9._/+:-]*$ ]] || fail 'HOLY_AGENT_DO_MIN_REF must name the approved minimum compatible agent-do commit or tag'
if [[ "$LOCAL_UNSIGNED" = 0 ]]; then
  [[ "$IDENTITY" == 'Developer ID Application: '* ]] || fail 'HOLY_DEVELOPER_ID_APPLICATION must be an explicit Developer ID Application identity'
  [[ -n "$PROFILE" ]] || fail 'HOLY_NOTARY_PROFILE is required (configure a notarytool Keychain profile)'
  if [[ -n "$NOTARY_KEYCHAIN" ]]; then
    [[ -f "$NOTARY_KEYCHAIN" && ! -L "$NOTARY_KEYCHAIN" ]] || fail 'HOLY_NOTARY_KEYCHAIN must be an existing non-symlink keychain file'
  fi
else
  IDENTITY=-
fi

CORE_TOOL="$ROOT_DIR/scripts/build-holy-ghostty-core.sh"
DMG_STYLER="$ROOT_DIR/scripts/build-holy-ghostty-dmg-style.py"
XCODEBUILD=/usr/bin/xcodebuild
CODESIGN=/usr/bin/codesign
HDIUTIL=/usr/bin/hdiutil
SETFILE=/usr/bin/SetFile
SPCTL=/usr/sbin/spctl
NOTARYTOOL=()
STAPLER=()
if [[ "${HOLY_GHOSTTY_TESTING:-0}" = 1 ]]; then
  # Every external signing/service seam is mandatory in test mode. No fallback
  # to the real signing identity, Apple service, or image tools is permitted.
  XCODEBUILD=${HOLY_GHOSTTY_XCODEBUILD:?}
  CODESIGN=${HOLY_GHOSTTY_CODESIGN:?}
  HDIUTIL=${HOLY_GHOSTTY_HDIUTIL:?}
  SETFILE=${HOLY_GHOSTTY_SETFILE:?}
  SPCTL=${HOLY_GHOSTTY_SPCTL:?}
  NOTARYTOOL=("${HOLY_GHOSTTY_NOTARYTOOL:?}")
  STAPLER=("${HOLY_GHOSTTY_STAPLER:?}")
else
  NOTARYTOOL=(/usr/bin/xcrun notarytool)
  STAPLER=(/usr/bin/xcrun stapler)
fi

# The core owner validates its full receipt, source hashes, resources and arches.
# A stale/missing import is a hard stop; packaging never rebuilds the import.
"$CORE_TOOL" verify
RECEIPT="$ROOT_DIR/macos/GhosttyKit.xcframework/.holy-ghostty-core"
CORE_FINGERPRINT=$(/usr/bin/awk -F= '$1 == "input_sha256" { print $2 }' "$RECEIPT")
[[ "$CORE_FINGERPRINT" =~ ^[0-9a-f]{64}$ ]] || fail 'invalid verified core fingerprint'
GIT_COMMIT=$(/usr/bin/git -C "$ROOT_DIR" rev-parse HEAD)
GIT_DIRTY=false
[[ -z "$(/usr/bin/git -C "$ROOT_DIR" status --porcelain --untracked-files=no)" ]] || GIT_DIRTY=true

[[ ! -L "$ROOT_DIR/.dev" ]] || fail '.dev must not be a symlink'
/bin/mkdir -p "$ROOT_DIR/.dev"
LOCK="$ROOT_DIR/.dev/holy-ghostty-package.lock"
/bin/mkdir "$LOCK" 2>/dev/null || fail "another packaging run owns $LOCK; inspect before removing a stale lock"
WORK_DIR=''
MOUNTED_DMG_DIR=''
cleanup() {
  status=$?
  trap - EXIT
  if [[ -n "$MOUNTED_DMG_DIR" && -d "$MOUNTED_DMG_DIR" ]]; then
    "$HDIUTIL" detach -force -quiet "$MOUNTED_DMG_DIR" >/dev/null 2>&1 || true
  fi
  /bin/rmdir "$LOCK"
  [[ -z "$WORK_DIR" ]] || printf 'Packaging evidence retained: %s\n' "$WORK_DIR"
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
WORK_DIR=$(/usr/bin/mktemp -d "$ROOT_DIR/.dev/holy-ghostty-package.XXXXXX")
# Release artifacts must not collide with tracked upstream dist sources.
DEST="$ROOT_DIR/.dev/dist"
if [[ "$LOCAL_UNSIGNED" = 1 ]]; then DEST="$WORK_DIR/local-layout"; fi
[[ ! -e "$DEST" && ! -L "$DEST" ]] || fail "output already exists: $DEST (archive it before another release)"
BUILD="$WORK_DIR/build"
LAYOUT="$WORK_DIR/layout"
OUTPUT="$WORK_DIR/output"
/bin/mkdir -p "$LAYOUT" "$OUTPUT"
XCODEBUILD_ARGS=(
  -project Ghostty.xcodeproj -scheme Ghostty
  -configuration ReleaseLocal -derivedDataPath "$BUILD/DerivedData"
  "SYMROOT=$BUILD/Products" "OBJROOT=$BUILD/Intermediates"
  "CONFIGURATION_BUILD_DIR=$BUILD/Products/ReleaseLocal"
  "MARKETING_VERSION=$VERSION" 'ARCHS=arm64 x86_64' ONLY_ACTIVE_ARCH=NO
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build
)
SOURCE_PACKAGES_CACHE=${HOLY_SOURCE_PACKAGES_CACHE:-}
if [[ -n "$SOURCE_PACKAGES_CACHE" ]]; then
  # A trailing slash must not hide a symlink from the directory check.
  while [[ "$SOURCE_PACKAGES_CACHE" == */ && "$SOURCE_PACKAGES_CACHE" != / ]]; do
    SOURCE_PACKAGES_CACHE=${SOURCE_PACKAGES_CACHE%/}
  done
  [[ -d "$SOURCE_PACKAGES_CACHE" && ! -L "$SOURCE_PACKAGES_CACHE" ]] \
    || fail 'HOLY_SOURCE_PACKAGES_CACHE must be an existing non-symlink directory'
  /usr/bin/ditto "$SOURCE_PACKAGES_CACHE" "$BUILD/DerivedData/SourcePackages"
  XCODEBUILD_ARGS+=(-disableAutomaticPackageResolution)
fi
(
  cd "$ROOT_DIR/macos"
  env -i HOME="$HOME" PATH='/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin' \
    "$XCODEBUILD" "${XCODEBUILD_ARGS[@]}"
) > "$WORK_DIR/xcodebuild.log" 2>&1 || fail "Xcode build failed; inspect $WORK_DIR/xcodebuild.log"
BUILT_APP="$BUILD/Products/ReleaseLocal/Holy Ghostty.app"
APP="$LAYOUT/Holy Ghostty.app"
[[ -d "$BUILT_APP" && ! -L "$BUILT_APP" ]] || fail 'Xcode did not produce Holy Ghostty.app'
/usr/bin/ditto "$BUILT_APP" "$APP"
INFO="$APP/Contents/Info.plist"
[[ "$(/usr/bin/plutil -extract CFBundleIdentifier raw -o - "$INFO")" = org.holyghostty.app ]] || fail 'unexpected app bundle identifier'
[[ "$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$INFO")" = "$VERSION" ]] || fail 'built app version does not match release version'
"$CORE_TOOL" verify-app "$APP/Contents/MacOS/holy-ghostty"
[[ "$CORE_FINGERPRINT" = "$(/usr/bin/awk -F= '$1 == "input_sha256" { print $2 }' "$RECEIPT")" ]] || fail 'core changed during packaging'

verify_signature() {
  local target=$1 runtime=$2 details
  "$CODESIGN" --verify --deep --strict --verbose=2 "$target"
  if [[ "$LOCAL_UNSIGNED" = 0 ]]; then
    details=$("$CODESIGN" --display --verbose=4 "$target" 2>&1)
    printf '%s\n' "$details" | /usr/bin/grep -Fqx "Authority=$IDENTITY" || fail "unexpected signing authority: $target"
    printf '%s\n' "$details" | /usr/bin/grep -Eq '^Timestamp=.+$' || fail "secure timestamp missing: $target"
    if [[ "$runtime" = 1 ]]; then
      printf '%s\n' "$details" | /usr/bin/grep -Eq 'flags=.*\(.*runtime.*\)' || fail "Hardened Runtime missing: $target"
    fi
  fi
}
sign_code() {
  local target=$1
  shift
  if [[ "$LOCAL_UNSIGNED" = 1 ]]; then
    "$CODESIGN" --force --sign - --options runtime --timestamp=none "$@" "$target"
  else
    "$CODESIGN" --force --sign "$IDENTITY" --options runtime --timestamp "$@" "$target"
  fi
  verify_signature "$target" 1
}
# Sign inside-out, never use --deep to sign. GhosttyKit's static archive is
# linked into the main executable, not shipped as an xcframework. Resource
# scripts (including holy-shoggoth.py) are sealed by their enclosing signature,
# as Apple TN2206 recommends, rather than fragile extended-attribute signatures.
/usr/bin/find "$APP" -depth -print0 > "$WORK_DIR/signing-paths"
while IFS= read -r -d '' path; do
  [[ ! -L "$path" ]] || continue
  if [[ -f "$path" ]]; then
    [[ "$path" != "$APP/Contents/MacOS/holy-ghostty" ]] || continue
    kind=$(/usr/bin/file -b "$path")
    case "$kind" in *Mach-O*) sign_code "$path" ;; esac
  elif [[ -d "$path" && "$path" != "$APP" ]]; then
    case "$path" in *.framework|*.app|*.xpc|*.appex|*.bundle) sign_code "$path" ;; esac
  fi
done < "$WORK_DIR/signing-paths"
sign_code "$APP" --entitlements "$ROOT_DIR/macos/GhosttyReleaseLocal.entitlements"

notarize() {
  local artifact=$1 label=$2
  local notary_args=(submit "$artifact" --keychain-profile "$PROFILE" --wait --output-format plist)
  if [[ -n "$NOTARY_KEYCHAIN" ]]; then
    notary_args+=(--keychain "$NOTARY_KEYCHAIN")
  fi
  "${NOTARYTOOL[@]}" "${notary_args[@]}" > "$WORK_DIR/notary-$label.plist" \
    || fail "notarytool failed for $label; inspect $WORK_DIR/notary-$label.plist"
  [[ "$(/usr/bin/plutil -extract status raw -o - "$WORK_DIR/notary-$label.plist")" = Accepted ]] \
    || fail "Apple did not accept $label; inspect $WORK_DIR/notary-$label.plist"
}
if [[ "$LOCAL_UNSIGNED" = 0 ]]; then
  # Staple the app BEFORE making the final image, so the distributed app also
  # carries its ticket when dragged out and used offline. Then notarize the DMG.
  /usr/bin/ditto -c -k --keepParent "$APP" "$WORK_DIR/notary-app.zip"
  notarize "$WORK_DIR/notary-app.zip" app
  "${STAPLER[@]}" staple "$APP"
  "${STAPLER[@]}" validate "$APP"
  verify_signature "$APP" 1
  "$SPCTL" -a -vvv -t execute "$APP"
fi
/bin/ln -s /Applications "$LAYOUT/Applications"
/usr/bin/python3 "$DMG_STYLER" prepare-layout "$LAYOUT" \
  --crest "$ROOT_DIR/macos/Assets.xcassets/HolyGhosttyLogo.imageset/holy-ghostty-crest.png" \
  --app-icon "$ROOT_DIR/macos/Assets.xcassets/AppIconImage.imageset/macOS-AppIcon-1024px.png" \
  || fail 'failed to generate Retina DMG background and volume icon assets'
DMG_NAME="Holy-Ghostty-$VERSION.dmg"
DMG="$OUTPUT/$DMG_NAME"
RW_DMG="$WORK_DIR/Holy-Ghostty-$VERSION-rw.dmg"
MOUNT_DIR="$WORK_DIR/dmg-mount"
/bin/mkdir -p "$MOUNT_DIR"
"$HDIUTIL" create -volname 'Holy Ghostty' -fs HFS+ -srcfolder "$LAYOUT" -ov -format UDRW "$RW_DMG"
[[ -s "$RW_DMG" ]] || fail 'hdiutil did not produce a writable staging disk image'
"$HDIUTIL" attach -readwrite -noverify -noautoopen -nobrowse -mountpoint "$MOUNT_DIR" "$RW_DMG"
MOUNTED_DMG_DIR="$MOUNT_DIR"
/usr/bin/python3 "$DMG_STYLER" finalize-mount "$MOUNT_DIR" --volname 'Holy Ghostty' \
  || fail 'failed to write DMG Finder layout (.DS_Store)'
"$SETFILE" -a V "$MOUNT_DIR/.background" "$MOUNT_DIR/.VolumeIcon.icns" \
  || fail 'failed to mark DMG support files hidden'
"$SETFILE" -a C "$MOUNT_DIR" || fail 'failed to enable custom DMG volume icon'
/bin/sync
detach_ok=0
for _ in 1 2 3; do
  if "$HDIUTIL" detach -quiet "$MOUNT_DIR"; then
    detach_ok=1
    break
  fi
  /bin/sleep 1
done
[[ "$detach_ok" = 1 ]] || fail 'failed to detach writable staging disk image'
MOUNTED_DMG_DIR=''
"$HDIUTIL" convert "$RW_DMG" -ov -format UDZO -imagekey zlib-level=9 -o "$DMG"
/bin/rm -f "$RW_DMG"
[[ -s "$DMG" ]] || fail 'hdiutil did not produce a disk image'
if [[ "$LOCAL_UNSIGNED" = 0 ]]; then
  "$CODESIGN" --force --sign "$IDENTITY" --timestamp "$DMG"
  verify_signature "$DMG" 0
  notarize "$DMG" dmg
  "${STAPLER[@]}" staple "$DMG"
  "${STAPLER[@]}" validate "$DMG"
  verify_signature "$DMG" 0
  "$SPCTL" -a -vvv -t open --context context:primary-signature "$DMG"
fi
(
  cd "$OUTPUT"
  /usr/bin/shasum -a 256 "$DMG_NAME" > "$DMG_NAME.sha256"
)
DIGEST=$(/usr/bin/awk '{ print $1 }' "$DMG.sha256")
READY=true
TEST_LABEL=false
LOCAL_LABEL=false
[[ "${HOLY_GHOSTTY_TESTING:-0}" != 1 ]] || TEST_LABEL=true
[[ "$LOCAL_UNSIGNED" = 0 ]] || LOCAL_LABEL=true
[[ "$LOCAL_LABEL" = false && "$TEST_LABEL" = false ]] || READY=false
# These values are validated above; use plutil to serialize strings safely.
MANIFEST="$OUTPUT/RELEASE-MANIFEST.json"
/usr/bin/plutil -create xml1 "$MANIFEST"
for key in version git_commit core_fingerprint minimum_agent_do_ref artifact sha256; do
  case "$key" in
    version) value=$VERSION ;; git_commit) value=$GIT_COMMIT ;;
    core_fingerprint) value=$CORE_FINGERPRINT ;; minimum_agent_do_ref) value=$MIN_AGENT_DO ;;
    artifact) value=$DMG_NAME ;; sha256) value=$DIGEST ;;
  esac
  /usr/bin/plutil -insert "$key" -string "$value" "$MANIFEST"
done
/usr/bin/plutil -insert release_ready -bool "$READY" "$MANIFEST"
/usr/bin/plutil -insert source_dirty -bool "$GIT_DIRTY" "$MANIFEST"
/usr/bin/plutil -insert local_unsigned -bool "$LOCAL_LABEL" "$MANIFEST"
/usr/bin/plutil -insert testing -bool "$TEST_LABEL" "$MANIFEST"
/usr/bin/plutil -convert json -r "$MANIFEST"
# The lock serializes publishers; refuse preexisting output rather than mixing
# a failed run's checksum/manifest with a previous release.
[[ ! -e "$DEST" && ! -L "$DEST" ]] || fail "output appeared during packaging: $DEST"
/bin/mv "$OUTPUT" "$DEST"
printf 'Packaged %s (release_ready=%s)\n' "$DEST/$DMG_NAME" "$READY"
