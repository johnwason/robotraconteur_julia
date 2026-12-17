#!/usr/bin/env bash
# Build/run helper. All builds run in podman.
#   scripts/podman.sh image            build the dev image (the only step with network)
#   scripts/podman.sh build [all|jl]   build the core (with its C++ test programs) and librrjl
#   scripts/podman.sh test [args..]    run tests (no network); see scripts/test.sh
#   scripts/podman.sh shell [cmd..]    shell in the container (no network)
# Upstream robotraconteur/ is mounted read-only (RR_SRC_DIR overrides its location).
# The ccache and Julia depot live in the rr-julia-cache volume.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
RR_SRC_DIR="${RR_SRC_DIR:-$ROOT/robotraconteur}"
IMAGE="${RRJL_IMAGE:-localhost/rr-julia-dev:latest}"
# shellcheck source=pins.sh
. "$HERE/scripts/pins.sh"

image() {
  podman build -t "$IMAGE" \
    --build-arg JULIA_VERSION="$JULIA_VERSION" --build-arg JULIA_SHA256="$JULIA_SHA256" \
    --build-arg JULIA_URL="$JULIA_URL" \
    -f "$HERE/docker/Dockerfile.dev" "$HERE/docker"
}

check_core() {
  local head
  head=$(git -C "$RR_SRC_DIR" rev-parse HEAD)
  if [ "$head" != "$RR_COMMIT" ]; then
    echo "podman.sh: core checkout $RR_SRC_DIR is at $head, pinned $RR_COMMIT" >&2
    exit 1
  fi
}

run() {
  local net="$1"; shift
  podman image exists "$IMAGE" || image
  podman volume exists rr-julia-cache || podman volume create rr-julia-cache >/dev/null
  podman run --rm -i $( [ -t 0 ] && echo -t ) \
    --network="$net" \
    --userns=keep-id ${RRJL_PODMAN_ARGS:-} \
    -e HOME=/tmp/home -e JOBS="${JOBS:-10}" \
    $(for v in BUILD_TYPE RR_TESTING REPEAT JULIA_NUM_THREADS; do [ -n "${!v:-}" ] && echo "-e $v=${!v}"; done) \
    -v "$RR_SRC_DIR:/work/robotraconteur:ro,Z" \
    -v "$HERE:/work/robotraconteur_julia:Z" \
    -v rr-julia-cache:/cache \
    "$IMAGE" bash -c 'mkdir -p $HOME /cache/ccache /cache/julia-depot; '"$*"
}

cmd="${1:-build}"; shift || true
case "$cmd" in
  image) image ;;
  build) check_core; run none "scripts/build.sh $*" ;;
  test)  run none "scripts/test.sh $*" ;;
  shell) run none "${*:-bash}" ;;
  *) echo "unknown command $cmd" >&2; exit 2 ;;
esac
