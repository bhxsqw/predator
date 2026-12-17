#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
GODOT_BIN="$ROOT_DIR/tools/Godot_v4.3-stable_linux.x86_64"

if [ ! -x "$GODOT_BIN" ]; then
  echo "Godot 4.3 binary not found; running scripts/setup_godot.sh..."
  bash "$SCRIPT_DIR/setup_godot.sh"
fi

exec "$GODOT_BIN" --path "$ROOT_DIR" "$@"
