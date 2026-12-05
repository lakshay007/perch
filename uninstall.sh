#!/bin/bash
# Removes Perch's hooks from ~/.claude/settings.json and deletes the app.
set -euo pipefail

DEST="$HOME/Applications/Perch.app"

if [ -x "$DEST/Contents/MacOS/Perch" ]; then
  "$DEST/Contents/MacOS/Perch" uninstall-hooks
fi
pkill -x Perch 2>/dev/null || true
rm -rf "$DEST" "$HOME/Library/Application Support/Perch"
defaults delete io.github.lakshay007.perch 2>/dev/null || true
echo "✓ Perch removed"
