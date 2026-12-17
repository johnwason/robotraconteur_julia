# Service subscriptions (by URL or by type), wire and pipe subscriptions, and discovery.
# The subscription owns its clients' connections: use them, but do not disconnect them.

const SUB_CONNECTED = 10
const SUB_DISCONNECTED = 11
const SUB_CONNECT_FAILED = 12
const SUB_WIRE_VALUE = 13
const SUB_PIPE_PACKET = 14

"""The identity of a client a subscription connected: the service's node id and service name."""
struct SubscriptionClientID
    node_id::String
    service_name::String
end

mutable struct ServiceSubscription
    ptr::Ptr{Cvoid}
    node::Node
    id::Int64
    clients::Dict{UInt64,Client}      # wrappers, by native client key
    lock::ReentrantLock
    connect_listeners::Vector{Any}
    disconnect_listeners::Vector{Any}
    failed_listeners::Vector{Any}
end

function new_subscription(node::Node, f)
    d = node.d
    id = new_id(d)
    p = checkptr(f(id))
    s = ServiceSubscription(p, node, id, Dict{UInt64,Client}(), ReentrantLock(), Any[], Any[], Any[])
    @lock d.lock d.listeners[id] = s
    finalizer(s) do x
        x.ptr == C_NULL || @ccall librrjl.rrjl_subscription_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
end

function string_array(v)
    ss = String[String(x) for x in v]
    ss, Ptr{UInt8}[pointer(x) for x in ss], Csize_t[sizeof(x) for x in ss]
end

"""
    subscribe_service(node, urls; username="", credentials=nothing) -> ServiceSubscription

Keep a connection to the service at `urls` (one URL or candidates for one service), reconnecting
as needed.
"""
function subscribe_service(node::Node, urls; username::AbstractString = "", credentials = nothing)
    us, up, ul = string_array(urls isa AbstractString ? [urls] : urls)
    un = String(username)
    cred = credentials === nothing ? nothing :
           pack_value(Dict{String,Any}(String(k) => v for (k, v) in credentials), parse_type("varvalue{string}"),
                      node.types)
    new_subscription(node, id -> GC.@preserve us up ul cred @ccall librrjl.rrjl_subscribe_service(
        alive(node)::Ptr{Cvoid}, node.d.q::Ptr{Cvoid}, up::Ptr{Ptr{UInt8}}, ul::Ptr{Csize_t}, Int32(length(us))::Int32,
        un::Cstring, sizeof(un)::Csize_t, (cred === nothing ? C_NULL : cred.ptr)::Ptr{Cvoid}, id::Int64)::Ptr{Cvoid})
end

"""
    subscribe_service_by_type(node, types) -> ServiceSubscription

Connect to every service of the given root object types that discovery finds, as they appear.
"""
function subscribe_service_by_type(node::Node, types)
    ts, tp, tl = string_array(types isa AbstractString ? [types] : types)
    new_subscription(node, id -> GC.@preserve ts tp tl @ccall librrjl.rrjl_subscribe_service_by_type(
        alive(node)::Ptr{Cvoid}, node.d.q::Ptr{Cvoid}, tp::Ptr{Ptr{UInt8}}, tl::Ptr{Csize_t}, Int32(length(ts))::Int32,
        id::Int64)::Ptr{Cvoid})
end

function slive(s::ServiceSubscription)
    s.ptr == C_NULL && throw(RRError("RobotRaconteur.InvalidOperation", "the subscription is closed"))
    alive(s.node)
    s.ptr
end

# One Julia Client per connected client object.
function client_for(s::ServiceSubscription, p::Ptr{Cvoid})
    key = @ccall librrjl.rrjl_client_key(p::Ptr{Cvoid})::UInt64
    @lock s.lock begin
        c = get(s.clients, key, nothing)
        if c !== nothing && c.ptr != C_NULL
            @ccall librrjl.rrjl_client_free(p::Ptr{Cvoid})::Cvoid
            return c
        end
        c = Client(p, s.node)
        s.clients[key] = c
        c
    end
end

"""The clients currently connected (the subscription owns their connections)."""
function connected_clients(s::ServiceSubscription)
    cap = 16
    while true
        buf = fill(C_NULL, cap)
        n = @ccall librrjl.rrjl_subscription_clients(slive(s)::Ptr{Cvoid}, s.node.d.q::Ptr{Cvoid},
                                                     buf::Ptr{Ptr{Cvoid}}, Int32(cap)::Int32)::Int32
        n < 0 && throw(last_error())
        if n > cap
            foreach(p -> @ccall(librrjl.rrjl_client_free(p::Ptr{Cvoid})::Cvoid), buf)
            cap = n
            continue
        end
        return Client[client_for(s, buf[i]) for i in 1:n]
    end
