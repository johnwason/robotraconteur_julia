# Robot Raconteur for Julia (experimental)

Experimental Julia bindings for Robot Raconteur (RR), client and server, on the RR C++ core. The goal is an entry
in the list of supported languages at the **experimental** tier, next to Ruby and Racket.

The work spans several sessions. No session sees an earlier conversation. Everything a session needs is in this
file, in `PROGRESS.md` and in the git history.

- `CLAUDE.md` (this file): goals, rules, decisions and milestones. Change it only with a recorded reason (see
  "Changing the plan").
- `PROGRESS.md`: status, decisions with their evidence, blockers and the session log. Update it every session.

## Rules

- Touch only this repository, `/tmp` and the Claude folders. The sibling checkouts `robotraconteur/`,
  `robotraconteur_go/`, `robotraconteur_ruby/` and `robotraconteur_lua/` are **read-only** references.
- Every local build and test runs in podman (`scripts/podman.sh`) with `JOBS=10` and `--network=none`. Only
  `scripts/podman.sh core` (the core clone) and `scripts/podman.sh image` (apt and the Julia tarball) use the
  network. GitHub CI builds natively, without
  podman (the user's decision, 2026-12-18): Linux, macOS and Windows jobs in `.github/workflows/ci.yml`.
- Tests use only the loopback, intra and local transports, with discovery off. Never contact devices on the
  network.
- Git: small commits. The remote is `origin`, https://github.com/johnwason/robotraconteur_julia (added at the
  user's request, 2026-12-18). **Push only when the user asks** (fixing CI counts). The user allowed
  `../github_token_ruby.txt` for this repo: pass it to git through an environment variable and a one-off
  credential helper; never print it, and never store it in the git config or a remote URL.
- Kill only the containers and processes you started, by ID.
- A task is done only when its tests pass in podman. Never weaken a test to get to green.

## Session protocol

1. Read `PROGRESS.md` and check it against `git log`.
2. Run `scripts/podman.sh core` (once, or after a pin move), `scripts/podman.sh build` and `scripts/podman.sh test`. If something `PROGRESS.md` calls green fails,
   fixing it is the first task.
3. Take the next task. Commit after each step.
4. At the end, update `PROGRESS.md` (status, next step, blockers, one session log entry with what was verified
   and how) and commit.

## Pinned dependencies (`scripts/pins.sh`)

| Dependency | Pin | Notes |
|---|---|---|
| Robot Raconteur core | release `v1.4.0`, `e1e423a4ccebfba22c4548763ca777ccdda6314e` | A clone in `.deps/robotraconteur` (`scripts/podman.sh core`), mounted read-only. `podman.sh build` and `test` check its HEAD. The sibling `../robotraconteur` stays at `ef48663f` for the Ruby repo and is no longer used here. Moved from `ef48663f` on 2026-12-18 and from `1e909a3e` to v1.4.0 on 2026-12-20 (`PROGRESS.md`). |
| Julia | 1.13.5, official linux x86_64 tarball, sha256 in `pins.sh` | Installed in the image at `/opt/julia` |
| Base image | `ubuntu:24.04` | apt list as `robotraconteur_ruby/docker/Dockerfile.dev`, minus Ruby |

No Julia packages are needed yet. Any JLL or registry package needs a plan change, and it must be installed in the
image build: `JULIA_PKG_OFFLINE=true` holds in the build container.

## Design decisions

The reasons are recorded so that later sessions do not reopen these decisions without new evidence.

| # | Decision | Reason |
|---|---|---|
| D1 | Architecture (c), as in Lua: our own C++ dynamic stub, stub factory and service skel on the core API (`native/`), behind a C API (`rrjl_*`, `native/include/rrjl.h`) called with `@ccall`. No SWIG, no CxxWrap, and not the `Wrapped` layer. | SWIG has no Julia backend. CxxWrap has no directors, plus JLL and ABI coupling. The `Wrapped` directors assume host code runs on core threads. A C API can also serve other languages later. Chosen by the user, 2026-12-16. |
| D2 | Core threads never call Julia. They post to a C++ `DispatchQueue` and wake Julia with `uv_async_send` on a `Base.AsyncCondition` handle. A Julia drainer task empties the queue. | No foreign-thread adoption and no GC-safety problems. Ruby's three deadlock classes cannot occur. |
| D3 | Blocking Julia calls are async core operations plus a Julia wait (`Channel`) that the drainer fills. Julia never blocks inside `ccall`. | GC and other tasks keep running. Same idea as Lua's D9. |
| D4 | Service requests are queued, and answered after the Julia handler runs (`ServiceSkel::EndAsyncCall*`). | The pool thread never waits for Julia. |
| D5 | Exceptions to D2–D4. A client callback request waits on its pool thread, bounded by the request timeout. `GetSubObj` uses a native registry of objrefs. | The core requires a synchronous return in both cases. Same as Lua. |
| D6 | Nodes are explicit objects, and a process may hold many. Never call `RobotRaconteurNode::s()` or `sp()` in `native/`. | Tests with two nodes, which Ruby could not do. Same as Lua's D8. |
| D7 | Dynamic API: types come from robdefs at runtime. Structs, pods and namedarrays become a generic value with `getproperty` access, not runtime `struct` types. | `@eval` and world age would force `invokelatest`. |
| D8 | `T[*]` maps to `Array{T,N}` with no transpose (both are column-major), copied with one `memcpy`. | Julia arrays are native and column-major. |
| D9 | Julia does the packing and unpacking. Native code exposes `MessageElement` handles with typed accessors, and the member type information from the service definition. | Keeps the C API small and value-agnostic, as the Python, Ruby and Go packers are. |
| D10 | C API conventions: opaque handles freed by Julia finalizers or explicit `close`. An `Int32` status, with the error name and message from `rrjl_last_error`. UTF-8 strings as pointer and length in both directions. | Plain C ABI, with no C++ exceptions across the boundary. |
| D11 | The drainer runs `drain` through `Base.invokelatest` once per wake, and yields every `DRAIN_BATCH` (256) events. Service handlers and event listeners each run in their own task, so they may make blocking RR calls. | Without `invokelatest`, the drainer fails with "method too new" on user callbacks. Without yields, a busy producer starves its thread. Both seen in the Phase 1 spike (`PROGRESS.md`). |
| D12 | Packaging is a build from source: `scripts/build_native.sh` (run by `Pkg.build` from `deps/build.jl`) clones the pinned core, builds it static, then `librrjl`. The package finds the library in `RRJL_LIB`, then `deps/usr/lib`, then `build/native`. | The experimental tier needs no BinaryBuilder/JLL pipeline; same approach as the Ruby repo's user build. Recorded 2026-12-17 (`PROGRESS.md`). |

## Milestones

### Phase 1: feasibility spike (report go or no-go before Phase 2)

1. The image, and the core built statically with `RR_TESTING=ON`.
2. The threading spike: a C++ thread posts 100,000 tasks while Julia drains them and other tasks run `GC.gc()`.
   No loss, no deadlock, no crash. Run it with 1 and 4 Julia threads.
3. The client spike, against the C++ `robotraconteur_test_server`: read and write a scalar property and a numeric
   array property, call a function, and receive an event.
4. The service spike: a Julia service registered from a robdef, called over loopback TCP from a second node.
5. A write-up in `PROGRESS.md`: the architecture, what worked, the estimated size of the full binding, and
   blockers. Then the report to the user.

**Done when** steps 2–4 pass 5 times in a row in podman (`scripts/podman.sh test --repeat 5`).

### Phase 2: full experimental binding (only after the user says go)

1. Pack and unpack every data type, with a unit round-trip test of every numeric type, multidimensional arrays,
   namedarrays, pods and varvalue.
2. Clients and service skels with every member type (property, function, event, callback, objref, pipe, wire,
   memory, generator), plus broadcasters.
3. Subscriptions, discovery, security, timers, logging, and the JSON codec. Port the core's `test_json_codec.py`,
   including the pulled-types test with two nodes.
4. Interop tests (port `ServiceTestClient` 1–3) and crosscheck tests (`ServiceTest` 1–3 against the C++ clients).
5. The Reynard example, a Julia package (`Project.toml`, with the native library as an artifact or build step), a
   README with an "experimental" warning, and CI for Linux first.

**Done when** the unit, loopback, interop, crosscheck and example tests pass in podman, and the README documents
the status and the known limits.

## Hard rules for C++ code (from `robotraconteur_lua/CLAUDE.md`, adapted)

- No C++ exception crosses the C API. Every `rrjl_*` function catches everything and sets the last error.
- No singleton (D6). Transports, service types and factories belong to a node.
- Nothing the binding posts or hands to the core may hold a node strongly with no way to release it. Use node
  shutdown listeners.
- A queued task's destructor must not touch Julia. If it holds a request that was never answered, the destructor
  answers it with an error.
- Hide symbols: `-fvisibility=hidden` and `--exclude-libs,ALL`, and export only `rrjl_*`.

## References (read-only)

- Ruby, `../robotraconteur_ruby`: the runtime design, packing (`lib/robotraconteur/*.rb`), the test layout, and
  the test server setup (`test/interop/test_interop.rb`).
- Lua, `../robotraconteur_lua`: the queue (`rr_lua_core/include/rrlua/dispatch.hpp`), the stub, factory and skel
  (`src/client.cpp`, `src/server.cpp`), node setup and teardown (`src/context.cpp`), `docs/value-types.md`, and
  `docs/upstream-proposals/`.
- Core, `.deps/robotraconteur` (at the pin; `../robotraconteur` is the older `ef48663f`): `RobotRaconteurCore/include/RobotRaconteur/`, the test robdefs
  (`test/robdef/`), the test server (`test/cpp/service/ServiceTest*.cpp`), and the test vectors
  (`test/data/test_vectors.bin`, `TEST_VECTORS_FORMAT.md`).

## Changing the plan

When evidence shows a decision or milestone is wrong, record the evidence under "Decisions and plan changes" in
`PROGRESS.md`, and update this file in the same commit.
