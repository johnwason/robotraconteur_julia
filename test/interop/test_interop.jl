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
include(joinpath(@__DIR__, "..", "support", "service_test2_values.jl"))
include(joinpath(@__DIR__, "..", "support", "clienttests", "service_test_client.jl"))
include(joinpath(@__DIR__, "..", "support", "clienttests", "service_test_client2.jl"))
include(joinpath(@__DIR__, "..", "support", "clienttests", "service_test_client3.jl"))

const URL1 = TestServer.url("RobotRaconteurTestService")
const URL1_AUTH = TestServer.url("RobotRaconteurTestService_auth")
const URL2 = TestServer.url("RobotRaconteurTestService2")
const URL3 = TestServer.url("RobotRaconteurTestService3")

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
        @testset "TestService3" begin
            T2 = ServiceTestClient2
            function member_test2(f)
                c = connect_service(node, URL2)
                try
                    f(c)
                finally
                    disconnect(c)
                end
            end
            for (name, f) in (("wire peek poke", T2.test_wire_peek_poke), ("async wire peek poke", T2.test_async_wire_peek_poke),
                              ("enums", T2.test_enums), ("pods", T2.test_pods), ("generators", T2.test_generators),
                              ("memories", T2.test_memories), ("named arrays", T2.test_named_arrays),
                              ("named array memories", T2.test_named_array_memories), ("complex", T2.test_complex),
                              ("complex memories", T2.test_complex_memories), ("nolock", T2.test_no_lock),
                              ("bools", T2.test_bools), ("bool memories", T2.test_bool_memories),
                              ("exception params", T2.test_exception_params))
                @testset "$name" begin timed(() -> member_test2(f), name) end
            end
            @testset "full test" begin timed(() -> T2.run_full_test(node, URL2), "TS3 full test", 300) end
            # test_servicetest2_types of test_service2.py: teststruct3 through the node's own
            # registered types (the C++ server's types are only pulled by the clients above)
            @testset "teststruct3 with local types" begin
                n2 = RR.Node(name = "experimental.julia_interop_types")
                try
                    dir = joinpath(get(ENV, "RR_SOURCE_DIR", ""), "test", "robdef")
                    for s in ("TestService2", "TestService1", "TestService3", "TestService5")
                        RR.register_service_type(n2, read(joinpath(dir, "com.robotraconteur.testing.$s.robdef"), String))
                    end
                    t = RR.parse_type("com.robotraconteur.testing.TestService3.teststruct3")
                    s1 = ServiceTest2Values.fill_teststruct3(1000)
                    @test ServiceTest2Values.verify_teststruct3(RR.unpack(RR.pack_value(s1, t, n2.types), t, n2.types), 1000)
                finally
                    RR.shutdown(n2)
                end
            end
        end
        @testset "TestService5" begin
            T3 = ServiceTestClient3
            @testset "full test" begin timed(() -> T3.run_full_test(node, URL3), "TS5 full test") end
        end
    end
finally
    RR.shutdown(node)
    TestServer.stop(server)
end
