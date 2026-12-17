# Service spike (Phase 1, step 4): a Julia service registered from a robdef, served by one
# node and called from a second, independent node in the same process, over loopback TCP and
# over the intra transport. Also: errors from handlers, read-only enforcement, concurrent
# requests, a handler that itself makes a blocking RR call, and shutdown with a live client.

using Test
using RobotRaconteur
const RR = RobotRaconteur

const ROBDEF = """
service experimental.julia_spike

stdver 0.10

object Counter
    property double gain
    property double[] samples
    property string label
    property int32 count [readonly]
    function double scale(double x)
    function int32 add(int32 a, int32 b)
    function double[] scaled(double[] x)
    function void bump()
    function void fail(string why)
    function double relay(double x)
end
"""

const PORT = 22223

mutable struct Counter
    gain::Float64
    samples::Vector{Float64}
    label::String
    count::Int32
    scale::Function
    add::Function
    scaled::Function
    bump::Function
    fail::Function
    relay::Function
end

function make_counter(relay_client::Ref{Any})
    c = Counter(2.0, Float64[], "start", 0, identity, identity, identity, identity, identity, identity)
    c.scale = x -> c.gain * x
    c.add = (a, b) -> a + b
    c.scaled = x -> c.gain .* x
    c.bump = () -> (c.count += Int32(1); nothing)
    c.fail = why -> error("handler failed: $why")
    # A handler that makes a blocking RR call while serving a request: it calls this same
    # service through another client. The drainer keeps running, so this cannot deadlock.
    c.relay = x -> RR.call_function(relay_client[], "scale", x) + 1.0
    return c
end

server = RR.Node(name = "experimental.julia_spike_server", request_timeout_ms = 15_000)
client_node = RR.Node(name = "experimental.julia_spike_client", request_timeout_ms = 15_000)
relay_node = RR.Node(name = "experimental.julia_spike_relay", request_timeout_ms = 15_000)
try
    @testset "service spike ($(Threads.nthreads()) threads)" begin
        RR.register_service_type(server, ROBDEF)
        RR.start_tcp_server(server, PORT)
        RR.start_intra_server(server)
        relay = Ref{Any}(nothing)
        impl = make_counter(relay)
        svc = RR.register_service(server, "counter", "experimental.julia_spike.Counter", impl)

        url = "rr+tcp://localhost:$PORT?service=counter"
        c = RR.connect_service(client_node, url)
        relay[] = RR.connect_service(relay_node, url)

        @testset "properties" begin
            @test RR.get_property(c, "gain") === 2.0
            RR.set_property(c, "gain", 3.0)
            @test impl.gain === 3.0
            RR.set_property(c, "samples", [1.0, 2.5, -4.0])
            @test impl.samples == [1.0, 2.5, -4.0]
            @test RR.get_property(c, "samples") == [1.0, 2.5, -4.0]
            RR.set_property(c, "label", "héllo ✓")
            @test RR.get_property(c, "label") == "héllo ✓"
            @test RR.get_property(c, "count") === Int32(0)
            @test_throws RRError RR.set_property(c, "count", 5)   # read only, enforced by the skel
        end

        @testset "functions" begin
            @test RR.call_function(c, "scale", 2.0) === 6.0
            @test RR.call_function(c, "add", 2, 40) === Int32(42)
            @test RR.call_function(c, "scaled", [1.0, 2.0]) == [3.0, 6.0]
            @test RR.call_function(c, "bump") === nothing
            @test RR.get_property(c, "count") === Int32(1)
            err = try
                RR.call_function(c, "fail", "on purpose"); nothing
            catch e
                e
            end
            @test err isa RRError
            @test occursin("on purpose", err.message)
        end

        @testset "handler making a blocking RR call" begin
            @test RR.call_function(c, "relay", 1.5) === 3.0 * 1.5 + 1.0
        end

        @testset "200 concurrent requests from tasks" begin
            out = Vector{Int32}(undef, 200)
            @sync for i in 1:200
                Threads.@spawn out[i] = RR.call_function(c, "add", Int32(i), Int32(1000))
            end
            @test out == Int32.(1001:1200)
        end

        @testset "intra transport, third node" begin
            c2 = RR.connect_service(relay_node, "rr+intra:///?nodename=experimental.julia_spike_server&service=counter")
            @test RR.call_function(c2, "scale", 1.0) === 3.0
            RR.disconnect(c2)
        end

        @testset "server shutdown with a live client" begin
            close(svc)
            err = try
                RR.get_property(c, "gain"); nothing
            catch e
                e
            end
            @test err isa RRError
            RR.shutdown(server)
            err2 = try
                RR.call_function(c, "scale", 1.0); nothing
            catch e
                e
            end
            @test err2 isa RRError
        end
    end
finally
    RR.shutdown(client_node)
    RR.shutdown(relay_node)
    RR.shutdown(server)
end
