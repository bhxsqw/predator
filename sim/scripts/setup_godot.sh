#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"
TOOLS_DIR="$ROOT_DIR/tools"
GODOT_BIN="$TOOLS_DIR/Godot_v4.3-stable_linux.x86_64"

if [ -x "$GODOT_BIN" ]; then
  echo "Godot 4.3 already installed at $GODOT_BIN"
  "$GODOT_BIN" --version
  exit 0
fi

mkdir -p "$TOOLS_DIR"
cd "$TOOLS_DIR"
curl -fSL --retry 3 -o Godot_v4.3-stable_linux.x86_64.zip \
  "https://github.com/godotengine/godot/releases/download/4.3-stable/Godot_v4.3-stable_linux.x86_64.zip"
unzip -o Godot_v4.3-stable_linux.x86_64.zip
rm -f Godot_v4.3-stable_linux.x86_64.zip
chmod +x "$GODOT_BIN"
"$GODOT_BIN" --version
