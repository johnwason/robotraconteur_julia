# Nodes (CLAUDE.md D6): explicit, many per process, never the core's singleton.

mutable struct Node
    ptr::Ptr{Cvoid}
    d::Dispatcher
    shut::Bool
    types::TypeContext   # service types registered with this node
end

"""
    Node(; name="", dispatcher=dispatcher(), request_timeout_ms=nothing)

A new node with the TCP, local and intra transports. Discovery is off.
"""
function Node(; name::AbstractString = "", dispatcher::Dispatcher = dispatcher(), request_timeout_ms = nothing)
    s = String(name)
    p = checkptr(@ccall librrjl.rrjl_node_new(s::Cstring, sizeof(s)::Csize_t)::Ptr{Cvoid})
    n = Node(p, dispatcher, false, TypeContext(_ -> ""))
    n.types = TypeContext(name -> out_string((o, l) -> @ccall librrjl.rrjl_node_service_def(
        alive(n)::Ptr{Cvoid}, name::Ptr{UInt8}, sizeof(name)::Csize_t, o::Ptr{Ptr{UInt8}}, l::Ptr{Csize_t})::Int32))
    request_timeout_ms === nothing ||
        check(@ccall librrjl.rrjl_node_set_request_timeout(p::Ptr{Cvoid}, UInt32(request_timeout_ms)::UInt32)::Int32)
    finalizer(n) do x
        # Shutdown waits for core threads; never do that in a finalizer. A node that was not
        # shut down keeps running until process exit (its handle is released only).
        @ccall librrjl.rrjl_node_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
    return n
end

function alive(n::Node)
    n.shut && throw(RRError("RobotRaconteur.InvalidOperation", "the node has been shut down"))
    n.ptr
end

"""Listen for TCP connections on `port` (localhost only by default)."""
function start_tcp_server(n::Node, port::Integer; localhost_only::Bool = true)
    check(@ccall librrjl.rrjl_node_start_tcp_server(alive(n)::Ptr{Cvoid}, Int32(port)::Int32,
                                                     Int32(localhost_only)::Int32)::Int32)
end

"""Accept `rr+intra` connections from other nodes in this process."""
start_intra_server(n::Node) = check(@ccall librrjl.rrjl_node_start_intra_server(alive(n)::Ptr{Cvoid})::Int32)

"""Accept `rr+local` connections from processes of this user, under the node's name (the node needs one)."""
start_local_server(n::Node) = check(@ccall librrjl.rrjl_node_start_local_server(alive(n)::Ptr{Cvoid})::Int32)

"""Discover `rr+local` nodes of this user. This watches the local transport's run directory; it uses no network."""
enable_local_discovery(n::Node) = check(@ccall librrjl.rrjl_node_enable_local_discovery(alive(n)::Ptr{Cvoid})::Int32)

"""Register a service definition (robdef text) with the node."""
function register_service_type(n::Node, robdef::AbstractString)
    s = String(robdef)
    check(@ccall librrjl.rrjl_node_register_service_type(alive(n)::Ptr{Cvoid}, s::Cstring, sizeof(s)::Csize_t)::Int32)
    # A re-registered type must be reloaded.
    @lock n.types.lock empty!(n.types.services)
    return
end

"""
Shut the node down. This waits for the core's threads, which never wait for Julia (D2), so it
is bounded; it runs as a GC-safe ccall so other Julia threads keep collecting meanwhile.
"""
function shutdown(n::Node)
    n.shut && return
    n.shut = true
    check(@ccall gc_safe = true librrjl.rrjl_node_shutdown(n.ptr::Ptr{Cvoid})::Int32)
end

"""Set the node's log level: "DEBUG", "TRACE", "INFO", "WARNING", "ERROR", "FATAL" or "DISABLE"."""
function set_log_level(n::Node, level::AbstractString)
    s = String(level)
    check(@ccall librrjl.rrjl_node_set_log_level(alive(n)::Ptr{Cvoid}, s::Cstring, sizeof(s)::Csize_t)::Int32)
end
