# Subscriptions and discovery between two nodes of this process, over the intra transport
# (its discovery stays in the process).

using Test
using RobotRaconteur
const RR = RobotRaconteur

const NS = "experimental.julia_sub_test"
const ROBDEF = """
service $NS

object Obj
    property double x
    wire double[] state [readonly]
    wire int32 command [writeonly]
    pipe string msgs
    objref Child child
end

object Child
    wire int32 count [readonly]
end
"""

mutable struct Obj
    x::Float64
end
struct Child end

function wait_until(f; timeout = 10.0)
    t0 = time()
    while !f()
        time() - t0 > timeout && return false
        sleep(0.02)
    end
    true
end

@testset "subscriptions and discovery" begin
    node = RR.Node(name = "$NS.server", request_timeout_ms = 10_000)
    cnode = RR.Node(name = "$NS.client", request_timeout_ms = 10_000)
    try
        RR.register_service_type(node, ROBDEF)
        RR.start_intra_server(node)
        root = ServiceObject(node, "$NS.Obj", Obj(2.0))
        child = set_objref(root, "child", Child())
        svc = register_service(node, "sub", root)
        state = WireBroadcaster(root, "state")
        set_out_value(state, [1.0])
        command = WireUnicastReceiver(root, "command")
        msgs = ServicePipe(root, "msgs")
        set_out_value(WireBroadcaster(child, "count"), Int32(42))

        @testset "discovery" begin
            found = find_service_by_type(cnode, "$NS.Obj"; schemes = ["rr+intra"], timeout = 2.0)
            @test length(found) == 1
            f = found[1]
            @test f.name == "sub" && f.root_object_type == "$NS.Obj" && f.node_name == "$NS.server"
            @test any(u -> startswith(u, "rr+intra"), f.connection_urls)
            nodes = find_node_by_name(cnode, "$NS.server"; schemes = ["rr+intra"], timeout = 2.0)
            @test length(nodes) == 1 && nodes[1].node_id == f.node_id
            @test isempty(find_service_by_type(cnode, "$NS.Nothing"; schemes = ["rr+intra"], timeout = 1.0))
        end

        @testset "by URL" begin
            sub = subscribe_service(cnode, "rr+intra:///?nodename=$NS.server&service=sub")
            connected = Channel{Any}(4)
            add_client_connect_listener(id -> put!(connected, id), sub)
            c = default_client(sub; timeout = 10)
            @test get_property(c, "x") == 2.0
            @test default_client(sub) === c            # one wrapper per client
            @test length(connected_clients(sub)) == 1
            @test isready(connected) || wait_until(() -> isready(connected))   # may have fired before the listener

            w = subscribe_wire(sub, "state")
            @test wait_until(() -> try_in_value(w) !== nothing)
            @test in_value(w) == [1.0]
            seen = Channel{Any}(16)
            add_value_listener((v, ts) -> put!(seen, v), w)
            set_out_value(state, [2.0, 3.0])
            @test take!(seen) == [2.0, 3.0]
            @test active_connection_count(w) == 1

            cw = subscribe_wire(sub, "command")
            @test wait_until(() -> active_connection_count(cw) == 1)
            set_out_value_all(cw, Int32(7))
            @test wait_until(() -> try_in_value(command) !== nothing && in_value(command) == 7)

            cc = subscribe_wire(sub, "count"; path = "child")
            @test wait_until(() -> try_in_value(cc) !== nothing)
            @test in_value(cc) == 42

            p = subscribe_pipe(sub, "msgs")
            @test wait_until(() -> active_connection_count(p) == 1)
            got = Channel{String}(16)
            add_packet_listener(p) do ps
                while (r = try_receive_packet(ps)) !== nothing
                    put!(got, something(r))
                end
            end
            @test wait_until(() -> send_packet(msgs, "hello") == 1)
            @test take!(got) == "hello"
            send_packet_all(p, "back")
            @test wait_until(() -> available(msgs) > 0)
            @test receive_packet(msgs) == "back"

            close(p); close(w); close(cw); close(cc)
            close(sub)
        end

        @testset "by type, and disconnect events" begin
            sub = subscribe_service_by_type(cnode, "$NS.Obj")
            gone = Channel{Any}(4)
            add_client_disconnect_listener(id -> put!(gone, id), sub)
            c = default_client(sub; timeout = 10)
            @test get_property(c, "x") == 2.0
            ids = connected_clients(sub)
            @test length(ids) == 1
            close(svc)
            id = take!(gone)
            @test id.service_name == "sub"
            close(sub)
        end
    finally
        RR.shutdown(cnode)
        RR.shutdown(node)
    end
end
