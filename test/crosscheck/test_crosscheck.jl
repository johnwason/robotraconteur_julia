# Crosscheck: the Julia ports of the test services (test/support/services), served over TCP on
# localhost, against
# - the core's C++ client test programs (robotraconteur_test_service, _service2, _service3 in
#   $RR_TEST_BIN), which use the external server ROBOTRACONTEUR_TEST_SERVER_URL; and
# - the Julia ports of the client tests (test/support/clienttests).
# As robotraconteur_ruby/test/crosscheck/test_crosscheck.rb.

using Test
using RobotRaconteur
const RR = RobotRaconteur
include(joinpath(@__DIR__, "..", "support", "test_vectors.jl"))
include(joinpath(@__DIR__, "..", "support", "lfsr.jl"))
include(joinpath(@__DIR__, "..", "support", "client_util.jl"))
include(joinpath(@__DIR__, "..", "support", "service_test2_values.jl"))
include(joinpath(@__DIR__, "..", "support", "services", "test_services.jl"))
include(joinpath(@__DIR__, "..", "support", "clienttests", "service_test_client.jl"))
include(joinpath(@__DIR__, "..", "support", "clienttests", "service_test_client2.jl"))
include(joinpath(@__DIR__, "..", "support", "clienttests", "service_test_client3.jl"))

const PORT = 22233
const SERVER_URL = "rr+tcp://localhost:$PORT"
const PROGRAM_TIMEOUT = 300
const ARGS = ["--robotraconteur-discovery-listening-enable=false",
              "--robotraconteur-discovery-announce-enable=false"]

url(service) = "$SERVER_URL?service=$service"

"""Run a C++ test program; returns (exited successfully, output)."""
function run_program(name; timeout = PROGRAM_TIMEOUT)
    bin = joinpath(get(ENV, "RR_TEST_BIN", ""), name)
    out = IOBuffer()
    cmd = addenv(Cmd([bin; ARGS]), "ROBOTRACONTEUR_TEST_SERVER_URL" => SERVER_URL)
    p = run(pipeline(cmd; stdin = devnull, stdout = out, stderr = out); wait = false)
    pidfile = get(ENV, "RRJL_TEST_PIDFILE", "")
    isempty(pidfile) || open(io -> println(io, getpid(p)), pidfile, "a")
    t0 = time()
    while process_running(p)
        if time() - t0 > timeout
            kill(p, Base.SIGKILL)
            wait(p)
            return false, String(take!(out)) * "\n*** $name killed after $timeout s ***\n"
        end
        sleep(0.2)
    end
    success(p), String(take!(out))
end

# Runs f in a task; a hang fails the test file with the test's name.
function timed(f, name, secs)
    t = Threads.@spawn f()
    t0 = time()
    while !istaskdone(t)
        time() - t0 > secs && error("$name: timed out after $secs s")
        sleep(0.05)
    end
    fetch(t)
end

node = RR.Node(name = "experimental.julia_crosscheck_test", request_timeout_ms = 30_000)
cnode = RR.Node(name = "experimental.julia_crosscheck_client", request_timeout_ms = 30_000)
roots = Any[]
try
    RR.start_tcp_server(node, PORT)
    RR.start_intra_server(node)
    append!(roots, TestServices.register_test_services(node))

    @testset "crosscheck ($(Threads.nthreads()) threads)" begin
        @testset "C++ $prog" for prog in ("robotraconteur_test_service", "robotraconteur_test_service2",
                                          "robotraconteur_test_service3")
            ok, out = run_program(prog)
            (ok && get(ENV, "RR_CROSSCHECK_VERBOSE", "") == "") || println(out)
            @test ok
        end
        @testset "Julia clients, Julia services" begin
            @testset "ServiceTestClient" begin
                timed(() -> ServiceTestClient1.run_full_test(cnode, url("RobotRaconteurTestService"),
                                                             url("RobotRaconteurTestService_auth")), "TS1", 300)
            end
            @testset "ServiceTestClient2" begin
                timed(() -> ServiceTestClient2.run_full_test(cnode, url("RobotRaconteurTestService2")), "TS3", 300)
            end
            @testset "ServiceTestClient3" begin
                timed(() -> ServiceTestClient3.run_full_test(cnode, url("RobotRaconteurTestService3")), "TS5", 120)
            end
        end
    end
finally
    foreach(close, roots)
    RR.shutdown(cnode)
    RR.shutdown(node)
end
