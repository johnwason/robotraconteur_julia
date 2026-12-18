#!/usr/bin/env bash
# Build/run helper. All builds run in podman.
#   scripts/podman.sh core             clone or update the pinned core in .deps/robotraconteur (network, host)
#   scripts/podman.sh image            build the dev image (network)
#   scripts/podman.sh build [all|jl]   build the core (with its C++ test programs) and librrjl
#   scripts/podman.sh test [args..]    run tests (no network); see scripts/test.sh
#   scripts/podman.sh shell [cmd..]    shell in the container (no network)
# The core checkout .deps/robotraconteur is mounted read-only (RR_SRC_DIR overrides its location).
# The ccache and Julia depot live in the rr-julia-cache volume.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RR_SRC_DIR="${RR_SRC_DIR:-$HERE/.deps/robotraconteur}"
IMAGE="${RRJL_IMAGE:-localhost/rr-julia-dev:latest}"
# shellcheck source=pins.sh
. "$HERE/scripts/pins.sh"

image() {
  podman build -t "$IMAGE" \
    --build-arg JULIA_VERSION="$JULIA_VERSION" --build-arg JULIA_SHA256="$JULIA_SHA256" \
    --build-arg JULIA_URL="$JULIA_URL" \
    -f "$HERE/docker/Dockerfile.dev" "$HERE/docker"
}

core() {
  [ -d "$RR_SRC_DIR/.git" ] || git clone --quiet --no-checkout -- "$RR_REPO" "$RR_SRC_DIR"
  git -C "$RR_SRC_DIR" fetch --quiet origin "$RR_COMMIT"
  git -C "$RR_SRC_DIR" checkout --quiet --detach "$RR_COMMIT"
  echo "podman.sh: $RR_SRC_DIR at $(git -C "$RR_SRC_DIR" rev-parse HEAD)"
}

check_core() {
  local head
  if [ ! -d "$RR_SRC_DIR/.git" ]; then
    echo "podman.sh: no core checkout in $RR_SRC_DIR; run scripts/podman.sh core" >&2
    exit 1
  fi
  head=$(git -C "$RR_SRC_DIR" rev-parse HEAD)
  if [ "$head" != "$RR_COMMIT" ]; then
    echo "podman.sh: core checkout $RR_SRC_DIR is at $head, pinned $RR_COMMIT (scripts/podman.sh core)" >&2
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
  core)  core ;;
  image) image ;;
  build) check_core; run none "scripts/build.sh $*" ;;
  test)  check_core; run none "scripts/test.sh $*" ;;
  shell) run none "${*:-bash}" ;;
  *) echo "unknown command $cmd" >&2; exit 2 ;;
esac
