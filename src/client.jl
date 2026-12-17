# Clients (CLAUDE.md D3): each call is an async core op plus a wait on a Channel.

mutable struct Client
    ptr::Ptr{Cvoid}
    node::Node
    listener_id::Int64
    listeners::Dict{String,Vector{Any}}
    callbacks::Dict{String,Any}
    types::TypeContext      # the service types this client pulled (shared by its objrefs)
    objtype::EntryDef
    root::Union{Nothing,Client}   # nothing for a service root; else the root an objref came from
end

function Client(p::Ptr{Cvoid}, node::Node, root::Union{Nothing,Client} = nothing)
    ctx = root === nothing ? TypeContext(_ -> "") : root.types
    c = Client(p, node, 0, Dict{String,Vector{Any}}(), Dict{String,Any}(), ctx, EntryDef(:object, ""), root)
    finalizer(c) do x
        x.ptr == C_NULL || @ccall librrjl.rrjl_client_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
    if root === nothing
        c.types = TypeContext(name -> out_string((o, l) -> @ccall librrjl.rrjl_client_service_def(
            live(c)::Ptr{Cvoid}, name::Ptr{UInt8}, sizeof(name)::Csize_t, o::Ptr{Ptr{UInt8}}, l::Ptr{Csize_t})::Int32))
    end
    tn = out_string((o, l) -> @ccall librrjl.rrjl_client_type(p::Ptr{Cvoid}, o::Ptr{Ptr{UInt8}}, l::Ptr{Csize_t})::Int32)
    c.objtype = resolve(c.types, tn)
    c
end

"""The qualified object type of a client."""
rrtype(c::Client) = c.objtype.name

function member(c::Client, name::String, kind::Symbol)
    m = get(c.objtype.members, name, nothing)
    m === nothing && throw(RRError("RobotRaconteur.MemberNotFound", "member '$name' not found in $(c.objtype.name)"))
    m.kind == kind || throw(RRError("RobotRaconteur.MemberNotFound", "member '$name' of $(c.objtype.name) is not a $kind"))
    m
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

"""
    connect_service(node, url; username="", credentials=nothing)

Connect to a service by URL, e.g. `rr+tcp://localhost:22222?service=name`. `credentials` is a
Dict of String to values (for the core's password authenticator: `Dict("password" => "...")`).
"""
function connect_service(node::Node, url::AbstractString; username::AbstractString = "", credentials = nothing)
    u = String(url); un = String(username)
    cred = credentials === nothing ? nothing :
           pack_value(Dict{String,Any}(String(k) => v for (k, v) in credentials), parse_type("varvalue{string}"),
                      node.types)
    res = run_op(node) do id
        GC.@preserve cred @ccall librrjl.rrjl_connect_async(
            alive(node)::Ptr{Cvoid}, node.d.q::Ptr{Cvoid}, u::Cstring, sizeof(u)::Csize_t, un::Cstring,
            sizeof(un)::Csize_t, (cred === nothing ? C_NULL : cred.ptr)::Ptr{Cvoid}, id::Int64)::Int32
    end
    res.client == C_NULL && throw(RRError("RobotRaconteur.ConnectionError", "no client returned"))
    Client(res.client, node)
end

"""Disconnect a service root (an objref client is only released)."""
function disconnect(c::Client)
    c.ptr == C_NULL && return
    if c.root === nothing
        run_op(c.node) do id
            @ccall librrjl.rrjl_client_disconnect_async(live(c)::Ptr{Cvoid}, id::Int64)::Int32
        end
    end
    if c.listener_id != 0
        @lock c.node.d.lock delete!(c.node.d.listeners, c.listener_id)
    end
    @ccall librrjl.rrjl_client_free(c.ptr::Ptr{Cvoid})::Cvoid
    c.ptr = C_NULL
    return
end

function get_property(c::Client, name::AbstractString)
    n = String(name)
    t = member(c, n, :property).type
    res = run_op(c.node) do id
        @ccall librrjl.rrjl_client_get_property_async(live(c)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t,
                                                       id::Int64)::Int32
    end
    unpack(isempty(res.elems) ? nothing : res.elems[1], t, c.types)
end

function set_property(c::Client, name::AbstractString, value)
    n = String(name)
    e = pack_value(value, member(c, n, :property).type, c.types)
    run_op(c.node) do id
        GC.@preserve e @ccall librrjl.rrjl_client_set_property_async(live(c)::Ptr{Cvoid}, n::Cstring,
                                                                      sizeof(n)::Csize_t, e.ptr::Ptr{Cvoid},
                                                                      id::Int64)::Int32
    end
    return
end

function call_function(c::Client, name::AbstractString, args...)
    n = String(name)
    m = member(c, n, :function)
    is_generator(m) && return call_generator(c, n, args...)
    np = length(m.params)
    length(args) == np || throw(ArgumentError("function $n takes $np arguments, got $(length(args))"))
    elems = Elem[pack_value(args[i], m.params[i], c.types) for i in 1:np]
    rt = m.type
    ptrs = Ptr{Cvoid}[e.ptr for e in elems]
    res = run_op(c.node) do id
        GC.@preserve elems ptrs @ccall librrjl.rrjl_client_call_function_async(
            live(c)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t, ptrs::Ptr{Ptr{Cvoid}}, Int32(np)::Int32,
            id::Int64)::Int32
    end
    unpack(isempty(res.elems) ? nothing : res.elems[1], rt, c.types)
