# Starts and stops the core's C++ robotraconteur_test_server ($RR_TEST_BIN), as
# robotraconteur_ruby/test/interop/test_interop.rb does: no discovery, TCP on localhost only.
module TestServer

const PORT = 22222
const ARGS = ["--robotraconteur-discovery-listening-enable=false",
              "--robotraconteur-discovery-announce-enable=false",
              "--robotraconteur-tcp-listen-localhost=true"]
const STARTED_LINE = "Server started, press enter to quit"

url(service) = "rr+tcp://localhost:$PORT?service=$service"

mutable struct Server
    proc::Base.Process
    reader::Task
end

function start()
    bin = joinpath(Base.get(ENV, "RR_TEST_BIN", ""), "robotraconteur_test_server")
    isfile(bin) || error("C++ test server not built: $bin")
    proc = open(Cmd([bin; ARGS]), "r+")
    started = Channel{Bool}(1)
    reader = @async begin
        for l in eachline(proc)
            l == STARTED_LINE && !isready(started) && put!(started, true)
            Base.get(ENV, "RRTEST_VERBOSE", "") == "" || println(stderr, "[server] ", l)
        end
    end
    timer = Timer(30) do _
        isready(started) || put!(started, false)
    end
    # scripts/test.sh kills a server its Julia process left behind (a timeout), by this pid
    pidfile = Base.get(ENV, "RRJL_TEST_PIDFILE", "")
    isempty(pidfile) || open(io -> println(io, getpid(proc)), pidfile, "a")
    ok = take!(started)
    close(timer)
    ok || (kill(proc); error("C++ test server did not start"))
    Server(proc, reader)
end

function stop(s::Server)
    try
        write(s.proc, "\n")
        flush(s.proc)
    catch
    end
    t0 = time()
    while process_running(s.proc)
        if time() - t0 > 10
            @warn "C++ test server did not exit, killing it"
            kill(s.proc)
            break
        end
        sleep(0.05)
    end
    wait(s.proc)
    return
end

end
