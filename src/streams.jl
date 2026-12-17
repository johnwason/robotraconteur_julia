# Wires and pipes, client and service. The core keeps a wire's latest value and a pipe's
# received packets; Julia reads them when it likes. Listeners get coalesced notifications
# (one queued at a time) and run in their own tasks, so a fast stream cannot flood the queue.

# ---- helpers

function take_elem(f)
    out = Ref{Ptr{Cvoid}}(C_NULL)
    check(f(out))
    out[] == C_NULL ? nothing : Elem(out[])
end

function take_value(f)
    out = Ref{Ptr{Cvoid}}(C_NULL); sec = Ref{Int64}(0); nsec = Ref{Int32}(0)
    check(f(out, sec, nsec))
    out[] == C_NULL ? nothing : (Elem(out[]), (sec[], nsec[]))
end

"""A wire value's timestamp (the sender's node clock): seconds and nanoseconds."""
struct TimeSpec
    seconds::Int64
    nanoseconds::Int32
end
TimeSpec(t::Tuple{Int64,Int32}) = TimeSpec(t[1], t[2])

const NO_WIRE_VALUE = "RobotRaconteur.ValueNotSet"

function register_listener(d::Dispatcher, x)
    id = new_id(d)
    @lock d.lock d.listeners[id] = x
    id
end

unregister_listener(d::Dispatcher, id::Int64) = id == 0 || @lock d.lock delete!(d.listeners, id)

function run_listeners(fs, args...)
    for f in fs
        errormonitor(@async f(args...))
    end
end

# ---- client wires

mutable struct WireConnection
    ptr::Ptr{Cvoid}
    owner::Any            # the Client, or the ServiceObject for a service-side connection (kept alive)
    node::Node
    types::Any            # the TypeContext the member's type resolves in
    member::MemberDef
    listener_id::Int64
    value_listeners::Vector{Any}
    close_listeners::Vector{Any}
end

"""Connect to wire `name` of a client."""
function connect_wire(c::Client, name::AbstractString)
    n = String(name)
    m = member(c, n, :wire)
    res = run_op(c.node) do id
        @ccall librrjl.rrjl_wire_connect_async(live(c)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t, id::Int64)::Int32
    end
    wire_connection(res.handle, c, c.node, c.types, m)
end

function wire_connection(ptr, owner, node, types, m)
    w = WireConnection(ptr, owner, node, types, m, 0, Any[], Any[])
    finalizer(w) do x
        x.ptr == C_NULL || @ccall librrjl.rrjl_wireconn_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
end

function live(w::WireConnection)
    w.ptr == C_NULL && throw(RRError("RobotRaconteur.InvalidOperation", "the wire connection is closed"))
    w.ptr
end

"""The latest value received and its timestamp, or `nothing` if none is valid."""
function try_in_value(w::WireConnection)
    r = take_value((o, s, n) -> @ccall librrjl.rrjl_wireconn_in_value(live(w)::Ptr{Cvoid}, o::Ptr{Ptr{Cvoid}},
                                                                     s::Ptr{Int64}, n::Ptr{Int32})::Int32)
    r === nothing ? nothing : (unpack(r[1], w.member.type, w.types), TimeSpec(r[2]))
end

"""The latest value sent and its timestamp, or `nothing` if none is valid."""
function try_out_value(w::WireConnection)
    r = take_value((o, s, n) -> @ccall librrjl.rrjl_wireconn_out_value(live(w)::Ptr{Cvoid}, o::Ptr{Ptr{Cvoid}},
                                                                      s::Ptr{Int64}, n::Ptr{Int32})::Int32)
    r === nothing ? nothing : (unpack(r[1], w.member.type, w.types), TimeSpec(r[2]))
end

function value_or_throw(r, what)
    r === nothing && throw(RRError(NO_WIRE_VALUE, "the wire's $what value is not valid"))
    r[1]
end

"""The latest value received; throws if none is valid."""
in_value(w::WireConnection) = value_or_throw(try_in_value(w), "in")
"""The latest value sent; throws if none is valid."""
out_value(w::WireConnection) = value_or_throw(try_out_value(w), "out")

"""Send a new value on the wire."""
function set_out_value(w::WireConnection, v)
    e = pack_value(v, w.member.type, w.types)
    GC.@preserve e check(@ccall librrjl.rrjl_wireconn_set_out_value(live(w)::Ptr{Cvoid}, e.ptr::Ptr{Cvoid})::Int32)
    return
