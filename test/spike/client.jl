# Client spike (Phase 1, step 3): Julia client against the core's C++ test server.
# Scalar and array properties (values from the core's test vectors), functions, errors,
# an event, and concurrent blocking calls from many tasks.

using Test
using RobotRaconteur
const RR = RobotRaconteur
include(joinpath(@__DIR__, "..", "support", "test_vectors.jl"))
include(joinpath(@__DIR__, "..", "support", "test_server.jl"))

function take_with_timeout(ch::Channel, secs)
    t = Timer(secs) do _
        close(ch)
    end
    try
        return take!(ch)
    catch e
        e isa InvalidStateException && error("timed out after $secs s")
        rethrow()
    finally
        close(t)
    end
end

server = TestServer.start()
node = RR.Node(name = "experimental.julia_spike_client", request_timeout_ms = 15_000)
try
    @testset "client spike ($(Threads.nthreads()) threads)" begin
        c = RR.connect_service(node, TestServer.url("RobotRaconteurTestService"))
        @test c isa RR.Client

        @testset "scalar property" begin
            @test RR.get_property(c, "d1") === 12.345
            RR.set_property(c, "d1", 3.456)                       # the server checks the value
            err = try
                RR.set_property(c, "d1", 1.0); nothing
            catch e
                e
            end
            @test err isa RRError                                  # ...and rejects another one
        end

        @testset "numeric array property" begin
            v = RR.get_property(c, "d2")
            @test v isa Vector{Float64}
            @test v == TestVectors.vector(Float64, "ts1.d2.to_client")
            RR.set_property(c, "d2", TestVectors.vector(Float64, "ts1.d2.to_service"))
            # other numeric types through the same path
            @test RR.get_property(c, "i16_2") == TestVectors.vector(Int16, "ts1.i16_2.to_client")
            RR.set_property(c, "i16_2", TestVectors.vector(Int16, "ts1.i16_2.to_service"))
            @test RR.get_property(c, "u64_2") == TestVectors.vector(UInt64, "ts1.u64_2.to_client")
        end

        @testset "functions" begin
            @test RR.call_function(c, "func3", 2.0, 3.5) === 5.5
            @test RR.call_function(c, "meaning_of_life") === Int32(42)
            err = try
                RR.call_function(c, "func_errtest"); nothing
            catch e
                e
            end
            @test err isa RRError
            @test occursin("This is a test", err.message)
            @test_throws InexactError RR.call_function(c, "func3", 2.0, 1 + 2im)
        end

        @testset "event" begin
            got = Channel{Bool}(1)
            RR.add_event_listener(c, "ev1") do
                put!(got, true)
            end
            RR.call_function(c, "func1")                          # fires ev1 from a timer
            @test take_with_timeout(got, 10)
        end

        @testset "concurrent blocking calls from 50 tasks" begin
            results = Vector{Float64}(undef, 50)
            @sync for i in 1:50
                Threads.@spawn results[i] = RR.call_function(c, "func3", Float64(i), 0.5)
            end
            @test results == [i + 0.5 for i in 1:50]
        end

        RR.disconnect(c)
        @test_throws RRError RR.get_property(c, "d1")
    end
finally
    RR.shutdown(node)
    TestServer.stop(server)
end
