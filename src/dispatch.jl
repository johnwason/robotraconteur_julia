# The dispatch queue and its drainer task (CLAUDE.md D2, D3).
#
# Core threads post events to a native queue and wake Julia with uv_async_send on the handle
# of a Base.AsyncCondition. One Julia task waits on the condition and drains the queue. Blocking
# calls start an async op and wait on a Channel that the drainer fills, so no Julia thread
# ever blocks inside ccall waiting for the network.

const EV_TEST = Int32(1)
const EV_OP = Int32(2)
const EV_EVENT = Int32(3)
const EV_REQUEST = Int32(4)
const EV_STREAM = Int32(6)

const STREAM_WIRE_VALUE = 1
const STREAM_WIRE_CLOSED = 2
const STREAM_PIPE_PACKET = 3
const STREAM_PIPE_CLOSED = 4
const STREAM_WIRE_CONNECTED = 7
const STREAM_PIPE_CONNECTED = 8
const STREAM_PIPE_ACK = 9

"""Result of an async op, extracted from its queue event by the drainer."""
struct OpResult
    error::Union{Nothing,RRError}
    elems::Vector{Any}          # Elem or nothing, in order
    client::Ptr{Cvoid}          # a connect or objref result (owned by the receiver), or C_NULL
    handle::Ptr{Cvoid}          # a wire connection or pipe endpoint (owned by the receiver), or C_NULL
    value::Int64                # an integer result (a pipe packet number)
    ts::Tuple{Int64,Int32}      # a wire value's timestamp
    text::String                # a text result (discovery records)
end

mutable struct Dispatcher
    q::Ptr{Cvoid}
    cond::Base.AsyncCondition
    task::Union{Nothing,Task}
    lock::ReentrantLock
    ops::Dict{Int64,Channel{OpResult}}
    listeners::Dict{Int64,Any}       # listener id -> Client, wire connection, pipe endpoint, ...
    services::Dict{Int64,Any}        # service object id -> ServiceObject
    next_id::Threads.Atomic{Int64}
    closed::Bool
    test_handler::Any                # f(id) for RRJL_EV_TEST events, or nothing
    handled::Threads.Atomic{Int64}   # events drained, for diagnostics
end

function Dispatcher()
    cond = Base.AsyncCondition()
    wake = cglobal(:uv_async_send)
    q = checkptr(@ccall librrjl.rrjl_queue_new(wake::Ptr{Cvoid}, cond.handle::Ptr{Cvoid})::Ptr{Cvoid})
    d = Dispatcher(q, cond, nothing, ReentrantLock(), Dict{Int64,Channel{OpResult}}(), Dict{Int64,Any}(),
                   Dict{Int64,Any}(), Threads.Atomic{Int64}(1), false, nothing, Threads.Atomic{Int64}(0))
    d.task = errormonitor(@async drain_loop(d))
    return d
end

const DEFAULT_DISPATCHER = Ref{Union{Nothing,Dispatcher}}(nothing)
const DEFAULT_LOCK = ReentrantLock()

"""The process's default dispatcher, created on first use."""
function dispatcher()
    @lock DEFAULT_LOCK begin
        d = DEFAULT_DISPATCHER[]
        if d === nothing || d.closed
            d = Dispatcher()
            DEFAULT_DISPATCHER[] = d
        end
        return d
    end
end

new_id(d::Dispatcher) = Threads.atomic_add!(d.next_id, Int64(1))

"""Close the queue (later posts are refused, queued events dropped), then stop the drainer."""
function Base.close(d::Dispatcher)
    d.closed && return
    d.closed = true
    # Order matters: after rrjl_queue_close returns, no core thread calls uv_async_send on
    # the condition's handle, so closing the condition is safe.
    @ccall librrjl.rrjl_queue_close(d.q::Ptr{Cvoid})::Cvoid
    close(d.cond)
    d.task === nothing || wait(d.task)
    @lock d.lock begin
        for (_, ch) in d.ops
            close(ch)
        end
        empty!(d.ops)
    end
    @ccall librrjl.rrjl_queue_free(d.q::Ptr{Cvoid})::Cvoid
    d.q = C_NULL
    return
end

posted_total(d::Dispatcher) = @ccall librrjl.rrjl_queue_posted_total(d.q::Ptr{Cvoid})::UInt64

function drain_loop(d::Dispatcher)
    while true
        # The drainer is long-lived, and a task runs in the world age it started in (Julia
        # >= 1.12), so user callbacks defined later would be "too new". One invokelatest per
        # wake (not per event) runs the drain, and the tasks it spawns, in the latest world.
        Base.invokelatest(drain, d)
        d.closed && return
        try
            wait(d.cond)
        catch e
            e isa EOFError && return   # the condition was closed
            rethrow()
        end
    end
end

# Events handled before the drainer yields: a producer that never lets the queue empty must
# not starve the other tasks on the drainer's thread.
const DRAIN_BATCH = 256

function drain(d::Dispatcher)
    n = 0
    while !d.closed
        ev = @ccall librrjl.rrjl_queue_pop(d.q::Ptr{Cvoid})::Ptr{Cvoid}
        ev == C_NULL && return
        try
            handle_event(d, ev)
        catch e
            @error "RobotRaconteur: error while handling a queued event" exception = (e, catch_backtrace())
        finally
            @ccall librrjl.rrjl_event_free(ev::Ptr{Cvoid})::Cvoid
        end
        Threads.atomic_add!(d.handled, Int64(1))
        (n += 1) % DRAIN_BATCH == 0 && yield()
    end
end