end

"""
    get_objref(c, name; index=nothing) -> Client

The object behind objref `name` (with `index`, for an indexed objref).
"""
function get_objref(c::Client, name::AbstractString; index = nothing)
    n = String(name)
    member(c, n, :objref)
    ix = index === nothing ? "" : string(index)
    res = run_op(c.node) do id
        @ccall librrjl.rrjl_client_get_objref_async(live(c)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t,
                                                    ix::Cstring, sizeof(ix)::Csize_t, id::Int64)::Int32
    end
    res.client == C_NULL && throw(RRError("RobotRaconteur.ObjectNotFound", "no object returned"))
    Client(res.client, c.node, c.root === nothing ? c : c.root)
end

# Route this client's events and callbacks to the dispatcher (once).
function enable_listener(c::Client)
    c.listener_id != 0 && return
    d = c.node.d
    id = new_id(d)
    @lock d.lock d.listeners[id] = c
    check(@ccall librrjl.rrjl_client_enable_events(live(c)::Ptr{Cvoid}, d.q::Ptr{Cvoid}, id::Int64)::Int32)
    c.listener_id = id
    return
end

"""Call `f(args...)` for each event `name`. Listeners run in their own tasks, off the core's threads."""
function add_event_listener(f, c::Client, name::AbstractString)
    member(c, String(name), :event)
    enable_listener(c)
    push!(get!(() -> Any[], c.listeners, String(name)), f)
    return f
end

"""
    set_callback(f, c, name)

Answer callback `name` from the service with `f(args...)`. It runs in its own task; the service
waits for it, bounded by the node's request timeout.
"""
function set_callback(f, c::Client, name::AbstractString)
    n = String(name)
    member(c, n, :callback)
    c.callbacks[n] = f
    enable_listener(c)
    return f
end

# A callback request from the service (see handle_event). Always answers and frees req.
function handle_request(c::Client, req::Ptr{Cvoid}, name::String, args::Vector{Any})
    try
        f = get(c.callbacks, name, nothing)
        f === nothing && throw(RRError("RobotRaconteur.InvalidOperation", "callback '$name' is not set"))
        m = member(c, name, :callback)
        jargs = Any[unpack(args[i], m.params[i], c.types) for i in eachindex(args)]
        r = f(jargs...)
        reply(req, m.type.datatype == DT_VOID ? nothing : pack_value(r, m.type, c.types))
    catch e
        reply_error(req, e)
    finally
        @ccall librrjl.rrjl_request_free(req::Ptr{Cvoid})::Cvoid
    end
    return
end

function dispatch_client_event(c::Client, name::String, elems::Vector{Any})
    fs = get(c.listeners, name, nothing)
    (fs === nothing || isempty(fs)) && return
    m = member(c, name, :event)
    args = Any[unpack(elems[i], m.params[i], c.types) for i in eachindex(elems)]
    for f in fs
        errormonitor(@async f(args...))
    end
end

# ---- object locks, monitor locks, service attributes

"""
    request_object_lock(c; client_lock=false) -> String

Lock the object behind `c` (and its children) for this user, or with `client_lock=true` for this
client connection only. Returns the core's result ("OK").
"""
function request_object_lock(c::Client; client_lock::Bool = false)
    res = run_op(c.node) do id
        @ccall librrjl.rrjl_client_request_lock_async(live(c)::Ptr{Cvoid}, Int32(client_lock)::Int32, id::Int64)::Int32
    end
    res.text
end

"""Release a lock taken with `request_object_lock`. Returns the core's result ("OK")."""
function release_object_lock(c::Client)
    res = run_op(c.node) do id
        @ccall librrjl.rrjl_client_release_lock_async(live(c)::Ptr{Cvoid}, id::Int64)::Int32
    end
    res.text
end

"""
    monitor_enter(c; timeout=nothing)

Take the monitor lock of the object behind `c`: other clients (and a service that checks monitor
locks) wait until `monitor_exit`. Prefer `monitor(f, c)`.
"""
function monitor_enter(c::Client; timeout = nothing)
    ms = timeout === nothing ? Int32(-1) : Int32(round(timeout * 1000))
    run_op(c.node) do id
        @ccall librrjl.rrjl_client_monitor_enter_async(live(c)::Ptr{Cvoid}, ms::Int32, id::Int64)::Int32
    end
    return
end

function monitor_exit(c::Client)
    run_op(c.node) do id
        @ccall librrjl.rrjl_client_monitor_exit_async(live(c)::Ptr{Cvoid}, id::Int64)::Int32
    end
    return
end

"""Run `f()` holding the monitor lock of the object behind `c`."""
function monitor(f, c::Client; timeout = nothing)
    monitor_enter(c; timeout)
    try
        return f()
    finally
        monitor_exit(c)
    end
end

"""The attributes the service registered (a Dict of String to values)."""
function service_attributes(c::Client)
    res = run_op(c.node) do id
        @ccall librrjl.rrjl_client_attributes_async(live(c)::Ptr{Cvoid}, id::Int64)::Int32
    end
    unpack(res.elems[1], parse_type("varvalue{string}"), c.types)
end

get_constants(c::Client, service::AbstractString) = constants_of(c.types, service)
get_constants(n::Node, service::AbstractString) = constants_of(n.types, service)