end

"""
    default_client(s; timeout=nothing) -> Client

The subscription's default client, waiting up to `timeout` seconds (forever if nothing) for
one to connect; throws if none connects in time.
"""
function default_client(s::ServiceSubscription; timeout = nothing)
    ms = timeout === nothing ? Int32(-1) : Int32(round(timeout * 1000))
    res = run_op(s.node) do id
        @ccall librrjl.rrjl_subscription_default_client_async(slive(s)::Ptr{Cvoid}, s.node.d.q::Ptr{Cvoid}, ms::Int32,
                                                              id::Int64)::Int32
    end
    client_for(s, res.client)
end

"""Call `f(id::SubscriptionClientID)` when a client connects."""
add_client_connect_listener(f, s::ServiceSubscription) = (push!(s.connect_listeners, f); f)
"""Call `f(id::SubscriptionClientID)` when a client disconnects."""
add_client_disconnect_listener(f, s::ServiceSubscription) = (push!(s.disconnect_listeners, f); f)
"""Call `f(id::SubscriptionClientID, error::String)` when a connection attempt fails."""
add_client_connect_failed_listener(f, s::ServiceSubscription) = (push!(s.failed_listeners, f); f)

function handle_stream(s::ServiceSubscription, text::String, code::Int64)
    parts = split(text, '\t')
    length(parts) >= 2 || return
    cid = SubscriptionClientID(String(parts[1]), String(parts[2]))
    if code == SUB_CONNECTED
        run_listeners(s.connect_listeners, cid)
    elseif code == SUB_DISCONNECTED
        run_listeners(s.disconnect_listeners, cid)
    elseif code == SUB_CONNECT_FAILED
        run_listeners(s.failed_listeners, cid, length(parts) >= 3 ? String(parts[3]) : "")
    end
end

function Base.close(s::ServiceSubscription)
    s.ptr == C_NULL && return
    s.node.shut || check(@ccall librrjl.rrjl_subscription_close(s.ptr::Ptr{Cvoid})::Int32)
    unregister_listener(s.node.d, s.id)
    @lock s.lock begin
        for c in values(s.clients)
            c.ptr == C_NULL || @ccall librrjl.rrjl_client_free(c.ptr::Ptr{Cvoid})::Cvoid
            c.ptr = C_NULL
        end
        empty!(s.clients)
    end
    @ccall librrjl.rrjl_subscription_free(s.ptr::Ptr{Cvoid})::Cvoid
    s.ptr = C_NULL
    return
end

# The type of member `name` (`kind`) of the object at `path` ("" for the root; else objrefs
# separated by '.', each `name` or `name[index]`), found through any connected client.
function subscription_member_type(s::ServiceSubscription, path::String, name::String, kind::Symbol)
    cs = connected_clients(s)
    isempty(cs) && return nothing
    c = cs[1]
    t = c.objtype
    if !isempty(path)
        for seg in split(path, '.')
            mname = String(replace(seg, r"\[.*\]$" => ""))
            m = get(t.members, mname, nothing)
            (m === nothing || m.kind != :objref) && throw(ArgumentError("no objref $mname in $(t.name)"))
            t = resolve(c.types, objref_type(m))
        end
    end
    m = get(t.members, name, nothing)
    (m === nothing || m.kind != kind) && throw(ArgumentError("no $kind $name in $(t.name)"))
    m.type, c.types
end

# The core's service path for an object `path` below the root ("" is the root): "*.path".
core_path(path::String) = isempty(path) || startswith(path, "*") ? path : "*." * path
rel_path(path::String) = path == "*" ? "" : startswith(path, "*.") ? path[3:end] : path

# ---- wire subscriptions

mutable struct WireSubscription
    ptr::Ptr{Cvoid}
    sub::ServiceSubscription
    name::String
    path::String
    listener_id::Int64
    listeners::Vector{Any}
    typing::Any       # (TypeDef, TypeContext) once known
end

"""
    subscribe_wire(sub, name; path="") -> WireSubscription

Subscribe to wire `name` of every connected client. `path` names an object below the root by its
objrefs, such as `"child"` or `"items[2].sub"` (the core's form, `"*.child"`, also works).
"""
function subscribe_wire(s::ServiceSubscription, name::AbstractString; path::AbstractString = "")
    n = String(name); pa = core_path(String(path))
    p = checkptr(@ccall librrjl.rrjl_subscription_wire(slive(s)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t,
                                                       pa::Cstring, sizeof(pa)::Csize_t)::Ptr{Cvoid})
    w = WireSubscription(p, s, n, rel_path(pa), 0, Any[], nothing)
    finalizer(w) do x
        x.ptr == C_NULL || @ccall librrjl.rrjl_wiresub_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
