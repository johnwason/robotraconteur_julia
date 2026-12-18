# Robot Raconteur for Julia (experimental)

> **Experimental.** This package is a working prototype, not a supported release. Its API may
> change without notice, it is tested on Linux x86_64 only, and it is not registered in the
> General registry. Do not use it to control hardware where a fault could hurt people or
> equipment.

Julia bindings for [Robot Raconteur](https://github.com/robotraconteur/robotraconteur) (RR), a
communication framework for robotics and automation: clients and services, with every RR member
type, on top of the RR C++ core.

## Status

What works, each covered by the tests (`scripts/podman.sh test`, and CI on Linux, macOS and Windows):

- **Clients and services** with every member type: properties, functions, events, callbacks,
  objrefs, pipes, wires, memories (numeric, complex, bool, pod and namedarray) and generators.
- **Every RR data type:** all numeric types, strings, structs, pods, namedarrays, arrays and
  multidimensional arrays (as Julia `Array`s, column-major with no copy reordering), maps, lists
  and varvalue.
- **Service-side streams:** wire and pipe broadcasters (a pipe backlog limit), unicast receivers,
  and per-connection wires and pipes with packet acks.
- **Subscriptions and discovery,** password authentication, object and monitor locks, service
  attributes, timers, the log handler, and the JSON codec.
- **Interop** with the C++ core: the ports of the core's client tests run against the C++ test
  server, and the C++ client test programs run against the Julia ports of the test services.

Known limits:

- **Platforms.** Linux runs every test. macOS (Apple silicon, Homebrew) and Windows (MSYS2
  UCRT64 GCC, with the official Julia) run the unit, example and spike tests in CI; the interop
  and crosscheck tests against the C++ test programs run on Linux only.
- **Build from source.** The native library (`librrjl`, with the RR core linked in statically)
  is built with CMake on your machine. There is no binary artifact yet.
- **Types are dynamic.** Structs, pods and namedarrays are generic values (`RRStructure`,
  `RRPod`, `RRNamedArray`) with field access, not generated Julia types.
- **Objrefs are registered up front.** A service serves an objref after `set_objref`; it cannot
  create an indexed objref when a client first asks for it.
- **Monitor locks are native:** a service object created with `monitor_lockable = true` takes a
  lock between a client's `monitor_enter` and `monitor_exit`; the Julia object gets no callback.
- **Callbacks** go to the client of the current request, or to an endpoint given explicitly. A
  service has no list of its connected clients.
- **Discovery** is tested only over the intra transport (tests never use the network).
- **The library path** is fixed when the package is precompiled (see "Building").

## Requirements

- Julia 1.13
- To build the native library: git, CMake, a C++17 compiler, and the core's dependencies:
  Boost (date_time, filesystem, regex, chrono, atomic, thread, random, program_options), and on
  Linux OpenSSL, D-Bus, libusb and BlueZ headers. On Ubuntu 24.04:

  ```sh
  sudo apt-get install build-essential cmake ninja-build git libboost-all-dev libssl-dev \
      libdbus-1-dev libbluetooth-dev libusb-1.0-0-dev
  ```

  On macOS: `brew install boost openssl@3 ninja`, then build with
  `PREFIX_PATH="$(brew --prefix openssl@3);$(brew --prefix boost)"`. On Windows: an MSYS2 UCRT64
  shell with `git` and the `mingw-w64-ucrt-x86_64-` packages `gcc`, `cmake`, `ninja` and `boost`
  (the library links Boost and the GCC runtime statically, so it needs no MSYS2 DLLs to run).

## Building

```julia
pkg> dev /path/to/robotraconteur_julia
pkg> build RobotRaconteur
```

`Pkg.build` runs `scripts/build_native.sh`, which clones the RR core at the pinned commit
(`scripts/pins.sh`), builds it, and installs `librrjl` in `deps/usr/lib` (on Windows, `Pkg.build` needs the MSYS2 `bash` on the `PATH`). To build somewhere
else, run the script yourself and point the package at the result:

```sh
scripts/build_native.sh $HOME/rr-julia          # -> $HOME/rr-julia/lib/librrjl.so (.dylib, .dll)
export RRJL_LIB=$HOME/rr-julia/lib/librrjl.so
```

`RR_SRC=/path/to/robotraconteur` builds an existing core checkout instead of cloning; the
script's header lists the other options. The package looks for the library in `RRJL_LIB`, then
`deps/usr/lib`, then the development build in `build/native`. The path is fixed when the package
is precompiled: after changing `RRJL_LIB`, delete the package's precompile cache or start Julia
with `--compiled-modules=no`.

## Quick start

A client:

```julia
using RobotRaconteur

node = Node()
c = connect_service(node, "rr+tcp://localhost:29200?service=reynard")
add_event_listener(msg -> println("robot says: ", msg), c, "new_message")
call_function(c, "teleport", 0.1, -0.2)
set_property(c, "color", [1.0, 0.0, 0.0])
println(get_property(c, "robot_position"))
w = connect_wire(c, "state")
println(in_value(w).robot_position)
disconnect(c)
shutdown(node)
```

A service: any Julia object. The service reads a member with `getproperty` and writes it with
`setproperty!`; a function member's `getproperty` returns something callable.

```julia
using RobotRaconteur

mutable struct Counter
    count::Int32
    add::Function
end

node = Node(name = "example.counter")
register_service_type(node, """
service example.counter
stdver 0.10
object Counter
    property int32 count
    function int32 add(int32 n)
end
""")
start_tcp_server(node, 29201)
counter = Counter(0, n -> nothing)
counter.add = n -> (counter.count += n)
register_service(node, "counter", "example.counter.Counter", counter)
```

Errors are `RRError`s, with the RR error name (for example `RobotRaconteur.InvalidArgument`).
Throw one in a service to send that error to the client.

`examples/reynard_the_robot` has a complete example: a simulated robot service
(`reynard_service.jl`) and a client (`reynard_client.jl`).

## How it works

`native/` is a C++ library on the RR core (`librrjl`). It has its own dynamic stubs and
service skeletons, and a small C API (`native/include/rrjl.h`) that Julia calls with `@ccall`.
Core threads never call into Julia: they post events to a queue and wake a Julia task, which
delivers op results, events and requests. A blocking Julia call is an asynchronous core
operation plus a wait, so other tasks and the garbage collector keep running. Service
handlers and listeners each run in their own task, so a handler may itself make blocking RR
calls. `CLAUDE.md` records these decisions and their reasons.

## Development and tests

All development builds and tests run in podman, with no network after the image build:

```sh
scripts/podman.sh core      # clone the pinned RR core into .deps/robotraconteur
scripts/podman.sh image     # the dev image: Ubuntu 24.04, the build tools, Julia
scripts/podman.sh build     # the core (with its C++ test programs) and librrjl
scripts/podman.sh test      # every test file, with 1 and 4 Julia threads
```

The tests: `test/unit` (packing, members between two nodes, stream modes, node services,
subscriptions, the JSON codec), `test/interop` (Julia clients against the C++ test server),
`test/crosscheck` (C++ clients against the Julia test services), `test/examples` (Reynard) and
`test/spike` (the threading model). `PROGRESS.md` has the status and the evidence.

## License

Apache License 2.0. See `LICENSE`.
