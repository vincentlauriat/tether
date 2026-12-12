#!/usr/bin/env bash
# Tether Remote release (epic-remote-mac-client story 3): a Release build of the TetherRemote target, Developer ID
# signed with the hardened runtime, packaged as release/TetherRemote-<version>.dmg (the app plus an /Applications
# link), notarized (the submission must answer Accepted) and stapled. No tag, GitHub release or appcast here.
#
# Usage: Scripts/release-remote.sh <version>        e.g. Scripts/release-remote.sh 0.1.0
#
# <version> must equal the built app's CFBundleShortVersionString (project.yml, TetherRemote's MARKETING_VERSION);
# the script stops otherwise.
#
# Environment:
#   DERIVED_DATA       xcodebuild derived-data path (default: build/DerivedData-remote, git-ignored)
#   SIGNING_IDENTITY   default "Developer ID Application: Vincent LAURIAT (KFLACS69T9)"
#   NOTARY_PROFILE     notarytool keychain profile (default AppliMacVincentGithub); an App Store Connect API key
#                      in NOTARY_KEY_ID / NOTARY_ISSUER_ID / NOTARY_KEY_PATH or ~/.config/notarytool/api-key.env wins
#   SKIP_NOTARIZE=1    build, sign and package only (the DMG is then not notarized: Gatekeeper refuses it elsewhere)
set -euo pipefail

VERSION="${1:?Usage: Scripts/release-remote.sh <version>  (e.g. Scripts/release-remote.sh 0.1.0)}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

DERIVED_DATA="${DERIVED_DATA:-$ROOT/build/DerivedData-remote}"
SIGNING_IDENTITY="${SIGNING_IDENTITY:-Developer ID Application: Vincent LAURIAT (KFLACS69T9)}"
NOTARY_PROFILE="${NOTARY_PROFILE:-AppliMacVincentGithub}"
APP_NAME="Tether Remote"
RELEASE_DIR="$ROOT/release"
DMG="$RELEASE_DIR/TetherRemote-$VERSION.dmg"

# Notary credentials: an App Store Connect API key (.p8) when NOTARY_KEY_ID, NOTARY_ISSUER_ID and NOTARY_KEY_PATH
# are set or read from ~/.config/notarytool/api-key.env (it survives a keychain reset); otherwise the keychain
# profile given as first argument. Usage: notary_run <profile> <args>
notary_run() {
  _np="$1"; shift
  _nf="${NOTARY_ENV_FILE:-$HOME/.config/notarytool/api-key.env}"
  if [ -z "${NOTARY_KEY_ID:-}" ] && [ -f "$_nf" ]; then . "$_nf"; fi
  if [ -n "${NOTARY_KEY_ID:-}" ]; then
    [ -n "${NOTARY_KEY_PATH:-}" ] || { echo "error: NOTARY_KEY_ID is set but NOTARY_KEY_PATH is not" >&2; return 1; }
    xcrun notarytool "$@" --key "${NOTARY_KEY_PATH/#\~/$HOME}" --key-id "$NOTARY_KEY_ID" --issuer "${NOTARY_ISSUER_ID:-}"
  else
    xcrun notarytool "$@" --keychain-profile "$_np"
  fi
}

# codesign with the hardened runtime and a secure timestamp; the timestamp server sometimes fails, so retry.
codesign_ts() {
  local target="$1" attempt
  for attempt in 1 2 3 4 5; do
    if codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$target"; then
      return 0
    fi
    if [ "$attempt" -lt 5 ]; then
      echo "  codesign failed (attempt $attempt/5), retrying in 5 s" >&2
      sleep 5
    fi
  done
  echo "error: codesign $target failed after 5 attempts" >&2
  return 1
}

# Prints the value of <key> in the Info.plist <plist> (plistlib, never grep).
plist_value() {
  python3 -I -c 'import plistlib, sys
with open(sys.argv[1], "rb") as f:
    print(plistlib.load(f).get(sys.argv[2], ""))' "$1" "$2"
}

# Prints <key> of notarytool's JSON answer in <file>: the whole file, else its last line that is a JSON object.
notary_field() {
  python3 -I -c 'import json, sys
text = open(sys.argv[1]).read()
candidates = [text] + [line for line in reversed(text.splitlines()) if line.strip().startswith("{")]
for candidate in candidates:
    try:
        print(json.loads(candidate).get(sys.argv[2], ""))
        break
    except ValueError:
        continue
else:
    print("")' "$1" "$2"
}

command -v xcodegen >/dev/null 2>&1 || { echo "error: XcodeGen is not installed (brew install xcodegen)" >&2; exit 1; }

echo "-> xcodegen generate"
xcodegen generate >/dev/null

