#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
g++ -O3 -march=native -fopenmp -shared -fPIC rmuc_spatial_v10.cpp -o librmuc_spatial_v10.so
echo "Built $(pwd)/librmuc_spatial_v10.so"