end

function wlive(w::WireSubscription)
    w.ptr == C_NULL && throw(RRError("RobotRaconteur.InvalidOperation", "the wire subscription is closed"))
    w.ptr
end

function typing!(w)
    w.typing === nothing || return w.typing
    t = subscription_member_type(w.sub, w.path, w.name, w isa WireSubscription ? :wire : :pipe)
    t === nothing && throw(RRError("RobotRaconteur.InvalidOperation", "no client is connected"))
    w.typing = t
end

"""The latest value from any connected client and its timestamp, or `nothing`."""
function try_in_value(w::WireSubscription)
    r = take_value((o, s, n) -> @ccall librrjl.rrjl_wiresub_in_value(wlive(w)::Ptr{Cvoid}, o::Ptr{Ptr{Cvoid}},
                                                                    s::Ptr{Int64}, n::Ptr{Int32})::Int32)
    r === nothing && return nothing
    t, ctx = typing!(w)
    (unpack(r[1], t, ctx), TimeSpec(r[2]))
end
in_value(w::WireSubscription) = value_or_throw(try_in_value(w), "in")

"""Send `v` on the wire of every connected client."""
function set_out_value_all(w::WireSubscription, v)
    t, ctx = typing!(w)
    e = pack_value(v, t, ctx)
    GC.@preserve e check(@ccall librrjl.rrjl_wiresub_set_out_value_all(wlive(w)::Ptr{Cvoid}, e.ptr::Ptr{Cvoid})::Int32)
end

active_connection_count(w::WireSubscription) = Int(@ccall librrjl.rrjl_wiresub_active_count(wlive(w)::Ptr{Cvoid})::Int32)
set_lifespan(w::WireSubscription, ms::Integer) =
    check(@ccall librrjl.rrjl_wiresub_set_lifespan(wlive(w)::Ptr{Cvoid}, Int32(ms)::Int32)::Int32)

"""Call `f(value, timespec)` when a new value arrives (coalesced: the latest one)."""
function add_value_listener(f, w::WireSubscription)
    push!(w.listeners, f)
    if w.listener_id == 0
        d = w.sub.node.d
        w.listener_id = register_listener(d, w)
        check(@ccall librrjl.rrjl_wiresub_set_listener(wlive(w)::Ptr{Cvoid}, d.q::Ptr{Cvoid}, w.listener_id::Int64)::Int32)
    end
    f
end

function handle_stream(w::WireSubscription, ::String, code::Int64)
    code == SUB_WIRE_VALUE || return
    r = w.ptr == C_NULL ? nothing : try_in_value(w)
    r === nothing || run_listeners(w.listeners, r[1], r[2])
end

function Base.close(w::WireSubscription)
    w.ptr == C_NULL && return
    w.sub.node.shut || check(@ccall librrjl.rrjl_wiresub_close(w.ptr::Ptr{Cvoid})::Int32)
    unregister_listener(w.sub.node.d, w.listener_id)
    @ccall librrjl.rrjl_wiresub_free(w.ptr::Ptr{Cvoid})::Cvoid
    w.ptr = C_NULL
    return
end

# ---- pipe subscriptions

mutable struct PipeSubscription
    ptr::Ptr{Cvoid}
    sub::ServiceSubscription
    name::String
    path::String
    listener_id::Int64
    listeners::Vector{Any}
    typing::Any
end

"""Subscribe to pipe `name` of every connected client: packets from all of them, in one queue."""
function subscribe_pipe(s::ServiceSubscription, name::AbstractString; path::AbstractString = "")
    n = String(name); pa = core_path(String(path))
    p = checkptr(@ccall librrjl.rrjl_subscription_pipe(slive(s)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t,
                                                       pa::Cstring, sizeof(pa)::Csize_t)::Ptr{Cvoid})
    ps = PipeSubscription(p, s, n, rel_path(pa), 0, Any[], nothing)
    finalizer(ps) do x
        x.ptr == C_NULL || @ccall librrjl.rrjl_pipesub_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
end

function plive(p::PipeSubscription)
    p.ptr == C_NULL && throw(RRError("RobotRaconteur.InvalidOperation", "the pipe subscription is closed"))
    p.ptr
end

function try_receive_packet(p::PipeSubscription)
    e = take_elem(o -> @ccall librrjl.rrjl_pipesub_receive(plive(p)::Ptr{Cvoid}, o::Ptr{Ptr{Cvoid}})::Int32)
    e === nothing && return nothing
    t, ctx = typing!(p)
    Some(unpack(e, t, ctx))
