# Clients (CLAUDE.md D3): each call is an async core op plus a wait on a Channel.

mutable struct Client
    ptr::Ptr{Cvoid}
    node::Node
    listener_id::Int64
    listeners::Dict{String,Vector{Any}}
end

function Client(p::Ptr{Cvoid}, node::Node)
    c = Client(p, node, 0, Dict{String,Vector{Any}}())
    finalizer(c) do x
        x.ptr == C_NULL || @ccall librrjl.rrjl_client_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
end

function live(c::Client)
    c.ptr == C_NULL && throw(RRError("RobotRaconteur.InvalidOperation", "the client is closed"))
    alive(c.node)
    c.ptr
end

# Run an op: start(op_id) issues it (returns a status); then wait for its completion.
function run_op(start::Function, node::Node)
    d = node.d
    id, ch = start_op(d)
    st = try
        start(id)
    catch
        cancel_op(d, id)
        rethrow()
    end
    if st != 0
        cancel_op(d, id)
        throw(last_error())
    end
    await_op(ch)
end

"""Connect to a service by URL, e.g. `rr+tcp://localhost:22222?service=name`."""
function connect_service(node::Node, url::AbstractString)
    u = String(url)
    res = run_op(node) do id
        @ccall librrjl.rrjl_connect_async(alive(node)::Ptr{Cvoid}, node.d.q::Ptr{Cvoid}, u::Cstring,
                                          sizeof(u)::Csize_t, id::Int64)::Int32
    end
    res.client == C_NULL && throw(RRError("RobotRaconteur.ConnectionError", "no client returned"))
    Client(res.client, node)
end

"""Disconnect a service root."""
function disconnect(c::Client)
    c.ptr == C_NULL && return
    run_op(c.node) do id
        @ccall librrjl.rrjl_client_disconnect_async(live(c)::Ptr{Cvoid}, id::Int64)::Int32
    end
    if c.listener_id != 0
        @lock c.node.d.lock delete!(c.node.d.listeners, c.listener_id)
    end
    @ccall librrjl.rrjl_client_free(c.ptr::Ptr{Cvoid})::Cvoid
    c.ptr = C_NULL
    return
end

function member_type(c::Client, name::String, which::Integer)
    t = Ref{TypeInfo}(TypeInfo())
    check(@ccall librrjl.rrjl_client_member_type(live(c)::Ptr{Cvoid}, name::Cstring, sizeof(name)::Csize_t,
                                                  Int32(which)::Int32, t::Ptr{TypeInfo})::Int32)
    t[]
end

function member_nparams(c::Client, name::String)
    n = Ref{Int32}()
    check(@ccall librrjl.rrjl_client_member_nparams(live(c)::Ptr{Cvoid}, name::Cstring, sizeof(name)::Csize_t,
                                                     n::Ptr{Int32})::Int32)
    Int(n[])
end

function get_property(c::Client, name::AbstractString)
    n = String(name)
    t = member_type(c, n, -1)
    res = run_op(c.node) do id
        @ccall librrjl.rrjl_client_get_property_async(live(c)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t,
                                                       id::Int64)::Int32
    end
    unpack(isempty(res.elems) ? nothing : res.elems[1], t)
end

function set_property(c::Client, name::AbstractString, value)
    n = String(name)
    e = pack(value, member_type(c, n, -1))
    run_op(c.node) do id
        GC.@preserve e @ccall librrjl.rrjl_client_set_property_async(live(c)::Ptr{Cvoid}, n::Cstring,
                                                                      sizeof(n)::Csize_t, e.ptr::Ptr{Cvoid},
                                                                      id::Int64)::Int32
    end
    return
end

function call_function(c::Client, name::AbstractString, args...)
    n = String(name)
    np = member_nparams(c, n)
    length(args) == np || throw(ArgumentError("function $n takes $np arguments, got $(length(args))"))
    elems = Elem[pack(args[i], member_type(c, n, i - 1)) for i in 1:np]
    rt = member_type(c, n, -1)
    ptrs = Ptr{Cvoid}[e.ptr for e in elems]
    res = run_op(c.node) do id
        GC.@preserve elems ptrs @ccall librrjl.rrjl_client_call_function_async(
            live(c)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t, ptrs::Ptr{Ptr{Cvoid}}, Int32(np)::Int32,
            id::Int64)::Int32
    end
    unpack(isempty(res.elems) ? nothing : res.elems[1], rt)
end

"""Call `f(args...)` for each event `name`. Listeners run in their own tasks, off the core's threads."""
function add_event_listener(f, c::Client, name::AbstractString)
    d = c.node.d
    if c.listener_id == 0
        id = new_id(d)
        @lock d.lock d.listeners[id] = c
        check(@ccall librrjl.rrjl_client_enable_events(live(c)::Ptr{Cvoid}, d.q::Ptr{Cvoid}, id::Int64)::Int32)
        c.listener_id = id
    end
    push!(get!(() -> Any[], c.listeners, String(name)), f)
    return f
end

function dispatch_client_event(c::Client, name::String, elems::Vector{Any})
    fs = get(c.listeners, name, nothing)
    (fs === nothing || isempty(fs)) && return
    args = Any[unpack(elems[i], member_type(c, name, i - 1)) for i in eachindex(elems)]
    for f in fs
        errormonitor(@async f(args...))
    end
end
