#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
binary="${1:-/opt/homebrew/bin/codex}"
test -f "$binary"
cp -L "$binary" Resources/codex
chmod 755 Resources/codex
xcrun vtool -show-build Resources/codex
xcodegen generate
