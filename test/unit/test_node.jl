# Node services: timers, log records, node time, and password authentication (over intra).

using Test
using RobotRaconteur
const RR = RobotRaconteur

const NS = "experimental.julia_node_test"
const ROBDEF = """
service $NS

object Obj
    property double x
    function string whoami()
end
"""

mutable struct Obj
    x::Float64
    whoami::Function
end

# testuser1 / testpass1, as in the core's tests (md5 of the password)
const PASSWORDS = """
testuser1 0b91dec4fe98266a03b136b59219d0d6 objectlock
testuser2 841c4221c2e7e0cefbc0392a35222512 objectlock
"""

function wait_until(f; timeout = 10.0)
    t0 = time()
    while !f()
        time() - t0 > timeout && return false
        sleep(0.01)
    end
    true
end

@testset "node services" begin
    node = RR.Node(name = "$NS.server", request_timeout_ms = 10_000)
    cnode = RR.Node(name = "$NS.client", request_timeout_ms = 10_000)
    try
        @testset "timers" begin
            ticks = Threads.Atomic{Int}(0)
            t = create_timer(node, 0.02) do tm
                Threads.atomic_add!(ticks, 1)
            end
            @test RR.isrunning(t)
            @test wait_until(() -> ticks[] >= 5)
            stop_timer(t)
            sleep(0.1)
            n = ticks[]
            sleep(0.2)
            @test ticks[] == n                 # stopped
            close(t)

            once = Channel{Int}(4)
            t1 = create_timer(tm -> put!(once, 1), node, 0.01; oneshot = true)
            @test take!(once) == 1
            sleep(0.1)
            @test !isready(once)
            close(t1)

            # a slow handler: ticks coalesce instead of queueing
            busy = Threads.Atomic{Int}(0)
            t2 = create_timer(node, 0.001) do tm
                Threads.atomic_add!(busy, 1)
                sleep(0.05)
            end
            sleep(0.5)
            close(t2)
            @test 3 <= busy[] <= 12   # about 0.5 s / 0.05 s: skipped while the handler runs
            @test RR.dispatcher().handled[] > 0
        end

        @testset "node time" begin
            t1 = node_time(node)
            sleep(0.05)
            t2 = node_time(node)
            @test (t2.seconds - t1.seconds) * 1e9 + (t2.nanoseconds - t1.nanoseconds) > 4e7
        end

        @testset "log records" begin
            records = Channel{Tuple{String,String}}(1000)
            set_log_handler((lvl, text) -> isready(records) && length(records.data) > 900 || put!(records, (lvl, text)),
                            cnode)
            set_log_level(cnode, "DEBUG")
            @test_throws RRError RR.connect_service(cnode, "rr+intra:///?nodename=nosuchnode&service=x")
            @test wait_until(() -> isready(records))
            lvl, text = take!(records)
            @test lvl in ("DEBUG", "INFO", "WARNING", "ERROR")
            @test !isempty(text)
            set_log_level(cnode, "WARNING")
            set_log_handler(nothing, cnode)
        end

        @testset "password authentication" begin
            RR.register_service_type(node, ROBDEF)
            RR.start_intra_server(node)
            impl = Obj(1.0, () -> current_user())
            svc = register_service(node, "secure", "$NS.Obj", impl; security = SecurityPolicy(PASSWORDS))
            url = "rr+intra:///?nodename=$NS.server&service=secure"
            # requirevaliduser: an anonymous client connects, but its requests are refused
            anon = connect_service(cnode, url)
            @test_throws RRError get_property(anon, "x")
            disconnect(anon)
            @test_throws RRError connect_service(cnode, url; username = "testuser1",
                                                 credentials = Dict("password" => "wrong"))
            c = connect_service(cnode, url; username = "testuser1", credentials = Dict("password" => "testpass1"))
            @test get_property(c, "x") == 1.0
            @test call_function(c, "whoami") == "testuser1"
            disconnect(c)
            close(svc)

            open_svc = register_service(node, "open", "$NS.Obj", impl)
            c = connect_service(cnode, "rr+intra:///?nodename=$NS.server&service=open")
            @test call_function(c, "whoami") == ""
            disconnect(c)
            close(open_svc)
        end
    finally
        RR.shutdown(cnode)
        RR.shutdown(node)
    end
end
