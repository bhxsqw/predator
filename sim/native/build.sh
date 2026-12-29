#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VAPF_INC="${VAPF_INC:-$SCRIPT_DIR/include}"

mkdir -p "$SCRIPT_DIR/bin"
g++ -O3 -std=c++20 -shared -fPIC -Wall -Wextra -Wno-deprecated-enum-enum-conversion \
  -I"$SCRIPT_DIR/include" \
  -I"$VAPF_INC" \
  -I/usr/include/eigen3 \
  -I/usr/include/opencv4 \
  "$SCRIPT_DIR/rmuc_native.cpp" \
  -o "$SCRIPT_DIR/bin/librmuc_native.so" \
  -lopencv_calib3d -lopencv_core -lGL -lrt -ldl

# Register the optional Linux extension only after the library builds. A fresh
# checkout can run on Windows or without native dependencies.
cp "$SCRIPT_DIR/rmuc_native.gdextension.in" "$SCRIPT_DIR/bin/rmuc_native.gdextension"
ls -lh "$SCRIPT_DIR/bin/librmuc_native.so"
