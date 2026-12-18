# A subscription connected to two services over the local transport. Unlike intra, the local
# transport encodes messages with the string table, which rewrites element names in place: a
# value sent to every connection must be a separate copy for each one, or the second connection
# gets an already-encoded element ("Invalid local string table code").

using Test
using RobotRaconteur
const RR = RobotRaconteur

const NS = "experimental.julia_sub_local_test"
const ROBDEF = """
service $NS

struct Sample
    field double t
    field int32[] data
    field string label
end

object Obj
    wire Sample command [writeonly]
    pipe Sample samples
end
"""

struct Obj end

function wait_until(f; timeout = 10.0)
    t0 = time()
    while !f()
        time() - t0 > timeout && return false
        sleep(0.02)
    end
    true
end

sample(i) = RRStructure("$NS.Sample"; t = Float64(i), data = Int32[i, 2i], label = "sample $i")
matches(v, i) = v.t == Float64(i) && v.data == Int32[i, 2i] && v.label == "sample $i"
# try_in_value gives (value, timestamp), or nothing before the first value
received(c, i) = (r = try_in_value(c); r !== nothing && matches(r[1], i))

@testset "subscription to two services over the local transport" begin
    # Unique names, so a stale lock from another run cannot collide.
    tag = string(getpid())
    servers = [RR.Node(name = "$NS.s$(k)_$tag", request_timeout_ms = 10_000) for k in 1:2]
    cnode = RR.Node(name = "$NS.client_$tag", request_timeout_ms = 10_000)
    try
        commands = WireUnicastReceiver[]
        pipes = ServicePipe[]
        for s in servers
            RR.register_service_type(s, ROBDEF)
            RR.start_local_server(s)
            root = ServiceObject(s, "$NS.Obj", Obj())
            register_service(s, "obj", root)
            push!(commands, WireUnicastReceiver(root, "command"))
            push!(pipes, ServicePipe(root, "samples"))
        end
        RR.enable_local_discovery(cnode)

        sub = subscribe_service_by_type(cnode, "$NS.Obj")
        @test wait_until(() -> length(connected_clients(sub)) == 2; timeout = 20.0)

        @testset "set_out_value_all" begin
            w = subscribe_wire(sub, "command")
            @test wait_until(() -> active_connection_count(w) == 2)
            for i in 1:3
                set_out_value_all(w, sample(i))
                @test all(c -> wait_until(() -> received(c, i)), commands)
            end
            @test active_connection_count(w) == 2      # no connection dropped on a protocol error
            close(w)
        end

        @testset "send_packet_all" begin
            p = subscribe_pipe(sub, "samples")
            @test wait_until(() -> active_connection_count(p) == 2)
            for i in 1:3
                send_packet_all(p, sample(i))
            end
            for sp in pipes
                @test wait_until(() -> available(sp) >= 3)
                got = [receive_packet(sp) for _ in 1:3]
                @test all(matches(got[i], i) for i in 1:3)
            end
            @test active_connection_count(p) == 2
            close(p)
        end

        close(sub)
    finally
        RR.shutdown(cnode)
        foreach(RR.shutdown, servers)
    end
end
