# Generators. Client: `call_generator` (or `call_function` on a generator function) returns an
# RRGenerator; one without a parameter is a Julia iterator. Service: the handler of a generator
# function returns a callable `f(param)` for a generator with a parameter; without one, either
# a function `f()` or any Julia iterable. A callable ends the iteration by throwing
# `StopIteration()`. Close and abort call `close(x)` on the returned value if it has a method.

"""Thrown by a service's generator function to end the iteration; raised by `next_value` at the end."""
struct StopIteration <: Exception end

const STOP_NAME = "RobotRaconteur.StopIteration"
const STREAM_GENERATOR_RELEASED = 5
const REQ_NEXT = Int32(5)
const REQ_CLOSE = Int32(6)
const REQ_ABORT = Int32(7)

# ---- client

mutable struct RRGenerator
    ptr::Ptr{Cvoid}
    client::Client
    rtype::Union{Nothing,TypeDef}     # nothing for void
    ptype::Union{Nothing,TypeDef}     # nothing without a parameter
    done::Bool
end

function generator_types(m::MemberDef)
    params = m.params
    ptype = nothing
    if !isempty(params) && params[end].container == CONTAINER_GENERATOR
        ptype = remove_container(params[end])
        params = params[1:end-1]
    end
    rtype = m.type === nothing || m.type.datatype == DT_VOID ? nothing : remove_container(m.type)
    rtype, ptype, params
end

is_generator(m::MemberDef) = m.kind == :function &&
    ((m.type !== nothing && m.type.container == CONTAINER_GENERATOR) ||
     (!isempty(m.params) && m.params[end].container == CONTAINER_GENERATOR))

"""Call generator function `name` with `args` (without the generator parameter)."""
function call_generator(c::Client, name::AbstractString, args...)
    n = String(name)
    m = member(c, n, :function)
    is_generator(m) || throw(ArgumentError("function $n is not a generator"))
    rtype, ptype, params = generator_types(m)
    elems = pack_args(n, params, args, c.types)
    ptrs = Ptr{Cvoid}[e.ptr for e in elems]
    res = run_op(c.node) do id
        GC.@preserve elems ptrs @ccall librrjl.rrjl_client_call_generator_async(
            live(c)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t, ptrs::Ptr{Ptr{Cvoid}}, Int32(length(ptrs))::Int32,
            id::Int64)::Int32
    end
    g = RRGenerator(res.handle, c, rtype, ptype, false)
    finalizer(g) do x
        x.ptr == C_NULL || @ccall librrjl.rrjl_generator_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
end

function live(g::RRGenerator)
    g.ptr == C_NULL && throw(RRError("RobotRaconteur.InvalidOperation", "the generator was released"))
    alive(g.client.node)
    g.ptr
end

"""
    try_next(g[, param]) -> Some(value) or nothing

The next value (`Some(nothing)` for a void generator), or `nothing` at the end.
"""
function try_next(g::RRGenerator, param...)
    g.done && return nothing
    length(param) == (g.ptype === nothing ? 0 : 1) ||
        throw(ArgumentError(g.ptype === nothing ? "this generator takes no parameter" : "this generator takes a parameter"))
    e = g.ptype === nothing ? nothing : pack_value(param[1], g.ptype, g.client.types)
    d = g.client.node.d
    res = try
        run_op(g.client.node) do id
            GC.@preserve e @ccall librrjl.rrjl_generator_next_async(
                live(g)::Ptr{Cvoid}, d.q::Ptr{Cvoid}, (e === nothing ? C_NULL : e.ptr)::Ptr{Cvoid}, id::Int64)::Int32
        end
    catch err
        if err isa RRError && err.name == STOP_NAME
            g.done = true
            return nothing
        end
        g.done = true     # any other error ends the generator too
        rethrow()
    end
    Some(g.rtype === nothing ? nothing : unpack(isempty(res.elems) ? nothing : res.elems[1], g.rtype, g.client.types))
end

"""The next value; throws `StopIteration()` at the end."""
function next_value(g::RRGenerator, param...)
    r = try_next(g, param...)
    r === nothing && throw(StopIteration())
    something(r)
end

function Base.iterate(g::RRGenerator, _ = nothing)
    g.ptype === nothing || throw(ArgumentError("iterate a generator without a parameter; use next_value(g, param)"))
    r = try_next(g)
    r === nothing ? nothing : (something(r), nothing)
