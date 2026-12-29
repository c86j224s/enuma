#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="/opt/homebrew/opt/rustup/bin:$HOME/.cargo/bin:/opt/homebrew/bin:$PATH"

FRB_VERSION="2.13.0"

if ! command -v flutter_rust_bridge_codegen >/dev/null 2>&1; then
  echo "flutter_rust_bridge_codegen not found; installing v${FRB_VERSION}..."
  cargo install "flutter_rust_bridge_codegen@${FRB_VERSION}" --locked
fi

cd "$ROOT_DIR/app"
flutter_rust_bridge_codegen generate
echo "Bridge generation complete."