end

"""Values older than `ms` milliseconds become invalid (negative: never)."""
function set_lifespan(w::WireConnection, ms::Integer; out::Bool = false)
    check(@ccall librrjl.rrjl_wireconn_set_lifespan(live(w)::Ptr{Cvoid}, Int32(out)::Int32, Int32(ms)::Int32)::Int32)
end

function ensure_listener(w::WireConnection)
    w.listener_id != 0 && return
    d = w.node.d
    w.listener_id = register_listener(d, w)
    check(@ccall librrjl.rrjl_wireconn_set_listener(live(w)::Ptr{Cvoid}, d.q::Ptr{Cvoid}, w.listener_id::Int64)::Int32)
end

"""
Call `f(value, timespec)` when new values arrive. Notifications coalesce: `f` sees the latest
value, not necessarily every one.
"""
function add_value_listener(f, w::WireConnection)
    push!(w.value_listeners, f)
    ensure_listener(w)
    f
end

"""Call `f(w)` when the connection closes."""
function add_close_listener(f, w::WireConnection)
    push!(w.close_listeners, f)
    ensure_listener(w)
    f
end

function handle_stream(w::WireConnection, ::String, code::Int64)
    if code == STREAM_WIRE_VALUE
        isempty(w.value_listeners) && return
        r = w.ptr == C_NULL ? nothing : try_in_value(w)
        r === nothing || run_listeners(w.value_listeners, r[1], r[2])
    elseif code == STREAM_WIRE_CLOSED
        run_listeners(w.close_listeners, w)
    end
end

function Base.close(w::WireConnection)
    w.ptr == C_NULL && return
    d = w.node.d
    if !w.node.shut
        try
            run_op(w.node) do id
                @ccall librrjl.rrjl_wireconn_close_async(w.ptr::Ptr{Cvoid}, d.q::Ptr{Cvoid}, id::Int64)::Int32
            end
        catch e
            e isa RRError || rethrow()   # already closed by the service
        end
    end
    unregister_listener(d, w.listener_id)
    @ccall librrjl.rrjl_wireconn_free(w.ptr::Ptr{Cvoid})::Cvoid
    w.ptr = C_NULL
    return
end

function peek(c::Client, name::AbstractString, out::Bool)
    n = String(name)
    m = member(c, n, :wire)
    res = run_op(c.node) do id
        @ccall librrjl.rrjl_wire_peek_async(live(c)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t, Int32(out)::Int32,
                                            id::Int64)::Int32
    end
    (unpack(isempty(res.elems) ? nothing : res.elems[1], m.type, c.types), TimeSpec(res.ts))
end

"""Read wire `name`'s current in value without connecting: `(value, timespec)`."""
peek_in_value(c::Client, name::AbstractString) = peek(c, name, false)
"""Read wire `name`'s current out value without connecting: `(value, timespec)`."""
peek_out_value(c::Client, name::AbstractString) = peek(c, name, true)

"""Set wire `name`'s out value without connecting."""
function poke_out_value(c::Client, name::AbstractString, v)
    n = String(name)
    e = pack_value(v, member(c, n, :wire).type, c.types)
    run_op(c.node) do id
        GC.@preserve e @ccall librrjl.rrjl_wire_poke_async(live(c)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t,
                                                           e.ptr::Ptr{Cvoid}, id::Int64)::Int32
    end
    return
end

# ---- client pipes

mutable struct PipeEndpoint
    ptr::Ptr{Cvoid}
    owner::Any            # the Client, or the ServiceObject for a service-side endpoint (kept alive)
    node::Node
    types::Any
    member::MemberDef
    listener_id::Int64
    packet_listeners::Vector{Any}
    close_listeners::Vector{Any}
    ack_listeners::Vector{Any}
end

"""Connect to pipe `name` of a client (`index` -1: any free index)."""
function connect_pipe(c::Client, name::AbstractString; index::Integer = -1)
    n = String(name)
    m = member(c, n, :pipe)
    res = run_op(c.node) do id
        @ccall librrjl.rrjl_pipe_connect_async(live(c)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t,
                                               Int32(index)::Int32, id::Int64)::Int32
    end
    pipe_endpoint(res.handle, c, c.node, c.types, m)
end

