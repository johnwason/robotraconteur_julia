# A simulated Reynard the Robot: a robot that drives on a plane and has a three-joint arm.
# A plain Julia object serving experimental.reynard_the_robot.Reynard.
#
# The service reads members with getproperty: a property returns its value, and a function
# member returns a callable. Writes go through setproperty!.

using RobotRaconteur

const UPDATE_PERIOD = 0.02
const STATE_TYPE = "experimental.reynard_the_robot.ReynardState"

mutable struct ReynardSim
    lock::ReentrantLock
    start::Float64
    last::Float64
    robot_pos::Vector{Float64}
    robot_vel::Vector{Float64}
    robot_end::Union{Nothing,Float64}
    arm_pos::Vector{Float64}
    arm_vel::Vector{Float64}
    arm_end::Union{Nothing,Float64}
    color::Vector{Float64}
    obj::Union{Nothing,ServiceObject}       # set by serve_reynard
    state::Union{Nothing,WireBroadcaster}
    timer::Union{Nothing,Timer}
end

function ReynardSim()
    t = time()
    ReynardSim(ReentrantLock(), t, t, [0.0, 0.0], [0.0, 0.0], nothing, [0.0, 0.0, 0.0], [0.0, 0.0, 0.0], nothing,
               [0.929, 0.49, 0.192], nothing, nothing, nothing)
end

invalid_argument(msg) = throw(RRError("RobotRaconteur.InvalidArgument", msg))
finite!(v...) = all(isfinite, v) || invalid_argument("value must be finite")
motion_end(timeout) = timeout <= 0 ? nothing : time() + timeout

function sleep_until(t)
    while (left = t - time()) > 0
        sleep(left)
    end
end

function move(pos, vel, dt, finish, t)
    finish !== nothing && t > finish && (dt -= t - finish)
    pos .+ vel .* max(dt, 0.0)
end

# Move the simulation from r.last to t; a motion stops exactly at its end time, however late
# this runs. Called with r.lock held, before every read and every change.
function advance!(r::ReynardSim, t = time())
    dt = t - r.last
    dt > 0 || return
    r.robot_pos = move(r.robot_pos, r.robot_vel, dt, r.robot_end, t)
    if r.robot_end !== nothing && t >= r.robot_end
        r.robot_vel = [0.0, 0.0]; r.robot_end = nothing
    end
    r.arm_pos = move(r.arm_pos, r.arm_vel, dt, r.arm_end, t)
    if r.arm_end !== nothing && t >= r.arm_end
        r.arm_vel = [0.0, 0.0, 0.0]; r.arm_end = nothing
    end
    r.last = t
end

function state_of(r::ReynardSim)
    @lock r.lock begin
        advance!(r)
        RRStructure(STATE_TYPE; time = r.last - r.start, robot_position = copy(r.robot_pos),
                    arm_position = copy(r.arm_pos), robot_velocity = copy(r.robot_vel),
                    arm_velocity = copy(r.arm_vel))
    end
end

# ---- members

function teleport(r::ReynardSim, x, y)
    finite!(x, y)
    @lock r.lock (advance!(r); r.robot_pos = [x, y])
    nothing
end

function setf_arm_position(r::ReynardSim, q1, q2, q3)
    finite!(q1, q2, q3)
    @lock r.lock (advance!(r); r.arm_pos = [q1, q2, q3]; r.arm_vel = [0.0, 0.0, 0.0])
    nothing
end

getf_arm_position(r::ReynardSim) = @lock r.lock (advance!(r); copy(r.arm_pos))
robot_position(r::ReynardSim) = @lock r.lock (advance!(r); copy(r.robot_pos))

function drive_robot(r::ReynardSim, vel_x, vel_y, timeout, wait)
    finite!(vel_x, vel_y, timeout)
    wait && timeout <= 0 && invalid_argument("wait requires a timeout")
    t_end = @lock r.lock (advance!(r); r.robot_vel = [vel_x, vel_y]; r.robot_end = motion_end(timeout))
    wait && sleep_until(t_end)
    nothing
end

function drive_arm(r::ReynardSim, q1, q2, q3, timeout, wait)
    finite!(q1, q2, q3, timeout)
    wait && timeout <= 0 && invalid_argument("wait requires a timeout")
    t_end = @lock r.lock (advance!(r); r.arm_vel = [q1, q2, q3]; r.arm_end = motion_end(timeout))
    wait && sleep_until(t_end)
    nothing
end

function say(r::ReynardSim, message)
    send_event(getfield(r, :obj), "new_message", message)
    nothing
end

function set_color!(r::ReynardSim, c)
    length(c) == 3 || invalid_argument("color must have 3 elements")
    finite!(c...)
    all(v -> 0 <= v <= 1, c) || invalid_argument("color elements must be between 0 and 1")
    @lock r.lock setfield!(r, :color, Float64.(collect(c)))
end

# ---- what the service sees

const FUNCTIONS = (:teleport, :setf_arm_position, :getf_arm_position, :drive_robot, :drive_arm, :say)

function Base.getproperty(r::ReynardSim, s::Symbol)
    s in FUNCTIONS && return (args...) -> getfield(@__MODULE__, s)(r, args...)
    s === :robot_position && return robot_position(r)
    s === :color && return @lock getfield(r, :lock) copy(getfield(r, :color))
    getfield(r, s)
end

Base.setproperty!(r::ReynardSim, s::Symbol, v) =
    s === :color ? set_color!(r, v) : setfield!(r, s, convert(fieldtype(ReynardSim, s), v))

"""Serve `r` as service `name` on node, and start publishing its state every 20 ms."""
function serve_reynard(node::Node, r::ReynardSim; name = "reynard")
    register_service_type(node, read(joinpath(@__DIR__, "experimental.reynard_the_robot.robdef"), String))
    obj = ServiceObject(node, "experimental.reynard_the_robot.Reynard", r)
    svc = register_service(node, name, obj)
    r.obj = obj
    r.state = WireBroadcaster(obj, "state")
    set_out_value(r.state, state_of(r))    # so clients can peek before the first update
    r.timer = Timer(UPDATE_PERIOD; interval = UPDATE_PERIOD) do _
        try
            set_out_value(r.state, state_of(r))
        catch e
            @warn "Reynard state update failed" exception = e
        end
    end
    svc
end

function Base.close(r::ReynardSim)
    r.timer === nothing || close(r.timer)
    r.timer = nothing
end
