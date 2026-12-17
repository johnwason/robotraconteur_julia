# Service-side wire and pipe modes over the intra transport: per-connection wires (WireServer),
# per-endpoint pipes (PipeServer) with packet acks, and a pipe broadcaster with a backlog.

using Test
using RobotRaconteur
const RR = RobotRaconteur

include(joinpath(@__DIR__, "..", "support", "test_vectors.jl"))
include(joinpath(@__DIR__, "..", "support", "client_util.jl"))
using .ClientUtil

const NS = "experimental.julia_streammodes"
const ROBDEF = """
service $NS

stdver 0.10

object Root
    property double value
    wire double[] echo
    pipe double[] p_echo
    pipe int32 bcast [readonly]
end
"""

mutable struct Root
    value::Float64
end

node = RR.Node(name = "$NS.service", request_timeout_ms = 10_000)
cnode = RR.Node(name = "$NS.client", request_timeout_ms = 10_000)
try
    RR.register_service_type(node, ROBDEF)
    RR.start_intra_server(node)
    root = ServiceObject(node, "$NS.Root", Root(0.0))
    svc = register_service(node, "modes", root)

    # Each wire connection echoes its in value to its own out value.
    wires = WireConnection[]
    add_connect_listener(WireServer(root, "echo")) do w
        push!(wires, w)
        add_value_listener((v, ts) -> set_out_value(w, v .* 2), w)
    end
    # Each pipe endpoint echoes its packets, asking for acks.
    acks = Channel{Int}(16)
    endpoints = PipeEndpoint[]
    add_connect_listener(PipeServer(root, "p_echo")) do p
        push!(endpoints, p)
        set_request_packet_ack(p, true)
        add_ack_listener((p, n) -> put!(acks, n), p)
        add_packet_listener(p) do p
            while (r = try_receive_packet(p)) !== nothing
                send_packet(p, something(r) .+ 1)
            end
        end
    end
    bcast = PipeBroadcaster(root, "bcast"; maximum_backlog = 3)

    c = connect_service(cnode, "rr+intra:///?nodename=$NS.service&service=modes")
    @testset "stream modes" begin
        @testset "wire connections" begin
            # a client connects a wire once: the second connection comes from a second client
            c2 = connect_service(cnode, "rr+intra:///?nodename=$NS.service&service=modes")
            w1 = connect_wire(c, "echo")
            w2 = connect_wire(c2, "echo")
            got1 = Channel{Any}(16)
            add_value_listener((v, ts) -> put!(got1, v), w1)
            set_out_value(w1, [1.0, 2.0])
            @test take_timeout(got1, 5) == [2.0, 4.0]
            # w2 has its own connection: it has not seen w1's value
            @test try_in_value(w2) === nothing
            set_out_value(w2, [5.0])
            sleep(0.2)
            @test in_value(w2) == [10.0]
            @test in_value(w1) == [2.0, 4.0]
            @test length(wires) == 2
            close(w1); close(w2)
            disconnect(c2)
        end
        @testset "pipe endpoints and acks" begin
            p = connect_pipe(c, "p_echo")
            got = Channel{Any}(16)
            add_packet_listener(p) do p
                while (r = try_receive_packet(p)) !== nothing
                    put!(got, something(r))
                end
            end
            n = send_packet(p, [1.0, 2.0])
            @test take_timeout(got, 5) == [2.0, 3.0]
            # the service asked for acks of its own packets; the client acked the reply
            @test take_timeout(acks, 5) isa Int
            @test length(endpoints) == 1
            close(p)
        end
        @testset "pipe broadcaster" begin
            p1 = connect_pipe(c, "bcast")
            p2 = connect_pipe(c, "bcast")
            got = Channel{Any}(16)
            for p in (p1, p2)
                add_packet_listener(p) do p
                    while (r = try_receive_packet(p)) !== nothing
                        put!(got, something(r))
                    end
                end
            end
            sleep(0.2)
            @test send_packet(bcast, Int32(7)) == 2
            @test sort([take_timeout(got, 5), take_timeout(got, 5)]) == Int32[7, 7]
            close(p1); close(p2)
        end
    end
    disconnect(c)
    close(svc)
finally
    RR.shutdown(cnode)
    RR.shutdown(node)
end
