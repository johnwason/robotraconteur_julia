# Reynard the Robot service:
#   julia --project=../.. reynard_service.jl [port]     (default port 29200)
using RobotRaconteur
include(joinpath(@__DIR__, "reynard_sim.jl"))

port = isempty(ARGS) ? 29200 : parse(Int, ARGS[1])
node = Node(name = "experimental.reynard_the_robot")
robot = ReynardSim()
try
    start_tcp_server(node, port)
    serve_reynard(node, robot)
    println("Reynard the Robot service started on rr+tcp://localhost:$port?service=reynard")
    println("Press Ctrl-C to quit")
    wait(Condition())
catch e
    e isa InterruptException || rethrow()
finally
    close(robot)
    RobotRaconteur.shutdown(node)
end
