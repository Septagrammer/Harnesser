#!/bin/sh
# Functional verification only: Mac results do not establish iPhone memory/energy use.
set -eu
repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
manifest=${1:-"$repo/Sources/LocalModelManifest.json"}
test_root=${HARNESSER_LOCAL_TEST_ROOT:-/private/tmp/HarnesserLocalRegression}
mkdir -p "$test_root"
python3 - "$repo" "$test_root" <<'PY'
import json, sys
from pathlib import Path
repo, root = map(Path, sys.argv[1:])
sources = ['Sources/AgentTools.swift', 'Sources/AssistantContext.swift', 'Sources/ModelCatalog.swift', 'Sources/VaultIndex.swift', 'Sources/CloudVault.swift', 'Sources/LocalAgent.swift', 'Sources/LocalPhotoContext.swift', 'Sources/Note.swift', 'Sources/VaultStore.swift', 'Sources/VaultTools.swift', 'Tests/LocalAgentMac/Harness.swift']
spec = '''name: LocalAgentRegression
options:
  deploymentTarget:
    macOS: '14.0'
packages:
  MLXLM:
    url: https://github.com/ml-explore/mlx-swift-lm
    exactVersion: 2.31.3
targets:
  LocalAgentRegression:
    type: tool
    platform: macOS
    sources:
'''
spec += ''.join('      - path: ' + json.dumps(str(repo / source)) + '\n' for source in sources)
spec += '''    dependencies:
      - package: MLXLM
        product: MLXLLM
      - package: MLXLM
        product: MLXVLM
      - package: MLXLM
        product: MLXLMCommon
    settings:
      base:
        SWIFT_VERSION: '6.0'
'''
(root / 'project.yml').write_text(spec)
PY
xcodegen generate --spec "$test_root/project.yml"
resolved="$test_root/LocalAgentRegression.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
mkdir -p "$resolved"
cp "$repo/Harnesser.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" "$resolved/Package.resolved"
# MLX's CudaBuild package plugin is inactive on macOS (reviewed with pinned 2.31.3).
xcodebuild build -project "$test_root/LocalAgentRegression.xcodeproj" -scheme LocalAgentRegression \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$test_root/Derived" \
  -skipPackagePluginValidation > "$test_root/build.log" 2>&1 || { tail -60 "$test_root/build.log"; exit 1; }
"$test_root/Derived/Build/Products/Debug/LocalAgentRegression" "$manifest" "$test_root"
