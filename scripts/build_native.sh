#!/usr/bin/env bash
# Builds the native part of the Julia bindings (librrjl, with the Robot Raconteur core linked in
# statically) and installs it into PREFIX (see "Building" in README.md):
#
#   scripts/build_native.sh PREFIX        ->  PREFIX/lib/librrjl.so
#
# Then point the package at it: export RRJL_LIB=PREFIX/lib/librrjl.so. `Pkg.build` runs this
# script with PREFIX = deps/usr, where the package looks by default.
#
# Environment (all optional):
#   RR_SRC            Robot Raconteur core source checkout to build. If unset, RR_GIT_URL is
#                     cloned at RR_GIT_REF into BUILD_DIR/robotraconteur.
#   RR_GIT_URL        default https://github.com/robotraconteur/robotraconteur.git
#   RR_GIT_REF        default: RR_COMMIT of scripts/pins.sh. A tag, branch or commit.
#   BUILD_DIR         build directory, default ./build-native
#   BUILD_TYPE        CMake build type, default Release
#   JOBS              parallel jobs, default: number of CPUs
#   CMAKE_ARGS        extra arguments for both CMake projects
#   SKIP_CORE=1       reuse a core already built and installed in BUILD_DIR/core-install
#
# Needs git, CMake, a C++ compiler, Boost (date_time filesystem regex chrono atomic thread
# random program_options), OpenSSL, D-Bus, libusb and BlueZ headers, as the core itself.
set -euo pipefail

if [ $# -ne 1 ]; then
  sed -n '2,9p' "$0" >&2
  exit 2
fi
mkdir -p "$1"
PREFIX=$(cd "$1" && pwd)
JL_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=pins.sh
. "$JL_DIR/scripts/pins.sh"
BUILD_DIR=${BUILD_DIR:-$PWD/build-native}
mkdir -p "$BUILD_DIR"
BUILD_DIR=$(cd "$BUILD_DIR" && pwd)
BUILD_TYPE=${BUILD_TYPE:-Release}
JOBS=${JOBS:-$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)}
RR_GIT_URL=${RR_GIT_URL:-https://github.com/robotraconteur/robotraconteur.git}
RR_GIT_REF=${RR_GIT_REF:-$RR_COMMIT}
read -r -d '' -a EXTRA <<< "${CMAKE_ARGS:-}" || true
GEN=()
if command -v ninja > /dev/null; then GEN=(-G Ninja); fi
CORE_PREFIX=$BUILD_DIR/core-install

if [ "${SKIP_CORE:-}" != 1 ]; then
  if [ -z "${RR_SRC:-}" ]; then
    RR_SRC=$BUILD_DIR/robotraconteur
    if [ ! -d "$RR_SRC/.git" ]; then
      echo "build_native: cloning $RR_GIT_URL"
      git clone --quiet --no-checkout -- "$RR_GIT_URL" "$RR_SRC"
    fi
    # Build exactly the requested ref: a failed fetch is an error, not a fallback.
    git -C "$RR_SRC" remote set-url origin "$RR_GIT_URL"
    if ! git -C "$RR_SRC" fetch --quiet --end-of-options origin "$RR_GIT_REF"; then
      echo "build_native: could not fetch $RR_GIT_REF from $RR_GIT_URL" >&2
      exit 1
    fi
    git -C "$RR_SRC" checkout --quiet --detach FETCH_HEAD
    echo "build_native: $RR_GIT_URL $RR_GIT_REF is $(git -C "$RR_SRC" rev-parse HEAD)"
  fi
  RR_SRC=$(cd "$RR_SRC" && pwd)
  cmake -S "$RR_SRC" -B "$BUILD_DIR/core" "${GEN[@]}" "${EXTRA[@]}" \
    -DCMAKE_BUILD_TYPE="$BUILD_TYPE" -DCMAKE_INSTALL_PREFIX="$CORE_PREFIX" \
    -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
    -DBUILD_GEN=OFF -DBUILD_TESTING=OFF -DBUILD_DOCUMENTATION=OFF
  cmake --build "$BUILD_DIR/core" -j "$JOBS"
  cmake --install "$BUILD_DIR/core" --component Unspecified > /dev/null
fi

cmake -S "$JL_DIR/native" -B "$BUILD_DIR/native" "${GEN[@]}" "${EXTRA[@]}" \
  -DCMAKE_BUILD_TYPE="$BUILD_TYPE" -DCMAKE_PREFIX_PATH="$CORE_PREFIX"
cmake --build "$BUILD_DIR/native" -j "$JOBS"
mkdir -p "$PREFIX/lib"
cp "$BUILD_DIR/native/librrjl.so" "$PREFIX/lib/librrjl.so"
echo "build_native: installed $PREFIX/lib/librrjl.so"
