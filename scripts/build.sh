#!/usr/bin/env bash
# Development build, inside the dev container (scripts/podman.sh build).
#   scripts/build.sh [all|jl]    jl: reuse the core already installed in build/install
# Core: static, position independent, with RR_TESTING=ON (default) for the C++ test
# server and test clients (build/rr/test/out_reldebug/bin). librrjl: build/native.
set -euo pipefail
JL_DIR=/work/robotraconteur_julia
RR_SRC=${RR_SRC:-/work/robotraconteur}
BUILD=$JL_DIR/build
JOBS=${JOBS:-10}
BUILD_TYPE=${BUILD_TYPE:-RelWithDebInfo}
LAUNCH=(-DCMAKE_C_COMPILER_LAUNCHER=ccache -DCMAKE_CXX_COMPILER_LAUNCHER=ccache)

if [ "${1:-all}" != jl ]; then
  cmake -S "$RR_SRC" -B "$BUILD/rr" -G Ninja "${LAUNCH[@]}" \
    -DCMAKE_BUILD_TYPE="$BUILD_TYPE" -DCMAKE_INSTALL_PREFIX="$BUILD/install" \
    -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DBUILD_GEN=ON -DBUILD_TESTING="${RR_TESTING:-ON}" -DBUILD_DOCUMENTATION=OFF
  cmake --build "$BUILD/rr" -j "$JOBS"
  cmake --install "$BUILD/rr" --component Unspecified > /dev/null
fi

cmake -S "$JL_DIR/native" -B "$BUILD/native" -G Ninja "${LAUNCH[@]}" \
  -DCMAKE_BUILD_TYPE="$BUILD_TYPE" -DCMAKE_PREFIX_PATH="$BUILD/install"
cmake --build "$BUILD/native" -j "$JOBS"
echo "build.sh: librrjl in $BUILD/native"
