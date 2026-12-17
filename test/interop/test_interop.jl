# Runs the ported client tests (test/support/clienttests) against the core's C++ test server
# (robotraconteur_test_server, $RR_TEST_BIN), as the core's test_service.py, test_service2.py
# and test_service3.py do.

using Test
using RobotRaconteur
const RR = RobotRaconteur
include(joinpath(@__DIR__, "..", "support", "test_vectors.jl"))
include(joinpath(@__DIR__, "..", "support", "test_server.jl"))
include(joinpath(@__DIR__, "..", "support", "lfsr.jl"))
include(joinpath(@__DIR__, "..", "support", "client_util.jl"))
include(joinpath(@__DIR__, "..", "support", "clienttests", "service_test_client.jl"))

const URL1 = TestServer.url("RobotRaconteurTestService")
const URL1_AUTH = TestServer.url("RobotRaconteurTestService_auth")

# Runs f in a task; a hang fails the test file with the test's name instead of running into
# test.sh's timeout.
function timed(f, name, secs = 120)
    t = Threads.@spawn f()
    t0 = time()
    while !istaskdone(t)
        time() - t0 > secs && error("$name: timed out after $secs s")
        sleep(0.05)
    end
    fetch(t)
end

server = TestServer.start()
node = RR.Node(name = "experimental.julia_interop_client", request_timeout_ms = 30_000)
try
    @testset "interop ($(Threads.nthreads()) threads)" begin
        @testset "TestService1" begin
            T1 = ServiceTestClient1
            function member_test(f)
                c = connect_service(node, URL1)
                try
                    f(c)
                finally
                    disconnect(c)
                end
            end
            @testset "properties" begin timed(() -> member_test(T1.test_properties), "properties") end
            @testset "functions" begin timed(() -> member_test(T1.test_functions), "functions") end
            @testset "events" begin timed(() -> member_test(T1.test_events), "events") end
            @testset "objrefs" begin timed(() -> member_test(T1.test_objrefs), "objrefs") end
            @testset "pipes" begin timed(() -> member_test(T1.test_pipes), "pipes") end
            @testset "callbacks" begin timed(() -> member_test(T1.test_callbacks), "callbacks") end
            @testset "wires" begin timed(() -> member_test(T1.test_wires), "wires") end
            @testset "memories" begin timed(() -> member_test(T1.test_memories), "memories") end
            @testset "attributes" begin
                member_test() do c
                    a = service_attributes(c)
                    @test a["test"].data == "This is a test attribute"
                    @test a["test2"].data == Int32[42]   # a varvalue scalar is a 1-element array
                end
            end
            @testset "authentication" begin timed(() -> T1.test_authentication(node, URL1_AUTH), "authentication") end
            @testset "object lock" begin timed(() -> T1.test_object_lock(node, URL1_AUTH), "object lock") end
            @testset "monitor lock" begin timed(() -> T1.test_monitor_lock(node, URL1), "monitor lock") end
            @testset "async" begin timed(() -> T1.test_async(node, URL1_AUTH), "async") end
            @testset "authenticated large transfer" begin timed(() -> T1.test_authenticated_large_transfer(node, URL1_AUTH), "authenticated large transfer") end
            @testset "full test" begin timed(() -> T1.run_full_test(node, URL1, URL1_AUTH), "full test") end
        end
    end
finally
    RR.shutdown(node)
    TestServer.stop(server)
end
