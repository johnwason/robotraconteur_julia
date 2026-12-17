# Progress

## Status

**Phase 1 (feasibility spike) is complete. Recommendation: go.** Phase 2 waits for the user's decision.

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
- **Packaging** is the largest unknown. A registered package would need the native library (static core, Boost,
  OpenSSL) as an artifact, through BinaryBuilder or a prebuilt tarball. For the experimental tier, a `Pkg.build`
  step that runs CMake is the realistic first target.
- **Client callbacks** must block a pool thread until Julia answers, bounded by the request timeout (D5, as Lua
  does). Not built yet.
- **`GetSubObj`** (objrefs) needs a native registry (D5). Not built yet.
- **Request teardown:** a request dropped after its node shut down is answered from its destructor, through a
  stale endpoint. The shutdown test passes this path, but it has not run under sanitizers. Add ASan and TSan in
  Phase 2, as Lua does.
- **No C++ client against a Julia service yet.** The crosscheck clients need the full `ServiceTest` port (Phase 2
  milestone 4).
- **The library path** (`librrjl`) is a `const` computed when the module is loaded, so precompilation bakes it in.
  Packaging must settle this.

## Decisions and plan changes

- 2026-12-16: the user chose architecture (c) (`CLAUDE.md` D1), with all of Phase 1 in the first session.
- 2026-12-16: core pin `ef48663f`. Upstream master was checked with `git ls-remote` on this date and is still
  `ef48663f`, so the build uses the read-only sibling checkout, with no clone.
- 2026-12-16: Julia 1.13.5 is the newest stable release in `versions.json`. It is pinned with its sha256.
- 2026-12-16: the drainer calls `invokelatest` once per wake, and yields every 256 events (findings 1 and 2
  above).
- 2026-12-16: service handlers and event listeners each run in their own task, not in the drainer. This allows
  blocking RR calls inside handlers. It is a deliberate improvement over Lua, which forbids them.

## Next

- Wait for the user's go or no-go on Phase 2.
- On a go, start with Phase 2 milestone 1: pack and unpack every data type, with unit round trips. Design the
  value types first (`RRStructure` with `getproperty`, namedarrays and pods), comparing Lua's
  `docs/value-types.md`.

## Session log

### 2026-12-16 (session 1)
- Repo scaffold. Image `localhost/rr-julia-dev` built (Julia 1.13.5, sha256 verified). Core built statically
  with `RR_TESTING=ON`.
- `librrjl`, the Julia module and the three spike tests written. Two drainer bugs found and fixed: world age and
  starvation.
- Verified: `scripts/podman.sh test --repeat 5` gave 30 passed, 0 failed. `grep -rE '::s\(\)|::sp\(\)' native/`
  found nothing. `git remote` is empty.
