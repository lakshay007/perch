#!/bin/bash
# Builds Perch, installs it to ~/Applications, wires up Claude Code hooks, and launches it.
set -euo pipefail
cd "$(dirname "$0")"

./build.sh

DEST="$HOME/Applications/Perch.app"
mkdir -p "$HOME/Applications"

# Quit a running copy before replacing it.
pkill -x Perch 2>/dev/null && sleep 0.5 || true

rm -rf "$DEST"
cp -R build/Perch.app "$DEST"

"$DEST/Contents/MacOS/Perch" install-hooks
open -g "$DEST"

echo
echo "✓ Perch is running (look for the ✳ in your menu bar)."
echo "  Start a new Claude Code session (or run /hooks once in an open one) to pick up the hooks."