function pipe_endpoint(ptr, owner, node, types, m)
    p = PipeEndpoint(ptr, owner, node, types, m, 0, Any[], Any[], Any[])
    finalizer(p) do x
        x.ptr == C_NULL || @ccall librrjl.rrjl_pipeep_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
end

function live(p::PipeEndpoint)
    p.ptr == C_NULL && throw(RRError("RobotRaconteur.InvalidOperation", "the pipe endpoint is closed"))
    p.ptr
end

endpoint_index(p::PipeEndpoint) = Int(@ccall librrjl.rrjl_pipeep_index(live(p)::Ptr{Cvoid})::Int32)

"""Send a packet; returns its packet number once the core has sent it."""
function send_packet(p::PipeEndpoint, v)
    e = pack_value(v, p.member.type, p.types)
    d = p.node.d
    res = run_op(p.node) do id
        GC.@preserve e @ccall librrjl.rrjl_pipeep_send_async(live(p)::Ptr{Cvoid}, d.q::Ptr{Cvoid}, e.ptr::Ptr{Cvoid},
                                                             id::Int64)::Int32
    end
    Int(res.value)
end

"""The next received packet, or `nothing` if none is waiting."""
function try_receive_packet(p::PipeEndpoint)
    e = take_elem(o -> @ccall librrjl.rrjl_pipeep_receive(live(p)::Ptr{Cvoid}, o::Ptr{Ptr{Cvoid}})::Int32)
    e === nothing ? nothing : Some(unpack(e, p.member.type, p.types))
end

"""The next received packet; throws if none is waiting."""
function receive_packet(p::PipeEndpoint)
    r = try_receive_packet(p)
    r === nothing && throw(RRError("RobotRaconteur.InvalidOperation", "no packet is waiting"))
    something(r)
end

"""The number of received packets waiting."""
function available(p::PipeEndpoint)
    n = Ref{Int64}(0)
    check(@ccall librrjl.rrjl_pipeep_available(live(p)::Ptr{Cvoid}, n::Ptr{Int64})::Int32)
    Int(n[])
end

function ensure_listener(p::PipeEndpoint)
    p.listener_id != 0 && return
    d = p.node.d
    p.listener_id = register_listener(d, p)
    check(@ccall librrjl.rrjl_pipeep_set_listener(live(p)::Ptr{Cvoid}, d.q::Ptr{Cvoid}, p.listener_id::Int64)::Int32)
end

"""Call `f(p)` when packets are waiting (coalesced: receive until none is left)."""
function add_packet_listener(f, p::PipeEndpoint)
    push!(p.packet_listeners, f)
    ensure_listener(p)
    f
end

"""Call `f(p)` when the endpoint closes."""
function add_close_listener(f, p::PipeEndpoint)
    push!(p.close_listeners, f)
    ensure_listener(p)
    f
end

function handle_stream(p::PipeEndpoint, text::String, code::Int64)
    code == STREAM_PIPE_PACKET && run_listeners(p.packet_listeners, p)
    code == STREAM_PIPE_CLOSED && run_listeners(p.close_listeners, p)
    code == STREAM_PIPE_ACK && run_listeners(p.ack_listeners, p, parse(Int, text))
end

"""Ask the peer to ack each packet sent; acks go to `add_ack_listener`."""
function set_request_packet_ack(p::PipeEndpoint, ack::Bool)
    check(@ccall librrjl.rrjl_pipeep_set_request_ack(live(p)::Ptr{Cvoid}, Int32(ack)::Int32)::Int32)
end

"""Call `f(p, packetnum)` when the peer acks a packet (see `set_request_packet_ack`)."""
function add_ack_listener(f, p::PipeEndpoint)
    push!(p.ack_listeners, f)
    ensure_listener(p)
    f
end

function Base.close(p::PipeEndpoint)
    p.ptr == C_NULL && return
    d = p.node.d
    if !p.node.shut
        try
            run_op(p.node) do id
                @ccall librrjl.rrjl_pipeep_close_async(p.ptr::Ptr{Cvoid}, d.q::Ptr{Cvoid}, id::Int64)::Int32
            end
        catch e
            e isa RRError || rethrow()
        end
    end
    unregister_listener(d, p.listener_id)
    @ccall librrjl.rrjl_pipeep_free(p.ptr::Ptr{Cvoid})::Cvoid
    p.ptr = C_NULL
    return
end

# ---- service wires and pipes

