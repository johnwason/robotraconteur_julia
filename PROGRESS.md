# Progress

## Status

**Phase 2 is in progress.** The user said go on 2026-12-16. Phase 1 (the feasibility spike) is complete; its
report is below.

| Phase 2 milestone | Status | Evidence |
|---|---|---|
| 1. Pack and unpack every data type | done | `test/unit/test_pack.jl`: 215 checks, in Julia and through a Julia service over `rr+intra` |
| 2. Every member type, client and service, plus broadcasters | done (Julia to Julia; C++ peers in M4) | `test/unit/test_members.jl`: every member kind between two nodes over `rr+intra` |
| 3. Subscriptions, discovery, security, timers, logging, JSON codec | done | `test/unit/test_json_codec.jl` (port of `test_json_codec.py`, pulled types with two nodes), `test_node.jl` (timers, node time, log handler, password auth), `test_subscription.jl` (discovery and subscriptions over `rr+intra`) |
| 4. Interop and crosscheck tests | done | `test/interop/test_interop.jl`: the ports of `ServiceTestClient` 1–3 against the C++ `robotraconteur_test_server` (483 checks). `test/crosscheck/test_crosscheck.jl`: the Julia ports of `ServiceTest` 1–3 (`test/support/services`) over TCP, against the C++ programs `robotraconteur_test_service`, `_service2` and `_service3` (all gtest cases pass) and against the Julia client ports (245 checks) |
| 5. Reynard, packaging, README, CI | done, except CI never ran (no remote, by rule) | `test/examples/test_reynard.jl` (13 checks over TCP); `scripts/build_native.sh` and `deps/build.jl` (`Pkg.build`); `README.md`; `.github/workflows/ci.yml` (written, not run) |

### Value mapping (milestone 1)

| RR type | Julia |
|---|---|
| numeric scalar | `Float64`, `Float32`, `Int8`…`UInt64`, `ComplexF64`, `ComplexF32`, `Bool`. Packing converts exactly (`InexactError` otherwise). |
| `T[]`, `T[n]`, `T[n-]` | `Vector{T}`, with lengths checked |
| `T[*]`, `T[m,n]` | `Array{T,N}`, column-major, no transpose (one `memcpy`) |
| string | `String` (UTF-8, NULs allowed) |
| structure | `RRStructure(type; fields...)` with property access; `nothing` for null. NamedTuples, Dicts and any object with the field properties also pack. |
| pod | `RRPod`; `pod[]` is `Vector{RRPod}`, `pod[*]` is `Array{RRPod,N}` |
| namedarray | `RRNamedArray{T} <: AbstractVector{T}` over the flat data, with field access (nested namedarrays, array fields). Arrays are `Vector`/`Array` of them. A flat numeric vector, a NamedTuple or a Dict of fields also pack. |
| enum | `Int32`; a `Symbol` or `String` value name also packs |
| `T{list}`, `T{int32}`, `T{string}` | `Vector{Any}`, `Dict{Int32,Any}`, `Dict{String,Any}`; `nothing` for null |
| varvalue | Unpacks to `VarValue(data, "type")`. Packing infers the type from the Julia type (`Int16[1,2]` is `int16[]`, `2.5` is `double[]`, a `Vector` of other values is `varvalue{list}`), or takes a `VarValue`. |

Definitions: `librrjl` dumps each service definition as tab-separated lines with every named type resolved
(`native/src/defs.cpp`). Julia parses each one once per node or client (`TypeContext`, `src/types.jl`), so packing
needs no ccall per type lookup.

| Step | Status | Evidence |
|---|---|---|
| 1. Image and core build | done | `scripts/podman.sh image`; `scripts/podman.sh build` (core static, `RR_TESTING=ON`, 75 test programs including `robotraconteur_test_server`) |
| 2. Threading spike | done | `test/spike/threading.jl` |
| 3. Client spike | done | `test/spike/client.jl` against the C++ test server |
| 4. Service spike | done | `test/spike/service.jl`: three nodes in one process, TCP and intra |
| 5. Write-up and report | done | this file |

**Repeatability:** `scripts/podman.sh test --repeat 5` gave `test.sh: 30 passed, 0 failed`. That is the 3 spike files,
each run with `--threads=1` and `--threads=4`, 5 times. Every run used `--network=none`, on 2026-12-16.

## Phase 1 report

### Architecture (CLAUDE.md D1–D10)

