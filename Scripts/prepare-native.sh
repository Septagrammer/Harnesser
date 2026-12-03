#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
if ! test -f Runtime/aarch64-apple-ios/libcodex_app_server.a && ! test -f Runtime/aarch64-apple-ios-sim/libcodex_app_server.a; then
  echo "Build a native runtime with Scripts/build-native.sh first." >&2
  exit 1
fi
python3 - <<'PYTHON'
from pathlib import Path
s = Path('project.yml').read_text()
s = s.replace('      - path: Resources\n        buildPhase: resources\n', '')
s = s.replace('        SWIFT_VERSION:', "        SWIFT_ACTIVE_COMPILATION_CONDITIONS: '$(inherited) HARNESSER_NATIVE'\n        'LIBRARY_SEARCH_PATHS[sdk=iphoneos*]': '$(inherited) $(PROJECT_DIR)/Runtime/aarch64-apple-ios'\n        'LIBRARY_SEARCH_PATHS[sdk=iphonesimulator*]': '$(inherited) $(PROJECT_DIR)/Runtime/aarch64-apple-ios-sim'\n        OTHER_LDFLAGS: '$(inherited) -lcodex_app_server -lc++ -liconv -lresolv -framework Security -framework CoreFoundation -framework SystemConfiguration -framework Foundation -framework UIKit -framework CoreGraphics -framework CoreText -framework AudioToolbox -framework AVFoundation -framework CoreAudio'\n        SWIFT_VERSION:")
Path('project-native.yml').write_text(s)
PYTHON
xcodegen generate --spec project-native.yml
