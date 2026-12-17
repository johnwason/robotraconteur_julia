# Node services: timers on the node's clock, log records, and node time.

const STREAM_TIMER = 6
const STREAM_LOG = 100

# ---- timers

"""A timer of a node: calls its handler (in a task) every period, or once."""
mutable struct RRTimer
    ptr::Ptr{Cvoid}
    node::Node
    id::Int64
    handler::Any
    oneshot::Bool
    busy::Threads.Atomic{Bool}   # the handler is running: later ticks are skipped
end

"""
    create_timer(f, node, period; oneshot=false, start=true) -> RRTimer

Call `f(timer)` every `period` seconds (once if `oneshot`), in its own task. A tick that comes
while the handler still runs is skipped: ticks never queue up.
"""
function create_timer(f, node::Node, period::Real; oneshot::Bool = false, start::Bool = true)
    d = node.d
    id = new_id(d)
    ns = round(Int64, period * 1e9)
    p = checkptr(@ccall librrjl.rrjl_timer_new(alive(node)::Ptr{Cvoid}, d.q::Ptr{Cvoid}, ns::Int64,
                                               Int32(oneshot)::Int32, id::Int64)::Ptr{Cvoid})
    t = RRTimer(p, node, id, f, oneshot, Threads.Atomic{Bool}(false))
    @lock d.lock d.listeners[id] = t
    finalizer(t) do x
        x.ptr == C_NULL || @ccall librrjl.rrjl_timer_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
    start && start_timer(t)
    t
end

function tlive(t::RRTimer)
    t.ptr == C_NULL && throw(RRError("RobotRaconteur.InvalidOperation", "the timer was closed"))
    t.ptr
end

start_timer(t::RRTimer) = check(@ccall librrjl.rrjl_timer_start(tlive(t)::Ptr{Cvoid})::Int32)
stop_timer(t::RRTimer) = check(@ccall librrjl.rrjl_timer_stop(tlive(t)::Ptr{Cvoid})::Int32)
isrunning(t::RRTimer) = t.ptr != C_NULL && (@ccall librrjl.rrjl_timer_running(t.ptr::Ptr{Cvoid})::Int32) != 0

function handle_stream(t::RRTimer, ::String, code::Int64)
    code == STREAM_TIMER || return
    Threads.atomic_cas!(t.busy, false, true) && return   # the previous tick's handler still runs
    errormonitor(@async try
        t.handler(t)
    finally
        t.busy[] = false
    end)
end

function Base.close(t::RRTimer)
    t.ptr == C_NULL && return
    @ccall librrjl.rrjl_timer_free(t.ptr::Ptr{Cvoid})::Cvoid
    t.ptr = C_NULL
    unregister_listener(t.node.d, t.id)
    return
end

# ---- log records

struct LogTarget
    f::Any
end

const LOG_LEVEL_NAMES = ("TRACE", "DEBUG", "INFO", "WARNING", "ERROR", "FATAL")

"""
    set_log_handler(f, node)

Call `f(level::String, text::String)` for each of the node's log records (at or above the
node's level, see `set_log_level`), in the dispatcher's task. `set_log_handler(nothing, node)`
restores the default (standard error).
"""
function set_log_handler(f, node::Node)
    d = node.d
    old = get(node_log_ids, objectid(node), 0)
    unregister_listener(d, old)
    if f === nothing
        delete!(node_log_ids, objectid(node))
        check(@ccall librrjl.rrjl_node_set_log_handler(alive(node)::Ptr{Cvoid}, C_NULL::Ptr{Cvoid}, 0::Int64)::Int32)
        return
    end
    id = register_listener(d, LogTarget(f))
    node_log_ids[objectid(node)] = id
    check(@ccall librrjl.rrjl_node_set_log_handler(alive(node)::Ptr{Cvoid}, d.q::Ptr{Cvoid}, id::Int64)::Int32)
    f
end
const node_log_ids = Dict{UInt,Int64}()

function handle_stream(t::LogTarget, text::String, code::Int64)
    code >= STREAM_LOG || return
    lvl = Int(code - STREAM_LOG)
    name = 1 <= lvl + 1 <= length(LOG_LEVEL_NAMES) ? LOG_LEVEL_NAMES[lvl+1] : string(lvl)
    try
        t.f(name, text)
    catch e
        @error "RobotRaconteur: log handler failed" exception = (e, catch_backtrace())
    end
end

"""The node's current time (its clock, as wire timestamps use)."""
function node_time(node::Node)
    s = Ref{Int64}(0); ns = Ref{Int32}(0)
    check(@ccall librrjl.rrjl_node_time(alive(node)::Ptr{Cvoid}, s::Ptr{Int64}, ns::Ptr{Int32})::Int32)
    TimeSpec(s[], ns[])
end