This is option (c), the Lua-style design.
- **`librrjl`** (`native/`): a shared library with a C API (`native/include/rrjl.h`, 53 exported `rrjl_*`
  symbols and nothing else, enforced by a version script). It links the static core.
  - It holds its own `DynamicStub`, `StubFactory` and `HostSkel` on the core API, modeled on
    `robotraconteur_lua`. No SWIG, no CxxWrap, no `Wrapped` layer.
  - Nodes are explicit, and `native/` never uses the singleton (grep-checked).
- **Julia** (`src/`) calls the library with `@ccall`. Julia also does all the packing (D9). The native side only
  exposes `MessageElement` handles and type information from the robdef.
- **Threads:**
  - Core threads only post to a native queue, and wake Julia with `uv_async_send` on a `Base.AsyncCondition`.
  - One drainer task empties the queue.
  - Blocking calls are async core ops plus `take!` on a `Channel`.
  - Service requests and event listeners each run in their own Julia task, and requests are answered with
    `ServiceSkel::EndAsyncCall*`.

### What worked

- **Threading** (both thread counts, every run):
  - 4 native threads posted 100,000 events while 2 tasks allocated and called `GC.gc(false)` in a loop, and a
    third called `GC.gc(true)` every 5 ms.
  - No loss, per-thread order kept, no deadlock (watchdog), no crash.
  - **Throughput:** 3.7–4.2 M events/s with no GC churn, the same with 1 or 4 Julia threads.
  - Under the deliberate GC stress, 100k events took about 0.75 s with 1 thread and about 6.5 s with 4.
    The 4-thread time is the cost of the constant stop-the-world collections, not of the queue.
  - Closing the queue while 4 threads were posting (about 200 M posts refused) is clean.
- **Client**, against the C++ `robotraconteur_test_server`, with values from the core's `test_vectors.bin`:
  - read and write `d1` (scalar), including the server's rejection of a wrong value as an `RRError`;
  - read and write `d2` (`double[]`), and also `i16_2` and `u64_2`;
  - functions `func3`, `meaning_of_life` and `func_errtest` (the error reaches Julia with its message);
  - an exact-conversion error (`InexactError`);
  - event `ev1`, received in a listener task;
  - 50 concurrent blocking calls from `Threads.@spawn` tasks;
  - disconnect.
- **Service:** a Julia `mutable struct` served from an inline robdef, called from a second node over loopback TCP
  and from a third node over `rr+intra`.
  - `double`, `double[]` and `string` (UTF-8) properties; `int32`, `double[]` and `void` functions.
  - The skel enforces read-only properties.
  - Handler errors reach the client.
  - 200 concurrent requests.
  - **A handler that makes a blocking RR call while serving a request** (a relay to the same service). This works
    because each request runs in its own task while the drainer keeps delivering completions. Lua cannot do this:
    it detects the case and raises an error.
  - Closing the service, and then shutting down its node, while a client is connected gives `RRError`s on the
    client, not a crash.

### Findings that shape Phase 2

1. **World age.** A long-lived task runs in the world age it started in. So the drainer, started before the user
   defined their callbacks, failed with "method too new". The fix is one `Base.invokelatest(drain, d)` per wake,
   not per event. Tasks spawned from inside it inherit the latest world. (`src/dispatch.jl`, `drain_loop`)
2. **Starvation.** While the queue never empties, the drainer never yields. A busy producer then starves every
   other task on that thread: the first close-under-load test drained all 200 M events before its own `close`
   could run. The drainer now yields every 256 events (`DRAIN_BATCH`).
3. **`@ccall gc_safe=true`** works in 1.13. `shutdown(node)` uses it, so a shutdown that waits for core threads
   does not stall GC on other Julia threads.
4. **`cglobal(:uv_async_send)`** resolves from the Julia runtime on Linux. It still needs a check on macOS and
   Windows.

### Estimated size of the full binding

| Part | Spike | Full binding (estimate) | Basis |
|---|---|---|---|
| C++ (`native/`) | ~1,580 lines | 5,000–6,000 | Lua's C++ is ~9,600 lines, but about a third of it is Lua-specific marshalling and guards, which moves to Julia here |
| Julia runtime (`src/`) | ~600 lines | 5,000–7,000 | Ruby's runtime (`lib/`) is ~7,200 lines, packing included |
| Tests | ~450 lines | 4,000–6,000 | ports of `ServiceTestClient` 1–3, `ServiceTest` 1–3 and `test_json_codec.py` |

