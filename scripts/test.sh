#!/usr/bin/env bash
# Runs the tests, in the dev container (scripts/podman.sh test) against librrjl in build/native, or
# natively (CI) against RRJL_LIB. RR_TEST_BIN: the core's C++ test programs (interop, crosscheck).
#   scripts/test.sh [--repeat N] [test files...]   default: test/unit/*.jl and test/spike/*.jl, each with 1 and 4 Julia threads
# Every file runs in its own process. REPEAT=N in the environment works like --repeat N.
set -euo pipefail
cd "$(dirname "$0")/.."
repeat=${REPEAT:-1}
files=()
while [ $# -gt 0 ]; do
  case "$1" in
    --repeat) repeat=$2; shift 2 ;;
    *) files+=("$1"); shift ;;
  esac
done
[ ${#files[@]} -eq 0 ] && files=(test/unit/*.jl test/interop/*.jl test/crosscheck/*.jl test/examples/*.jl test/spike/threading.jl test/spike/client.jl test/spike/service.jl)

# Paths for Julia: on Windows (MSYS2) Julia needs C:/... paths, not /c/...
native_path() { if command -v cygpath > /dev/null; then cygpath -m "$1"; else printf '%s\n' "$1"; fi; }
RR_TEST_BIN=$(native_path "${RR_TEST_BIN:-$PWD/build/rr/test/out_reldebug/bin}")
RR_SOURCE_DIR=$(native_path "${RR_SOURCE_DIR:-$(cd .. && pwd)/robotraconteur}")
export RR_TEST_BIN RR_SOURCE_DIR
# macOS has no timeout(1)
TIMEOUT=()
if command -v timeout > /dev/null; then TIMEOUT=(timeout 600); fi
julia --version

pass=0; fail=0
for r in $(seq 1 "$repeat"); do
  for f in "${files[@]}"; do
    for t in 1 4; do
      echo "== run $r/$repeat: $f (threads=$t)"
      pidfile=$(mktemp)
      if RRJL_TEST_PIDFILE=$(native_path "$pidfile") ${TIMEOUT[@]+"${TIMEOUT[@]}"} \
          julia --project=. --threads="$t" --startup-file=no "$f"; then
        pass=$((pass + 1))
      else
        echo "FAILED: run $r $f threads=$t"
        fail=$((fail + 1))
      fi
      # a C++ server the run started and left behind (killed by the timeout): stop it by pid
      while read -r pid; do
        kill -0 "$pid" 2>/dev/null && { echo "killing leftover test server $pid"; kill -9 "$pid"; }
      done < "$pidfile"
      rm -f "$pidfile"
    done
  done
done
echo "test.sh: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
