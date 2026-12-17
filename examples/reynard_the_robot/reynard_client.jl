# Reynard the Robot client:
#   julia --project=../.. reynard_client.jl [url]     (default rr+tcp://localhost:29200?service=reynard)
using RobotRaconteur

module ReynardClient

using RobotRaconteur

deg(d) = d * pi / 180

"""Drive the robot through a short demo, printing to out."""
function run(node, url, out = stdout)
    c = connect_service(node, url)
    try
        add_event_listener(msg -> println(out, msg), c, "new_message")

        state, _ = peek_in_value(c, "state")
        println(out, state.robot_position)
        println(out, state.arm_position)

        call_function(c, "teleport", 0.1, -0.2)
        call_function(c, "drive_robot", 0.5, -0.2, -1.0, false)
        sleep(1)
        call_function(c, "drive_robot", 0.0, 0.0, -1.0, false)

        call_function(c, "setf_arm_position", deg(100), deg(-30), deg(-70))
        call_function(c, "drive_arm", deg(10), deg(-30), deg(-15), 1.5, true)

        set_property(c, "color", [1.0, 0.0, 0.0])
        println(out, get_property(c, "color"))
        sleep(1)
        set_property(c, "color", [0.929, 0.49, 0.192])

        try
            set_property(c, "color", [2.0, 0.0, 0.0])
        catch e
            e isa RRError || rethrow()
            println(out, "expected error: ", e.message)
        end

        call_function(c, "say", "Hello, World From Julia!")
        sleep(0.1)
    finally
        disconnect(c)
    end
end

end

if abspath(PROGRAM_FILE) == @__FILE__
    url = isempty(ARGS) ? "rr+tcp://localhost:29200?service=reynard" : ARGS[1]
    node = Node()
    try
        ReynardClient.run(node, url)
    finally
        RobotRaconteur.shutdown(node)
    end
end
