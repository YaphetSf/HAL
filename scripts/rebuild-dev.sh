#!/usr/bin/env bash
# Dev loop: rebuild -> ad-hoc sign -> staged bundle replacement -> restart -> check that the
# new build is the one running.
#
# The canonical install locations stay at the same paths after every rebuild, so Launch
# Services + Text Input Manager keep resolving the bundle ID to the live binary and no
# System Settings detour is needed between edits.
#
# Override config / signing identity via env:
#   HAL_CODESIGN_IDENTITY="Developer ID Application: ..."   (default: ad-hoc)
#   CONFIG=Debug                                            (default: Release)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

PROJECT=HAL
SCHEME=HAL
APP_NAME=HAL_input
CONTROL_CENTER=HAL
CONFIG="${CONFIG:-Release}"
DERIVED="$ROOT/.build/DerivedData"
INPUT_DEST="$HOME/Library/Input Methods/$APP_NAME.app"
CONTROL_CENTER_DEST="$HOME/Applications/$CONTROL_CENTER.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

command -v xcodegen >/dev/null 2>&1 || { echo "xcodegen missing" >&2; exit 1; }

# Local builds are ad-hoc unless explicitly overridden.
IDENTITY="${HAL_CODESIGN_IDENTITY:--}"

echo "==> xcodegen"
xcodegen generate --quiet

echo "==> xcodebuild ($CONFIG, identity: $IDENTITY)"
xcodebuild -project "$PROJECT.xcodeproj" -scheme "$SCHEME" -configuration "$CONFIG" \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$DERIVED" \
  CODE_SIGN_IDENTITY="$IDENTITY" CODE_SIGN_STYLE=Manual \
  CURRENT_PROJECT_VERSION="$(git rev-list --count HEAD)" \
  OTHER_CODE_SIGN_FLAGS="--timestamp=none" \
  -quiet build 2>&1 | { grep -v "DVTDeviceOperation" || true; }

INPUT_APP="$DERIVED/Build/Products/$CONFIG/$APP_NAME.app"
CONTROL_CENTER_BUILD="$DERIVED/Build/Products/$CONFIG/$CONTROL_CENTER.app"
for product in "$INPUT_APP" "$CONTROL_CENTER_BUILD"; do
  [ -d "$product" ] || { echo "missing build product: $product" >&2; exit 1; }
done

# A bundle is built up beside the installed one, checked, and swapped in by renaming. ditto
# into an existing bundle would merge the two, leave obsolete resources behind and break the
# seal (it once left a stale miku.svg in HAL_input). The names are hidden because Launch
# Services registers any bundle it can see and keeps the entry after the rename.
beside() { echo "$(dirname "$1")/.$(basename "$1").$2"; }

stage_bundle() {
  local source="$1" staged
  staged="$(beside "$2" staging)"
  mkdir -p "$(dirname "$staged")"
  rm -rf "$staged"
  ditto "$source" "$staged"
  codesign --verify --deep --strict "$staged"
}

swap_bundle() {
  local target="$1" staged old
  staged="$(beside "$target" staging)"
  old="$(beside "$target" old)"
  rm -rf "$old"
  if [ -d "$target" ]; then mv "$target" "$old"; fi
  if ! mv "$staged" "$target"; then
    if [ -d "$old" ]; then mv "$old" "$target"; fi
    return 1
  fi
}

# The control center ships HAL_input as a payload for its repair/update flow. Refresh it
# on every rebuild so the carried binary matches the one we just installed.
PAYLOAD="$CONTROL_CENTER_BUILD/Contents/Resources/HAL_input.zip"
rm -f "$PAYLOAD"
ditto -c -k --keepParent --sequesterRsrc "$INPUT_APP" "$PAYLOAD"
codesign --force --timestamp=none --options runtime --sign "$IDENTITY" "$CONTROL_CENTER_BUILD"

# Every build carries the same bundle ID as the installed copy, and Xcode registers what it
# builds. Launch Services can then resolve com.hal.inputmethod.HAL to a build in some
# DerivedData, and System Settings stops offering HAL under Input Sources. Same hazard for the
# control center: the menu bar opened a month-old Debug one on 2026-12-23.
echo "==> unregistering other copies"
"$LSREGISTER" -dump 2>/dev/null \
  | awk -v input="$INPUT_DEST" -v control="$CONTROL_CENTER_DEST" '
      /^path:/       { p = $0; sub(/^path:[ \t]*/, "", p); sub(/ \([0-9a-fx]+\)$/, "", p) }
      /^identifier:/ {
        if ($2 ~ /^com\.hal\.inputmethod\.HAL(Settings)?$/ && p != "" && p != input && p != control) print p
        p = ""
      }
    ' \
  | sort -u \
  | while IFS= read -r stray; do
      echo "    $stray"
      "$LSREGISTER" -u "$stray" >/dev/null 2>&1 || true
    done

echo "==> staging"
stage_bundle "$INPUT_APP" "$INPUT_DEST"
stage_bundle "$CONTROL_CENTER_BUILD" "$CONTROL_CENTER_DEST"

# The running HAL is only stopped once its successor is in place. A text field may start HAL
# again at any moment, and then it must not find the old one.
echo "==> installing $INPUT_DEST"
echo "==> installing $CONTROL_CENTER_DEST"
swap_bundle "$INPUT_DEST"
swap_bundle "$CONTROL_CENTER_DEST"
"$LSREGISTER" -f "$CONTROL_CENTER_DEST" >/dev/null 2>&1 || true

# From here to the launch there is no HAL to type with.
"$INPUT_DEST/Contents/MacOS/$APP_NAME" --quit com.hal.inputmethod.HAL com.hal.inputmethod.HALSettings

echo "==> registering input source"
"$INPUT_DEST/Contents/MacOS/$APP_NAME" --register

echo "==> launching"
/usr/bin/open -g "$INPUT_DEST"
rm -rf "$(beside "$INPUT_DEST" old)" "$(beside "$CONTROL_CENTER_DEST" old)"
for _ in {1..50}; do
  if pid="$(pgrep -nx "$APP_NAME")"; then
    version() { /usr/libexec/PlistBuddy -c "Print :$1" "$INPUT_DEST/Contents/Info.plist"; }
    echo "$APP_NAME $(version CFBundleShortVersionString) ($(version CFBundleVersion)) is running, PID $pid"
    exit 0
  fi
  sleep 0.1
done
echo "$APP_NAME is installed but did not start" >&2
exit 1
