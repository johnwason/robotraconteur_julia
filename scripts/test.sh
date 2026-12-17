#!/usr/bin/env bash
# Runs the tests inside the dev container (scripts/podman.sh test), against librrjl in build/native.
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

export RR_TEST_BIN=${RR_TEST_BIN:-$PWD/build/rr/test/out_reldebug/bin}
export RR_SOURCE_DIR=${RR_SOURCE_DIR:-$(cd .. && pwd)/robotraconteur}
julia --version

pass=0; fail=0
for r in $(seq 1 "$repeat"); do
  for f in "${files[@]}"; do
    for t in 1 4; do
      echo "== run $r/$repeat: $f (threads=$t)"
      pidfile=$(mktemp)
      if RRJL_TEST_PIDFILE=$pidfile timeout 600 julia --project=. --threads="$t" --startup-file=no "$f"; then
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