function event_error(ev::Ptr{Cvoid})
    (@ccall librrjl.rrjl_event_status(ev::Ptr{Cvoid})::Int32) == 0 && return nothing
    name = Ref{Ptr{UInt8}}(); nlen = Ref{Csize_t}()
    msg = Ref{Ptr{UInt8}}(); mlen = Ref{Csize_t}()
    @ccall librrjl.rrjl_event_error(ev::Ptr{Cvoid}, name::Ptr{Ptr{UInt8}}, nlen::Ptr{Csize_t},
                                    msg::Ptr{Ptr{UInt8}}, mlen::Ptr{Csize_t})::Cvoid
    sub = Ref{Ptr{UInt8}}(); slen = Ref{Csize_t}()
    pe = @ccall librrjl.rrjl_event_error_detail(ev::Ptr{Cvoid}, sub::Ptr{Ptr{UInt8}}, slen::Ptr{Csize_t})::Ptr{Cvoid}
    RRError(unsafe_string(name[], nlen[]), unsafe_string(msg[], mlen[]); sub_name = unsafe_string(sub[], slen[]),
            param = pe == C_NULL ? nothing : error_param(pe))
end

function event_member(ev::Ptr{Cvoid})
    name = Ref{Ptr{UInt8}}(); nlen = Ref{Csize_t}()
    @ccall librrjl.rrjl_event_member(ev::Ptr{Cvoid}, name::Ptr{Ptr{UInt8}}, nlen::Ptr{Csize_t})::Cvoid
    unsafe_string(name[], nlen[])
end

function event_elems(ev::Ptr{Cvoid})
    n = @ccall librrjl.rrjl_event_elem_count(ev::Ptr{Cvoid})::Int32
    out = Vector{Any}(undef, n)
    for i in 0:n-1
        p = @ccall librrjl.rrjl_event_elem(ev::Ptr{Cvoid}, i::Int32)::Ptr{Cvoid}
        out[i+1] = p == C_NULL ? nothing : Elem(p)
    end
    out
end

function handle_event(d::Dispatcher, ev::Ptr{Cvoid})
    kind = @ccall librrjl.rrjl_event_kind(ev::Ptr{Cvoid})::Int32
    id = @ccall librrjl.rrjl_event_id(ev::Ptr{Cvoid})::Int64
    if kind == EV_TEST
        h = d.test_handler
        h === nothing || h(id)
    elseif kind == EV_OP
        client = @ccall librrjl.rrjl_event_take_client(ev::Ptr{Cvoid})::Ptr{Cvoid}
        handle = @ccall librrjl.rrjl_event_take_handle(ev::Ptr{Cvoid})::Ptr{Cvoid}
        value = @ccall librrjl.rrjl_event_value(ev::Ptr{Cvoid})::Int64
        sec = Ref{Int64}(0); nsec = Ref{Int32}(0)
        @ccall librrjl.rrjl_event_timespec(ev::Ptr{Cvoid}, sec::Ptr{Int64}, nsec::Ptr{Int32})::Cvoid
        res = OpResult(event_error(ev), event_elems(ev), client, handle, value, (sec[], nsec[]), event_member(ev))
        ch = @lock d.lock pop!(d.ops, id, nothing)
        if ch === nothing
            # Nobody waits (the waiter gave up): release what the op produced. A handle's
            # type is known only to its waiter, so an orphaned one leaks (rare: a waiter
            # leaves only when the dispatcher closes).
            client == C_NULL || @ccall librrjl.rrjl_client_free(client::Ptr{Cvoid})::Cvoid
        else
            put!(ch, res)
        end
    elseif kind == EV_EVENT
        c = @lock d.lock get(d.listeners, id, nothing)
        c === nothing || dispatch_client_event(c, event_member(ev), event_elems(ev))
    elseif kind == EV_REQUEST
        req = @ccall librrjl.rrjl_event_take_request(ev::Ptr{Cvoid})::Ptr{Cvoid}
        target = @lock d.lock begin
            t = get(d.services, id, nothing)
            t === nothing ? get(d.listeners, id, nothing) : t
        end
        args = event_elems(ev)
        member = event_member(ev)
        if target === nothing
            @ccall librrjl.rrjl_request_free(req::Ptr{Cvoid})::Cvoid   # answered with an error
        else
            # Each request runs in its own task, so a handler may itself make blocking RR calls
            # (whose completions this drainer delivers) without deadlock.
            errormonitor(@async handle_request(target, req, member, args))
        end
    elseif kind == EV_STREAM
        target = @lock d.lock begin
            t = get(d.listeners, id, nothing)
            t === nothing ? get(d.services, id, nothing) : t
        end
        code = @ccall librrjl.rrjl_event_value(ev::Ptr{Cvoid})::Int64
        if code == STREAM_WIRE_CONNECTED || code == STREAM_PIPE_CONNECTED
            handle = @ccall librrjl.rrjl_event_take_handle(ev::Ptr{Cvoid})::Ptr{Cvoid}
            handle == C_NULL || handle_connected(target, event_member(ev), code, handle)
        else
            target === nothing || handle_stream(target, event_member(ev), code)
        end
    end
    return
end

"""Start an op: returns its id and the channel its result arrives on."""
function start_op(d::Dispatcher)
    id = new_id(d)
    ch = Channel{OpResult}(1)
    @lock d.lock d.ops[id] = ch
    return id, ch
end

cancel_op(d::Dispatcher, id::Int64) = @lock d.lock delete!(d.ops, id)

"""Wait for an op's result; throws its error."""
function await_op(ch::Channel{OpResult})
    res = try
        take!(ch)
    catch e
        e isa InvalidStateException && throw(RRError("RobotRaconteur.OperationAborted", "the dispatcher was closed"))
        rethrow()
    end
    res.error === nothing || throw(res.error)
    return res
end
