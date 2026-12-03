#!/bin/sh
set -eu
root="$(cd "$(dirname "$0")/.." && pwd)"
upstream="${1:?Pass a dedicated experimental checkout of openai/codex}"
target="${2:-aarch64-apple-ios-sim}"
case "$target" in
  aarch64-apple-ios|aarch64-apple-ios-sim) ;;
  *) echo "Unsupported target: $target" >&2; exit 2 ;;
esac
python3 - "$root" "$upstream" <<'PY'
from pathlib import Path
import sys
import shutil
import subprocess
root, upstream = map(Path, sys.argv[1:])
p = upstream / 'codex-rs/app-server/src/lib.rs'
s = p.read_text().split('// Diagnostic FFI only.')[0]
old = 'CodeModeHostTransport::Local => None,'
new = 'CodeModeHostTransport::Local => {\n                #[cfg(target_os = "ios")]\n                { Some(Arc::new(ios_code_mode::IosCodeModeProvider)) }\n                #[cfg(not(target_os = "ios"))]\n                { None }\n            },'
if old in s:
    s = s.replace(old, new, 1)
else:
    assert new in s, "Pinned code-mode provider boundary changed"
if 'mod ios_code_mode;' not in s:
    s += '\n#[cfg(target_os = "ios")]\nmod ios_code_mode;\n'
if 'mod ios_code_mode_probe;' not in s:
    s += '\n#[cfg(all(target_os = "ios", debug_assertions))]\nmod ios_code_mode_probe;\n'
for name in ['ios_code_mode.rs', 'ios_code_mode_bootstrap.js', 'ios_code_mode_probe.rs']:
    shutil.copyfile(root / 'Runtime' / name, upstream / 'codex-rs/app-server/src' / name)
p.write_text(s + '\n' + (root / 'Runtime/harnesser_entry.rs').read_text())
p = upstream / 'codex-rs/app-server/Cargo.toml'
s = p.read_text()
if 'crate-type = ["rlib", "staticlib"]' not in s:
    s = s.replace('[lib]\n', '[lib]\ncrate-type = ["rlib", "staticlib"]\n', 1)
if 'tokio-tungstenite' not in s.split('[dev-dependencies]')[0]:
    s = s.replace('[dependencies]\n', '[dependencies]\ntokio-tungstenite = { workspace = true }\n', 1)
dependency = '\n[target.\'cfg(target_os = "ios")\'.dependencies]\nrquickjs = { version = "=0.14.0", default-features = false, features = ["std", "bindgen"] }\n'
if 'rquickjs' not in s:
    s += dependency
p.write_text(s)
patch = root / 'Runtime/ios-cargo-lock.patch'
check = subprocess.run(['git', 'apply', '--check', str(patch)], cwd=upstream, capture_output=True)
if check.returncode == 0:
    subprocess.run(['git', 'apply', str(patch)], cwd=upstream, check=True)
else:
    subprocess.run(['git', 'apply', '--reverse', '--check', str(patch)], cwd=upstream, check=True)
PY
cd "$upstream/codex-rs"
CARGO_PROFILE_DEV_DEBUG=0 CARGO_PROFILE_DEV_INCREMENTAL=false cargo +1.95.0 build -p codex-app-server --lib --target "$target" --locked -j 4
mkdir -p "$root/Runtime/$target"
ln -sfn "$upstream/codex-rs/target/$target/debug/libcodex_app_server.a" "$root/Runtime/$target/libcodex_app_server.a"