That is roughly 15k lines, comparable to the Ruby and Lua efforts. The C API stays narrow, because packing lives in
Julia.

### Blockers

None for Phase 2. Risks and open items:
- **Packaging** is a build from source: `Pkg.build` runs `scripts/build_native.sh` (clones the pinned core,
  builds it static, then `librrjl`). A registered package would need the library as a JLL artifact
  (BinaryBuilder).
- **CI is untested:** `.github/workflows/ci.yml` mirrors the Ruby repo's jobs, but this repo has no remote, so
  it never ran.
- **Pod and namedarray memories** are served and read natively as raw bytes (`native/src/memory.cpp`),
  with element sizes estimated as RobotRaconteurGen does.
- **Service pipes and wires** have modes: all endpoints together (`ServicePipe`), per connection
  (`PipeServer`, `WireServer`), and broadcasters (`PipeBroadcaster` with a backlog, `WireBroadcaster`).
- **Callbacks to clients** go to the endpoint of the current request (`current_endpoint()`) or one given
  explicitly; the service has no list of connected clients yet (needs a service listener).
- **Discovery** is tested only over `rr+intra`, whose discovery stays in the process. TCP and local discovery
  use the same native path but are not tested (no network in tests, by rule).
- **Generators abandoned by a client** are dropped by the core's idle cleanup; the Julia side is told through an
  `RRJL_STREAM_GENERATOR_RELEASED` event from the native destructor.
- **Request teardown:** a request dropped after its node shut down is answered from its destructor, through a
  stale endpoint. The shutdown test passes this path, but it has not run under sanitizers. Add ASan and TSan in
  Phase 2, as Lua does.
- **Objrefs are a native registry (D5)**, so a service cannot create indexed objrefs on first request. The test
  services register the indexes the client tests use.
- **The library path** (`librrjl`) is a `const` (`RRJL_LIB`, then `deps/usr/lib`, then `build/native`), fixed
  when the package is precompiled. The README says to clear the cache or use `--compiled-modules=no` after
  changing `RRJL_LIB`.

## Decisions and plan changes

- 2026-12-16: the user chose architecture (c) (`CLAUDE.md` D1), with all of Phase 1 in the first session.
- 2026-12-16: core pin `ef48663f`. Upstream master was checked with `git ls-remote` on this date and is still
  `ef48663f`, so the build uses the read-only sibling checkout, with no clone.
- 2026-12-16: Julia 1.13.5 is the newest stable release in `versions.json`. It is pinned with its sha256.
- 2026-12-16: the drainer calls `invokelatest` once per wake, and yields every 256 events (findings 1 and 2
  above).
- 2026-12-16: the core never sends a broadcaster's initial wire value to a new client (it goes out before the
  connect reply and is dropped). The client peeks once after connecting, as Lua does
  (`robotraconteur_lua/docs/upstream-proposals/wire-initial-value-before-connect-reply.md`). Seen with core trace
  logging: "Received packet for unconnected wire". Milestone 3 moved the peek into the stub's wire client
  (`PeekingWireClient::CreateNewWireConnection`, called after the connect reply), so the core's wire
  subscriptions get the value too: without it, `test_subscription.jl` never saw the initial value.
  `connect_wire` still waits for its own peek, so the value is there when it returns.
- 2026-12-16: subscription paths are relative to the root in Julia (`"child"`); the core's form is `"*.child"`,
  and a path given without the prefix silently never connects.
- 2026-12-16: `ServiceSkel::Init` does not create wire and pipe servers (generated skels do), so `HostSkel::Init`
  calls `InitWireServers` and `InitPipeServers` itself.
- 2026-12-16: client memory accesses are synchronous core requests, so they run on a pool thread and complete as
  ops. Julia never blocks inside `ccall` (D3).
- 2026-12-16: service handlers and event listeners each run in their own task, not in the drainer. This allows
  blocking RR calls inside handlers. It is a deliberate improvement over Lua, which forbids them.

- 2026-12-17: a client monitor lock is held on a dedicated thread per lock. The core's
  `ClientContext::MonitorEnter` locks the stub's `RRMutex`, and `MonitorExit` must run on the thread that entered.
