# Copyright 2026 the robotraconteur_julia authors. SPDX-License-Identifier: Apache-2.0
"""
    RobotRaconteur

Experimental Julia bindings for Robot Raconteur, over the C++ core through the `rrjl` C API
(`native/include/rrjl.h`). Core threads never call Julia: they post to a queue that a Julia
task drains (see CLAUDE.md, D2-D4).
"""
module RobotRaconteur

export RRError, Node, Client, Service, connect_service, disconnect, get_property, set_property,
       call_function, add_event_listener, register_service_type, start_tcp_server,
       register_service, shutdown, RRStructure, RRPod, RRNamedArray, VarValue,
       # objrefs, events, callbacks
       ServiceObject, set_objref, get_objref, send_event, set_callback, call_callback, current_endpoint,
       # wires and pipes
       TimeSpec, WireConnection, PipeEndpoint, WireBroadcaster, WireUnicastReceiver, ServicePipe,
       WireServer, PipeServer, PipeBroadcaster, add_connect_listener, set_request_packet_ack, add_ack_listener,
       connect_wire, connect_pipe, in_value, out_value, try_in_value, try_out_value, set_out_value, set_lifespan,
       add_value_listener, add_close_listener, add_packet_listener, peek_in_value, peek_out_value,
       poke_out_value, send_packet, receive_packet, try_receive_packet, available, endpoint_index,
       # memories
       Memory, get_memory, set_memory, read_memory, write_memory,
       # generators
       RRGenerator, StopIteration, call_generator, next_value, try_next, abort,
       # JSON
       JsonCodec, encode_value, decode_value, encode_document, decode_document, add_service_definition,
       # node services and security
       RRTimer, create_timer, start_timer, stop_timer, set_log_level, set_log_handler, node_time,
       SecurityPolicy, current_user,
       # subscriptions and discovery
       ServiceSubscription, WireSubscription, PipeSubscription, SubscriptionClientID, ServiceInfo, NodeInfo,
       subscribe_service, subscribe_service_by_type, connected_clients, default_client,
       add_client_connect_listener, add_client_disconnect_listener, add_client_connect_failed_listener,
       subscribe_wire, subscribe_pipe, set_out_value_all, send_packet_all, active_connection_count,
       find_service_by_type, find_node_by_name,
       request_object_lock, release_object_lock, set_service_attributes, monitor_enter, monitor_exit, monitor, service_attributes,
       get_constants

# The native library: RRJL_LIB if set, else the one Pkg.build installed (deps/usr/lib), else the
# development build (scripts/podman.sh build). The path is fixed when the package is
# precompiled: after setting RRJL_LIB, precompile again (Base.compilecache) or start Julia with
# --compiled-modules=no.
function find_librrjl()
    haskey(ENV, "RRJL_LIB") && return ENV["RRJL_LIB"]
    name = "librrjl." * Base.Libc.Libdl.dlext            # .so, .dylib or .dll (MinGW keeps the lib prefix)
    built = normpath(joinpath(@__DIR__, "..", "deps", "usr", "lib", name))
    isfile(built) && return built
    normpath(joinpath(@__DIR__, "..", "build", "native", name))
end
const librrjl = find_librrjl()

"""
    RRError(name, message; sub_name="", param=nothing)

An error from Robot Raconteur: the RR error name (e.g. `RobotRaconteur.ServiceError`), its
message, and optionally a sub name and a parameter (a varvalue: numbers, strings, and maps or
lists of them). A service handler throws one to send that error to the client.
"""
struct RRError <: Exception
    name::String
    message::String
    sub_name::String
    param::Any
end
RRError(name::AbstractString, message::AbstractString; sub_name::AbstractString = "", param = nothing) =
    RRError(String(name), String(message), String(sub_name), param)
Base.showerror(io::IO, e::RRError) = print(io, "RRError(", e.name, "): ", e.message)

function last_error()
    name = Ref{Ptr{UInt8}}(); nlen = Ref{Csize_t}()
    msg = Ref{Ptr{UInt8}}(); mlen = Ref{Csize_t}()
    @ccall librrjl.rrjl_last_error(name::Ptr{Ptr{UInt8}}, nlen::Ptr{Csize_t}, msg::Ptr{Ptr{UInt8}},
                                   mlen::Ptr{Csize_t})::Cvoid
    RRError(unsafe_string(name[], nlen[]), unsafe_string(msg[], mlen[]))
end

check(status::Integer) = status == 0 ? nothing : throw(last_error())

"""Copy a (pointer, length) string that librrjl returned through out-parameters."""
function out_string(f)
    p = Ref{Ptr{UInt8}}(); n = Ref{Csize_t}()
    check(f(p, n))
    unsafe_string(p[], n[])
end
checkptr(p::Ptr) = p == C_NULL ? throw(last_error()) : p

include("dispatch.jl")
include("types.jl")
include("values.jl")
include("pack.jl")
include("node.jl")
include("client.jl")
include("service.jl")
include("streams.jl")
include("memory.jl")
include("generators.jl")
include("json.jl")
include("nodeext.jl")
include("subscription.jl")

end