end

function receive_packet(p::PipeSubscription)
    r = try_receive_packet(p)
    r === nothing && throw(RRError("RobotRaconteur.InvalidOperation", "no packet is waiting"))
    something(r)
end

available(p::PipeSubscription) = Int(@ccall librrjl.rrjl_pipesub_available(plive(p)::Ptr{Cvoid})::Int64)
active_connection_count(p::PipeSubscription) =
    Int(@ccall librrjl.rrjl_pipesub_active_count(plive(p)::Ptr{Cvoid})::Int32)

"""Send `v` on the pipe endpoint of every connected client."""
function send_packet_all(p::PipeSubscription, v)
    t, ctx = typing!(p)
    e = pack_value(v, t, ctx)
    GC.@preserve e check(@ccall librrjl.rrjl_pipesub_send_all(plive(p)::Ptr{Cvoid}, e.ptr::Ptr{Cvoid})::Int32)
end

"""Call `f(p)` when packets are waiting (coalesced: receive until none is left)."""
function add_packet_listener(f, p::PipeSubscription)
    push!(p.listeners, f)
    if p.listener_id == 0
        d = p.sub.node.d
        p.listener_id = register_listener(d, p)
        check(@ccall librrjl.rrjl_pipesub_set_listener(plive(p)::Ptr{Cvoid}, d.q::Ptr{Cvoid}, p.listener_id::Int64)::Int32)
    end
    f
end

handle_stream(p::PipeSubscription, ::String, code::Int64) = code == SUB_PIPE_PACKET && run_listeners(p.listeners, p)

function Base.close(p::PipeSubscription)
    p.ptr == C_NULL && return
    p.sub.node.shut || check(@ccall librrjl.rrjl_pipesub_close(p.ptr::Ptr{Cvoid})::Int32)
    unregister_listener(p.sub.node.d, p.listener_id)
    @ccall librrjl.rrjl_pipesub_free(p.ptr::Ptr{Cvoid})::Cvoid
    p.ptr = C_NULL
    return
end

# ---- discovery

"""A service found by discovery."""
struct ServiceInfo
    name::String
    root_object_type::String
    root_object_implements::Vector{String}
    node_id::String
    node_name::String
    connection_urls::Vector{String}
end

"""A node found by discovery."""
struct NodeInfo
    node_id::String
    node_name::String
    connection_urls::Vector{String}
end

splitlist(s) = isempty(s) ? String[] : String.(split(s, ','))

function discover(node::Node, f, name::AbstractString, schemes, timeout)
    n = String(name)
    ss, sp, sl = string_array(schemes)
    ms = Int32(round(timeout * 1000))
    res = run_op(node) do id
        GC.@preserve ss sp sl f(n, sp, sl, Int32(length(ss)), ms, id)
    end
    [split(l, '\t') for l in split(res.text, '\n'; keepempty = false)]
end

"""
    find_service_by_type(node, type; schemes=["rr+intra", "rr+local", "rr+tcp"], timeout=5.0)

Services of root object type `type` that the node's transports discovered. Discovery on the
network must be enabled on the node's transports; `rr+intra` finds nodes of this process.
"""
function find_service_by_type(node::Node, type::AbstractString; schemes = ["rr+intra", "rr+local", "rr+tcp"],
                              timeout::Real = 5.0)
    rows = discover(node, (n, sp, sl, ns, ms, id) -> @ccall(librrjl.rrjl_find_service_by_type_async(
        alive(node)::Ptr{Cvoid}, node.d.q::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t, sp::Ptr{Ptr{UInt8}},
        sl::Ptr{Csize_t}, ns::Int32, ms::Int32, id::Int64)::Int32), type, schemes, timeout)
    ServiceInfo[ServiceInfo(String(r[1]), String(r[2]), splitlist(r[3]), String(r[4]), String(r[5]), splitlist(r[6]))
                for r in rows]
end

"""Nodes named `name` that the node's transports discovered."""
function find_node_by_name(node::Node, name::AbstractString; schemes = ["rr+intra", "rr+local", "rr+tcp"],
                           timeout::Real = 5.0)
    rows = discover(node, (n, sp, sl, ns, ms, id) -> @ccall(librrjl.rrjl_find_node_by_name_async(
        alive(node)::Ptr{Cvoid}, node.d.q::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t, sp::Ptr{Ptr{UInt8}},
        sl::Ptr{Csize_t}, ns::Int32, ms::Int32, id::Int64)::Int32), name, schemes, timeout)
    NodeInfo[NodeInfo(String(r[1]), String(r[2]), splitlist(r[3])) for r in rows]
end