- 2026-12-17: service monitor locks are native (`HostMonitorObject`, a mutex and condition) and opt-in per object
  (`ServiceObject(...; monitor_lockable = true)`). The core finds the interface with a `dynamic_cast`, and the C++
  test `MonitorEnterFailureReleasesStubLock` needs `testroot` not to be lockable while `sub1` is.
- 2026-12-17: `HostSkel` overrides `IsRequestNoLock` from the member modifiers, as SWIG's `WrappedServiceSkel`
  does (the base returns false, so `[nolock]` members failed under an object lock).
- 2026-12-17: setting a wire or pipe listener posts a notification at once if a value or packets are already
  waiting. A service connection's first packet arrives before Julia sees the connection, so without it the C++
  `TestPipes` received nothing and `TestWires` hung.
- 2026-12-17: a service generator remembers a Close or Abort: a later Next raises StopIteration or
  OperationAborted (C++ `GeneratorsTest`). An impl may define `RobotRaconteur.abort`.
- 2026-12-17: struct constants are written as type "struct" in the parsed definitions, instead of being resolved
  (they made every `TestService3` client fail with "could not resolve named type struct").

- 2026-12-17: the Julia `WireBroadcaster` replaces the core's connect callback. The core's
  `ConnectionConnectedBase` sends the stored out value uncopied even with `copy_element`, and the TCP string
  table then encodes it in place: a struct wire's later peeks and connections failed with "Invalid local string
  table code", and the client dropped the connection. Found by the Reynard test (struct wire over TCP); intra
  hides it. Write-up: `docs/upstream-proposals/wire-broadcaster-connect-copy.md`.
- 2026-12-17: the same bug in subscriptions. `SetOutValueAllBase` and `AsyncSendPacketAllBase` pass one element
  to every connection, so with two services over TCP or local, the second one got an encoded element.
  `set_out_value_all` and `send_packet_all` now loop over the core's send iterators with one copy each, as the
  MATLAB binding does (the pipe iterator applies the send backlog too). Shown by
  `test/unit/test_subscription_local.jl`: without the fix 3 of 9 checks pass and a wire connection drops;
  with it 12 of 12. That test needed `start_local_server` and `enable_local_discovery` (local discovery is a
  watch on the run directory, not the network): a by-type subscription finds services only by discovery, and
  intra does not encode. Upstream fixes for both bugs are on the branch `wire-broadcaster-connect-copy` of the
  user's core checkout `~/RobotRaconteur2/robotraconteur` (commits `3db11ed7`, `2cd564fd`; function bodies
  only, and the exported symbols of the shared library are identical to master's).
