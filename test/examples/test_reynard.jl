# Runs the Reynard the Robot example client against the example service, over TCP on localhost.

using Test
using RobotRaconteur
const RR = RobotRaconteur
const EX = joinpath(@__DIR__, "..", "..", "examples", "reynard_the_robot")
include(joinpath(EX, "reynard_sim.jl"))
include(joinpath(EX, "reynard_client.jl"))

const PORT = 22361
const URL = "rr+tcp://localhost:$PORT?service=reynard"

snode = Node(name = "experimental.reynard_the_robot")
cnode = Node()
robot = ReynardSim()
try
    start_tcp_server(snode, PORT)
    serve_reynard(snode, robot)
    @testset "reynard example ($(Threads.nthreads()) threads)" begin
        @testset "client" begin
            out = IOBuffer()
            ReynardClient.run(cnode, URL, out)
            lines = split(String(take!(out)), '\n')
            @test lines[1] == "[0.0, 0.0]"
            @test lines[2] == "[0.0, 0.0, 0.0]"
            @test lines[3] == "[1.0, 0.0, 0.0]"
            @test occursin(r"^expected error: .*between 0 and 1", lines[4])
            @test lines[5] == "Hello, World From Julia!"

            pos = robot.robot_position
            @test pos[1] ≈ 0.1 + 0.5 atol = 0.1
            @test pos[2] ≈ -0.2 - 0.2 atol = 0.1
            deg = ReynardClient.deg
            arm = robot.getf_arm_position()
            @test arm[1] ≈ deg(100 + 15) atol = 0.05
            @test arm[2] ≈ deg(-30 - 45) atol = 0.05
            @test arm[3] ≈ deg(-70 - 22.5) atol = 0.05
            @test robot.color == [0.929, 0.49, 0.192]
        end
        @testset "state wire" begin
            c = connect_service(cnode, URL)
            try
                w = connect_wire(c, "state")
                t0 = in_value(w).time
                sleep(0.1)
                @test in_value(w).time > t0
                @test_throws RRError call_function(c, "drive_robot", 1.0, 0.0, -1.0, true)
                close(w)
            finally
                disconnect(c)
            end
        end
    end
finally
    close(robot)
    RR.shutdown(cnode)
    RR.shutdown(snode)
end