end
Base.IteratorSize(::Type{RRGenerator}) = Base.SizeUnknown()
Base.eltype(::Type{RRGenerator}) = Any

function finish(g::RRGenerator, abort::Bool)
    g.ptr == C_NULL && return
    if !g.done && !g.client.node.shut
        g.done = true
        d = g.client.node.d
        try
            run_op(g.client.node) do id
                @ccall librrjl.rrjl_generator_close_async(g.ptr::Ptr{Cvoid}, d.q::Ptr{Cvoid}, Int32(abort)::Int32,
                                                          id::Int64)::Int32
            end
        catch e
            # Closing reports StopIteration, aborting OperationAborted: both are the expected end.
            (e isa RRError && e.name in (STOP_NAME, "RobotRaconteur.OperationAborted")) || rethrow()
        end
    end
    @ccall librrjl.rrjl_generator_free(g.ptr::Ptr{Cvoid})::Cvoid
    g.ptr = C_NULL
    return
end

"""Close the generator: the service ends it normally."""
Base.close(g::RRGenerator) = finish(g, false)
"""Abort the generator: the service ends it as aborted."""
abort(g::RRGenerator) = finish(g, true)

# ---- service

mutable struct ServiceGenerator
    obj::ServiceObject
    id::Int64
    impl::Any
    state::Any            # the iterate state of an iterable impl
    started::Bool
    rtype::Union{Nothing,TypeDef}
    ptype::Union{Nothing,TypeDef}
    lock::ReentrantLock   # one Next at a time, in order
    ended::Symbol         # :no, or :closed / :aborted after a Close / Abort request
end

# Answer generator function request req with value v (an iterable or a function).
function reply_generator(o::ServiceObject, req::Ptr{Cvoid}, m::MemberDef, v)
    rtype, ptype, _ = generator_types(m)
    d = o.node.d
    id = new_id(d)
    g = ServiceGenerator(o, id, v, nothing, false, rtype, ptype, ReentrantLock(), :no)
    @lock d.lock d.listeners[id] = g
    st = @ccall librrjl.rrjl_request_reply_generator(req::Ptr{Cvoid}, d.q::Ptr{Cvoid}, id::Int64)::Int32
    if st != 0
        unregister_listener(d, id)
        throw(last_error())
    end
end

function release(g::ServiceGenerator)
    unregister_listener(g.obj.node.d, g.id)
end

function handle_stream(g::ServiceGenerator, ::String, code::Int64)
    code == STREAM_GENERATOR_RELEASED && release(g)
end

function next_of(g::ServiceGenerator, args)
    g.ended === :aborted && throw(RRError("RobotRaconteur.OperationAborted", "generator aborted"))
    g.ended === :closed && throw(StopIteration())
    ctx = g.obj.node.types
    if g.ptype !== nothing || g.impl isa Function
        p = g.ptype === nothing ? () : (unpack(args[1], g.ptype, ctx),)
        return g.impl(p...)
    end
    r = g.started ? iterate(g.impl, g.state) : iterate(g.impl)
    g.started = true
    r === nothing && throw(StopIteration())
    g.state = r[2]
    r[1]
end

# A Next, Close or Abort request (see handle_event). Always answers and frees req.
function handle_request(g::ServiceGenerator, req::Ptr{Cvoid}, ::String, args::Vector{Any})
    try
        @lock g.lock begin
            kind = @ccall librrjl.rrjl_request_kind(req::Ptr{Cvoid})::Int32
            if kind == REQ_NEXT
                v = next_of(g, args)
                reply(req, g.rtype === nothing ? nothing : pack_value(v, g.rtype, g.obj.node.types))
            else
                # An impl may define RobotRaconteur.abort; otherwise an abort closes it too.
                if kind == REQ_ABORT && applicable(abort, g.impl)
                    abort(g.impl)
                elseif applicable(close, g.impl) && !(g.impl isa AbstractArray)
                    close(g.impl)
                end
                g.ended = kind == REQ_ABORT ? :aborted : :closed
                reply(req, nothing)
            end
        end
    catch e
        if e isa StopIteration
            @ccall librrjl.rrjl_request_reply_error(req::Ptr{Cvoid}, STOP_NAME::Cstring, sizeof(STOP_NAME)::Csize_t,
                                                    ""::Cstring, 0::Csize_t)::Int32
        else
            reply_error(req, e)
        end
    finally
        @ccall librrjl.rrjl_request_free(req::Ptr{Cvoid})::Cvoid
    end
    return
end