- 2026-12-18: core pin moved from `ef48663f` to master `1e909a3e`, which has both copy fixes (PR #540), at the
  user's request; the two workarounds are removed (`CopyingWireBroadcaster` is back to setting
  `copy_element`, and subscriptions call the core's `SetOutValueAllBase` and `AsyncSendPacketAllBase`). The
  sibling `../robotraconteur` stays at `ef48663f` for the Ruby repo, so the core is now a clone in
  `.deps/robotraconteur` (`scripts/podman.sh core`), as `CLAUDE.md` planned for a pin move.
- 2026-12-17: packaging is a build from source (`scripts/build_native.sh`, run by `Pkg.build`), as the Ruby
  repo's user build. A JLL artifact is left for a later, non-experimental tier.

## Next

Phase 2 is complete except that CI has never run. Open items, by value:
- The library path fixed at precompile bit the dev loop: a `podman.sh shell` run with `RRJL_LIB=/tmp/...`
  left a precompile cache in the `rr-julia-cache` volume that every later run reused, and all 26 test runs
  failed to load the library. Cleared by deleting `compiled/v1.13/RobotRaconteur` in the volume. Worth a
  check in `__init__` that names the cause, or a library path chosen at load time.
- Move `actions/checkout` off v4.4.0: GitHub warns that its Node.js 20 runtime is deprecated.
- ASan and TSan runs of the suite (the request teardown path, see Blockers).
- Lazy objrefs (a host callback for `GetSubObj`, which the core calls synchronously).
- An intermittent failure in `test/unit/test_subscription.jl` "by URL": a subscribed wire (`state` at line 76,
  or the child's `count` at line 90) gets no initial value within 10 s. Seen in 2 of 82 runs on 2026-12-17/18,
  at 1 and 4 threads; 0 of 20 on the commit before the subscription copy fix, which at that rate is likely
  chance (the failing step reads, and the fix only changes sending). Suspect the initial-value peek
  (`PeekingWireClient`) racing the subscription's wire connection. Not yet investigated.

## Session log

### 2026-12-20: core pin moved to the v1.4.0 release

- Pin `e1e423a4ccebfba22c4548763ca777ccdda6314e` (release `v1.4.0`) in `scripts/pins.sh`, CI and `CLAUDE.md`.
  1.4.0 adds the JSON codec fixes (#534, #546), service definition hardening (#548, #551) and the shutdown
  and subscription race fixes (#541, #542, #553). No binding changes were needed.
- Verified: `scripts/podman.sh core` cloned the pin into `.deps/robotraconteur`, then `podman.sh build` and
  `podman.sh test`: 26 passed, 0 failed, with 1 and 4 threads.

### 2026-12-18 (session 1, continued): core pin moved to the fixed master

- Pin `1e909a3e967d628ff3ba3d8ca4a765d25d061f01` (upstream master, `git ls-remote`, with PR #540) in
  `scripts/pins.sh`, CI and `CLAUDE.md`; `scripts/podman.sh core` clones it into `.deps/robotraconteur`.
- Removed the wire broadcaster connect-callback workaround and the per-connection loop in subscriptions.
- Evidence: `scripts/podman.sh build` (core rebuilt at the new pin), then `scripts/podman.sh test`: 26 of 26
  (the Reynard struct wire over TCP and `test_subscription_local.jl` exercise the core's fixes directly).

### 2026-12-18 (session 1, continued): GitHub, and CI on Linux, macOS and Windows

- At the user's request: remote `origin` (https://github.com/johnwason/robotraconteur_julia) and pushed `main`.
  The user then asked for Windows and macOS CI, with no podman in CI.
- CI builds natively with `scripts/build_native.sh` and tests with `scripts/test.sh`. Linux builds the core
  with its C++ test programs (needs `libgtest-dev`) and runs everything. macOS 15 (Homebrew Boost and OpenSSL)
  and Windows 2022 (MSYS2 UCRT64 GCC, static Boost and GCC runtime, the official Julia) run the unit,
  example and spike tests. A Windows step checks that `librrjl.dll` imports no MinGW or Boost DLL.
- Portability changes: the library name per platform (`Base.Libc.Libdl.dlext`), `PREFIX_PATH` and
  `CORE_CMAKE_ARGS` in `build_native.sh`, Windows paths and an optional `timeout` in `test.sh`. No source change
  was needed for macOS or Windows.
- Evidence: run 50348959570, all four jobs green. Linux: 26 of 26 test runs (interop and crosscheck
  included); macOS and Windows: 20 of 20 each (run 50342269995 for the logs checked; same results on the
  green run's jobs).

### 2026-12-18 (session 1, continued): copy per connection in subscriptions

- Found by reviewing the core after the broadcaster fix: subscription send-to-all shares one element across
  connections (see "Decisions and plan changes"). Fixed in `native/src/subscription.cpp` with the send
  iterators. Added `start_local_server`, `enable_local_discovery` and `test/unit/test_subscription_local.jl`.
- Evidence, all in podman with `--network=none`: the new test fails without the fix (3 of 9 checks, a wire
  connection drops) and passes with it, 30 of 30 runs (`--repeat 15`, 1 and 4 threads). Full suite: 25 of 26,
  the one failure being the intermittent subscription test above; `test_subscription.jl --repeat 30`: 60 of 60.
- At the user's request, the core fixes are on the branch `wire-broadcaster-connect-copy` in
  `~/RobotRaconteur2/robotraconteur` (`3db11ed7`, `2cd564fd`), required to keep the ABI: function bodies only.
  Shared `libRobotRaconteurCore.so` from master and from the branch, built in podman: identical exported
  symbols (16158). The core's own tests were not run on the branch.

### 2026-12-17 (session 1, continued): Phase 2 milestone 5
- The Reynard example (`examples/reynard_the_robot`) and its test; `scripts/build_native.sh`, `deps/build.jl`,
  the library lookup order; `README.md`; `.github/workflows/ci.yml`.
- Found by the Reynard test: the core's broadcaster connect path encodes the stored out value in place (see
  Decisions). Worked around natively; upstream write-up in `docs/upstream-proposals`.
- Verified: `scripts/podman.sh test`: 24 passed, 0 failed (12 files, 1 and 4 threads). The user build in the
  dev container, offline: `RR_SRC=/work/robotraconteur scripts/build_native.sh /tmp/rrjl` built the core and
  `librrjl` (`nm -D`: no exports but `rrjl_*`), and `test_reynard.jl` with `RRJL_LIB=/tmp/rrjl/lib/librrjl.so`
  passed 13 checks. The clone path of the script and the CI workflow need the network and were not run.

### 2026-12-17 (session 1, continued): Phase 2 milestone 4
- Interop: the ports of `ServiceTestClient` 1–3 (`test/support/clienttests`) against the C++ test server. Added
  for them: object and monitor locks, service attributes, `get_constants`, pod and namedarray memories, error
  sub names and params.
- Crosscheck: ports of `ServiceTest` 1–3 (`test/support/services`), with service wire and pipe connection
  modes, `PipeBroadcaster`, packet acks, service attributes, the service-side object lock, monitor-lockable
  objects and nolock members.
- Verified: `scripts/podman.sh test test/crosscheck/test_crosscheck.jl` passed at 1 and 4 threads (245 checks
  each, the three C++ programs green); `test_interop.jl` 483 checks at 1 and 4 threads;
  `test_stream_modes.jl` 10 checks at 1 and 4 threads. Full suite `scripts/podman.sh test`: 22 passed, 0 failed
  (11 files, 1 and 4 threads).

### 2026-12-16 (session 1, continued): Phase 2 milestone 3
- JSON codec (`JsonCodec`, options as properties, pulled service types), timers (coalesced, a tick is skipped
  while the handler runs), log handler and level, node time, password authentication with `SecurityPolicy` and
  `current_user()`, subscriptions (by URL and by type, connect/disconnect/failed listeners, default client,
  wire and pipe subscriptions, objref paths) and discovery (`find_service_by_type`, `find_node_by_name`).
- Found by the tests: the broadcaster initial-value drop also hits the core's wire subscriptions (fixed in the
  stub's wire client); timer handlers piled up as tasks (fixed by skipping busy ticks); an anonymous connect to a
  `requirevaliduser` service succeeds and only its requests fail.
- Verified: `scripts/podman.sh test --repeat 3` gave 48 passed, 0 failed (8 files, 1 and 4 threads).
  `nm -D` shows only `rrjl_*` exports.

### 2026-12-16 (session 1, continued): Phase 2 milestone 2
- Native: service objects with an objref registry (replacing a child releases its service path), events and
  callbacks from services, client callbacks (bounded pool-thread wait, D5), wires and pipes on both sides with
  coalesced stream events, numeric memories, generators on both sides, `rrjl_node_set_log_level`.
- Julia API: `ServiceObject`, `set_objref`/`get_objref`, `send_event`, `set_callback`/`call_callback`,
  `connect_wire`/`connect_pipe`, `WireBroadcaster`, `WireUnicastReceiver`, `ServicePipe`, peek and poke,
  `get_memory`/`set_memory` with range indexing, `call_generator`/`RRGenerator`.
- Found by the tests: the core's skel base does not init wire servers; the broadcaster initial-value drop; the
  objref release notice is async, so a client may briefly still reach a removed child (the test waits for it).
- Verified: `scripts/podman.sh test --repeat 3` gave 30 passed, 0 failed (5 files, 1 and 4 threads).
  `nm -D` shows only `rrjl_*` exports.

### 2026-12-16 (session 1, continued): Phase 2 milestone 1
- Packer for every value type, and definition dumps. Fixes found by the tests: `DataCount` is stale on local
  elements (the header now uses the array size), and registering a robdef did not verify it (it now runs
  `VerifyServiceDefinitions`).
- Verified: `scripts/podman.sh test` gave 8 passed, 0 failed (the unit test and the spikes, with 1 and 4
  threads).

### 2026-12-16 (session 1)
- Repo scaffold. Image `localhost/rr-julia-dev` built (Julia 1.13.5, sha256 verified). Core built statically
  with `RR_TESTING=ON`.
- `librrjl`, the Julia module and the three spike tests written. Two drainer bugs found and fixed: world age and
  starvation.
- Verified: `scripts/podman.sh test --repeat 5` gave 30 passed, 0 failed. `grep -rE '::s\(\)|::sp\(\)' native/`
  found nothing. `git remote` is empty.