"""The broadcaster of wire `name` of a service object: every client gets the latest value."""
struct WireBroadcaster
    obj::ServiceObject
    name::String
    member::MemberDef
end

"""The unicast receiver of wire `name` of a service object: the latest value any client sent."""
struct WireUnicastReceiver
    obj::ServiceObject
    name::String
    member::MemberDef
    listeners::Vector{Any}
end

"""Pipe `name` of a service object: send to every connected endpoint, receive from any."""
struct ServicePipe
    obj::ServiceObject
    name::String
    member::MemberDef
    listeners::Vector{Any}
end

"""
Wire `name` of a service object in connections mode: each client connection is a
`WireConnection`, passed to the listeners added with `add_connect_listener`.
"""
struct WireServer
    obj::ServiceObject
    name::String
    member::MemberDef
    listeners::Vector{Any}
end

"""
Pipe `name` of a service object in connections mode: each client endpoint is a `PipeEndpoint`,
passed to the listeners added with `add_connect_listener`.
"""
struct PipeServer
    obj::ServiceObject
    name::String
    member::MemberDef
    listeners::Vector{Any}
end

"""
The broadcaster of pipe `name` of a service object: `send_packet` goes to every connected
endpoint. With `maximum_backlog` >= 0, an endpoint with that many packets unacked is skipped.
"""
struct PipeBroadcaster
    obj::ServiceObject
    name::String
    member::MemberDef
    listeners::Vector{Any}
end

function stream_member(o, name, kind, T, mode; backlog::Integer = -1)
    o = root_object(o)
    n = String(name)
    m = smember(o, n, kind)
    existing = get(o.streams, n, nothing)
    if existing !== nothing
        existing isa T || throw(RRError("RobotRaconteur.InvalidOperation", "$kind '$n' is already a $(typeof(existing))"))
        return existing
    end
    if kind === :wire
        mode == 0 || check(@ccall librrjl.rrjl_object_wire_mode(live(o)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t,
                                                                Int32(mode)::Int32)::Int32)
    else
        mode == 0 || check(@ccall librrjl.rrjl_object_pipe_mode(live(o)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t,
                                                                Int32(mode)::Int32, Int32(backlog)::Int32)::Int32)
    end
    x = T === WireBroadcaster ? T(o, n, m) : T(o, n, m, Any[])
    o.streams[n] = x
    x
end

WireBroadcaster(o::Union{Service,ServiceObject}, name::AbstractString) =
    stream_member(o, name, :wire, WireBroadcaster, 1)
WireUnicastReceiver(o::Union{Service,ServiceObject}, name::AbstractString) =
    stream_member(o, name, :wire, WireUnicastReceiver, 2)
ServicePipe(o::Union{Service,ServiceObject}, name::AbstractString) = stream_member(o, name, :pipe, ServicePipe, 0)
WireServer(o::Union{Service,ServiceObject}, name::AbstractString) = stream_member(o, name, :wire, WireServer, 3)
PipeServer(o::Union{Service,ServiceObject}, name::AbstractString) = stream_member(o, name, :pipe, PipeServer, 2)
PipeBroadcaster(o::Union{Service,ServiceObject}, name::AbstractString; maximum_backlog::Integer = -1) =
    stream_member(o, name, :pipe, PipeBroadcaster, 3; backlog = maximum_backlog)

"""Call `f(conn)` with each new client connection (a `WireConnection` or `PipeEndpoint`)."""
function add_connect_listener(f, s::Union{WireServer,PipeServer})
    push!(s.listeners, f)
    f
end

"""Send a packet to every connected endpoint; returns how many were connected."""
function send_packet(b::PipeBroadcaster, v)
    e = pack_value(v, b.member.type, b.obj.node.types)
    sent = Ref{Int32}(0)
    GC.@preserve e check(@ccall librrjl.rrjl_object_pipe_send(live(b.obj)::Ptr{Cvoid}, b.name::Cstring,
                                                             sizeof(b.name)::Csize_t, e.ptr::Ptr{Cvoid},
                                                             sent::Ptr{Int32})::Int32)
    Int(sent[])
end

function set_out_value(b::WireBroadcaster, v)
    e = pack_value(v, b.member.type, b.obj.node.types)
    GC.@preserve e check(@ccall librrjl.rrjl_object_wire_set_out_value(
        live(b.obj)::Ptr{Cvoid}, b.name::Cstring, sizeof(b.name)::Csize_t, e.ptr::Ptr{Cvoid})::Int32)
    return
