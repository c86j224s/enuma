#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"

cd "$ROOT_DIR"
echo "=== [1/4] cargo clippy --all-targets -- -D warnings ==="
cargo clippy --all-targets -- -D warnings

echo "=== [2/4] cargo test ==="
cargo test

echo "=== [3/4] cargo test --release bench_smoke ==="
cargo test --release bench_smoke

echo "=== [4/4] flutter analyze && flutter test ==="
cd "$ROOT_DIR/app"
flutter analyze
flutter test

echo "All 4 verification gates passed."