echo "-> xcodebuild TetherRemote Release (derived data: $DERIVED_DATA)"
mkdir -p "$(dirname "$DERIVED_DATA")"
if ! xcodebuild -project Tether.xcodeproj -scheme TetherRemote -configuration Release \
    -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=NO build > "$DERIVED_DATA.build.log" 2>&1; then
  tail -30 "$DERIVED_DATA.build.log" >&2
  echo "error: the Release build failed (full log: $DERIVED_DATA.build.log)" >&2
  exit 1
fi

APP="$DERIVED_DATA/Build/Products/Release/$APP_NAME.app"
[ -d "$APP" ] || { echo "error: the build did not produce $APP" >&2; exit 1; }

BUILT_VERSION="$(plist_value "$APP/Contents/Info.plist" CFBundleShortVersionString)"
BUILT_BUILD="$(plist_value "$APP/Contents/Info.plist" CFBundleVersion)"
if [ "$BUILT_VERSION" != "$VERSION" ]; then
  echo "error: the built app is version '$BUILT_VERSION', not $VERSION." >&2
  echo "       Set TetherRemote's MARKETING_VERSION in project.yml (and bump CURRENT_PROJECT_VERSION), then re-run." >&2
  exit 1
fi
echo "   version $BUILT_VERSION, build $BUILT_BUILD"

STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tether-remote-release.XXXXXX")"
trap 'rm -rf "$STAGING_DIR"' EXIT
STAGED_APP="$STAGING_DIR/$APP_NAME.app"
echo "-> staging"
ditto --norsrc --noextattr --noacl "$APP" "$STAGED_APP"

# Nested code first, deepest first, then the app: frameworks, dylibs, XPC services, extensions, helper apps and any
# loose Mach-O outside the main executable. (SwiftPM links the packages statically, so there may be none.)
echo "-> signing nested code"
NESTED=()
while IFS= read -r line; do
  NESTED+=("${line#* }")
done < <(
  {
    find "$STAGED_APP/Contents" -mindepth 1 \( -name "*.framework" -o -name "*.dylib" -o -name "*.xpc" \
      -o -name "*.appex" -o -name "*.app" \) -prune -print
    find "$STAGED_APP/Contents" -type f -perm -u+x ! -path "$STAGED_APP/Contents/MacOS/*" \
      ! -path "*.framework/*" ! -path "*.xpc/*" ! -path "*.appex/*" ! -path "*/*.app/*" -print |
      while IFS= read -r file; do
        if file -b "$file" | grep -q "Mach-O"; then echo "$file"; fi
      done
  } | awk -F/ '{ print NF " " $0 }' | sort -rn -k1,1
)
if [ "${#NESTED[@]}" -eq 0 ]; then
  echo "   none"
else
  for item in "${NESTED[@]}"; do
    echo "   $item"
    codesign_ts "$item"
  done
fi

echo "-> signing $APP_NAME.app (Developer ID, hardened runtime)"
codesign_ts "$STAGED_APP"
codesign --verify --deep --strict --verbose=2 "$STAGED_APP"

echo "-> creating $DMG"
mkdir -p "$RELEASE_DIR"
rm -f "$DMG"
ln -s /Applications "$STAGING_DIR/Applications"
hdiutil create -volname "$APP_NAME $VERSION" -srcfolder "$STAGING_DIR" -fs HFS+ -format UDZO \
  -imagekey zlib-level=9 -ov "$DMG" >/dev/null
codesign --force --timestamp --sign "$SIGNING_IDENTITY" "$DMG"

if [ "${SKIP_NOTARIZE:-0}" = "1" ]; then
  echo ""
  echo "SKIP_NOTARIZE=1: $DMG is signed but NOT notarized or stapled ($(du -h "$DMG" | cut -f1))."
  echo "Gatekeeper refuses it on another Mac until it is notarized; run again without SKIP_NOTARIZE to release."
  exit 0
fi

echo "-> notarizing (notarytool submit --wait)"
RESULT="$STAGING_DIR/notary.json"
# A rejected submission may exit non-zero: read the verdict either way.
notary_run "$NOTARY_PROFILE" submit "$DMG" --wait --output-format json > "$RESULT" || true
STATUS="$(notary_field "$RESULT" status)"
SUBMISSION="$(notary_field "$RESULT" id)"
echo "   submission $SUBMISSION: $STATUS"
if [ "$STATUS" != "Accepted" ]; then
  echo "error: notarization answered '$STATUS', not Accepted. The log:" >&2
  [ -n "$SUBMISSION" ] && notary_run "$NOTARY_PROFILE" log "$SUBMISSION" >&2 || true
  exit 1
fi

echo "-> stapling"
xcrun stapler staple "$DMG"
xcrun stapler validate "$DMG"

echo ""
echo "Built, signed, notarized (Accepted) and stapled: $DMG ($(du -h "$DMG" | cut -f1))"
echo "Check: hdiutil attach -nobrowse -readonly -mountpoint <dir> \"$DMG\"; spctl -a -t exec -vv \"<dir>/$APP_NAME.app\""