end

function set_lifespan(x::Union{WireBroadcaster,WireUnicastReceiver}, ms::Integer)
    check(@ccall librrjl.rrjl_object_wire_set_lifespan(live(x.obj)::Ptr{Cvoid}, x.name::Cstring,
                                                       sizeof(x.name)::Csize_t, Int32(ms)::Int32)::Int32)
end

function try_in_value(r::WireUnicastReceiver)
    x = take_value((o, s, n) -> @ccall librrjl.rrjl_object_wire_in_value(
        live(r.obj)::Ptr{Cvoid}, r.name::Cstring, sizeof(r.name)::Csize_t, o::Ptr{Ptr{Cvoid}}, s::Ptr{Int64},
        n::Ptr{Int32})::Int32)
    x === nothing ? nothing : (unpack(x[1], r.member.type, r.obj.node.types), TimeSpec(x[2]))
end
in_value(r::WireUnicastReceiver) = value_or_throw(try_in_value(r), "in")

"""Call `f(value, timespec)` when a client sends a value (coalesced)."""
function add_value_listener(f, r::WireUnicastReceiver)
    push!(r.listeners, f)
    f
end

"""Send `v` to every connected endpoint; returns the number of endpoints."""
function send_packet(p::ServicePipe, v)
    e = pack_value(v, p.member.type, p.obj.node.types)
    n = Ref{Int32}(0)
    GC.@preserve e check(@ccall librrjl.rrjl_object_pipe_send(live(p.obj)::Ptr{Cvoid}, p.name::Cstring,
                                                              sizeof(p.name)::Csize_t, e.ptr::Ptr{Cvoid},
                                                              n::Ptr{Int32})::Int32)
    Int(n[])
end

function try_receive_packet(p::ServicePipe)
    e = take_elem(o -> @ccall librrjl.rrjl_object_pipe_receive(live(p.obj)::Ptr{Cvoid}, p.name::Cstring,
                                                               sizeof(p.name)::Csize_t, o::Ptr{Ptr{Cvoid}})::Int32)
    e === nothing ? nothing : Some(unpack(e, p.member.type, p.obj.node.types))
end

function receive_packet(p::ServicePipe)
    r = try_receive_packet(p)
    r === nothing && throw(RRError("RobotRaconteur.InvalidOperation", "no packet is waiting"))
    something(r)
end

function available(p::ServicePipe)
    n = Ref{Int64}(0)
    check(@ccall librrjl.rrjl_object_pipe_available(live(p.obj)::Ptr{Cvoid}, p.name::Cstring,
                                                    sizeof(p.name)::Csize_t, n::Ptr{Int64})::Int32)
    Int(n[])
end

"""Call `f(p)` when packets are waiting (coalesced: receive until none is left)."""
function add_packet_listener(f, p::ServicePipe)
    push!(p.listeners, f)
    f
end

# A new connection to a service wire or pipe in connections mode.
function handle_connected(o::ServiceObject, member::String, code::Int64, handle::Ptr{Cvoid})
    x = get(o.streams, member, nothing)
    if code == STREAM_WIRE_CONNECTED
        w = wire_connection(handle, o, o.node, o.node.types, smember(o, member, :wire))
        x isa WireServer ? run_listeners(x.listeners, w) : close(w)
    else
        p = pipe_endpoint(handle, o, o.node, o.node.types, smember(o, member, :pipe))
        x isa PipeServer ? run_listeners(x.listeners, p) : close(p)
    end
end
handle_connected(_, ::String, code::Int64, handle::Ptr{Cvoid}) =
    code == STREAM_WIRE_CONNECTED ? @ccall(librrjl.rrjl_wireconn_free(handle::Ptr{Cvoid})::Cvoid) :
                                    @ccall(librrjl.rrjl_pipeep_free(handle::Ptr{Cvoid})::Cvoid)

# A service object's stream notification: member names the wire or pipe.
function handle_stream(o::ServiceObject, member::String, code::Int64)
    x = get(o.streams, member, nothing)
    if x isa WireUnicastReceiver && code == STREAM_WIRE_VALUE && !isempty(x.listeners)
        r = try_in_value(x)
        r === nothing || run_listeners(x.listeners, r[1], r[2])
    elseif x isa ServicePipe && code == STREAM_PIPE_PACKET
        run_listeners(x.listeners, x)
    end
end
