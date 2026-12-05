#!/bin/bash
# Builds build/Perch.app
set -euo pipefail
cd "$(dirname "$0")"

APP=build/Perch.app
BIN="$APP/Contents/MacOS/Perch"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

compile() {
  swiftc -O -swift-version 5 \
    -target "$(uname -m)-apple-macos14.0" \
    -framework AppKit -framework SwiftUI \
    "$@" Sources/*.swift -o "$BIN"
}

# Command Line Tools sometimes ship an SDK newer than their compiler understands,
# so fall back through the installed SDKs (newest first) until one builds.
if ! compile 2>build/compile.log; then
  built=0
  for sdk in $(ls -d /Library/Developer/CommandLineTools/SDKs/MacOSX[0-9]*.sdk 2>/dev/null | sort -rV); do
    if compile -sdk "$sdk" 2>build/compile.log; then
      echo "Built against $(basename "$sdk")"
      built=1
      break
    fi
  done
  if [ "$built" = 0 ]; then
    cat build/compile.log
    exit 1
  fi
fi

cp Resources/Info.plist "$APP/Contents/Info.plist"
codesign --force --sign - "$APP" >/dev/null 2>&1
echo "Built $APP"
