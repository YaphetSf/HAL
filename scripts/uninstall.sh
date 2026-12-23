#!/usr/bin/env bash
# Take HAL off the list of input sources, stop it, and remove
# ~/Library/Input Methods/HAL_input.app.
set -euo pipefail

APP_NAME="HAL_input"
DEST="$HOME/Library/Input Methods/$APP_NAME.app"

if [ -d "$DEST" ]; then
  # Off the list first, or a text field could start HAL again in the middle of this.
  "$DEST/Contents/MacOS/$APP_NAME" --disable || true
  "$DEST/Contents/MacOS/$APP_NAME" --quit || true
  rm -rf "$DEST"
  echo "removed $DEST"
else
  echo "not installed: $DEST does not exist"
fi

# HAL hands the keys back when it quits (D30); this is for one that had to be killed.
hidutil property --set '{"UserKeyMapping":[]}' >/dev/null 2>&1 || true

echo "User data (~/Library/Application Support/HAL) is kept; delete it by hand if you want it gone."
