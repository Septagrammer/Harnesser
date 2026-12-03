#!/bin/sh
set -eu
upstream="${1:?Pass a checkout of openai/codex}"
cd "$upstream/codex-rs"
cargo +1.95.0 check -p codex-app-server --lib --target aarch64-apple-ios-sim --locked
