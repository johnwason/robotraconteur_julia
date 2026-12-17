# Threading spike (Phase 1, step 2): native threads post 100,000 events while Julia drains
# them and other tasks allocate and run GC.gc(). Checks: no loss, per-thread order kept,
# no deadlock (watchdog), no crash, and a clean close while posts are in flight.

using Test
using RobotRaconteur
const RR = RobotRaconteur

# Wait until cond() holds, yielding to other tasks; fail after timeout seconds.
function wait_until(cond, timeout; what = "condition")
    t0 = time()
    while !cond()
        time() - t0 > timeout && error("timed out after $(timeout) s waiting for $what")
        sleep(0.001)
    end
end

@testset "threading: 100k events with concurrent GC ($(Threads.nthreads()) threads)" begin
    d = RR.Dispatcher()
    nthreads, per_thread = 4, 25_000
    total = nthreads * per_thread
    next_seq = zeros(Int64, nthreads)
    order_errors = Threads.Atomic{Int}(0)
    received = Threads.Atomic{Int}(0)
    d.test_handler = function (id)
        t = Int(id >> 40) + 1
        seq = id & ((Int64(1) << 40) - 1)
        seq == next_seq[t] || Threads.atomic_add!(order_errors, 1)
        next_seq[t] = seq + 1
        Threads.atomic_add!(received, 1)
    end

    stop = Threads.Atomic{Bool}(false)
    gc_runs = Threads.Atomic{Int}(0)
    churn = [Threads.@spawn begin
                 junk = Vector{Any}()
                 while !stop[]
                     for _ in 1:200
                         push!(junk, rand(64))
                     end
                     length(junk) > 5_000 && empty!(junk)
                     GC.gc(false)
                     Threads.atomic_add!(gc_runs, 1)
                     yield()
                 end
             end for _ in 1:2]
    full_gc = @async while !stop[]
        GC.gc(true)
        Threads.atomic_add!(gc_runs, 1)
        sleep(0.005)
    end

    t0 = time()
    burst = RR.checkptr(@ccall RR.librrjl.rrjl_test_burst_start(d.q::Ptr{Cvoid}, Int32(nthreads)::Int32,
                                                                  Int64(per_thread)::Int64)::Ptr{Cvoid})
    wait_until(() -> received[] >= total, 120; what = "all $total events")
    elapsed = time() - t0
    wait_until(() -> (@ccall RR.librrjl.rrjl_test_burst_done(burst::Ptr{Cvoid})::Int32) == 1, 10;
               what = "burst threads")
    refused = @ccall RR.librrjl.rrjl_test_burst_refused(burst::Ptr{Cvoid})::Int64
    @ccall RR.librrjl.rrjl_test_burst_free(burst::Ptr{Cvoid})::Cvoid
    stop[] = true
    foreach(wait, churn)
    wait(full_gc)

    @test received[] == total
    @test order_errors[] == 0
    @test all(next_seq .== per_thread)
    @test refused == 0
    @test RR.posted_total(d) == total
    @test gc_runs[] > 0
    @info "threading spike" threads = Threads.nthreads() events = total seconds = round(elapsed; digits = 3) gc_runs = gc_runs[]
    close(d)
    @test istaskdone(d.task)
end

@testset "threading: throughput without GC churn ($(Threads.nthreads()) threads)" begin
    d = RR.Dispatcher()
    received = Threads.Atomic{Int}(0)
    d.test_handler = _ -> Threads.atomic_add!(received, 1)
    t0 = time()
    burst = RR.checkptr(@ccall RR.librrjl.rrjl_test_burst_start(d.q::Ptr{Cvoid}, Int32(4)::Int32,
                                                                  Int64(250_000)::Int64)::Ptr{Cvoid})
    wait_until(() -> received[] >= 1_000_000, 120; what = "1M events")
    elapsed = time() - t0
    @ccall RR.librrjl.rrjl_test_burst_free(burst::Ptr{Cvoid})::Cvoid
    @test received[] == 1_000_000
    @info "throughput" threads = Threads.nthreads() events = 1_000_000 seconds = round(elapsed; digits = 3) per_second = round(Int, 1_000_000 / elapsed)
    close(d)
end

@testset "threading: close while native threads post" begin
    d = RR.Dispatcher()
    received = Threads.Atomic{Int}(0)
    d.test_handler = _ -> Threads.atomic_add!(received, 1)
    nthreads, per_thread = 4, 50_000_000
    burst = RR.checkptr(@ccall RR.librrjl.rrjl_test_burst_start(d.q::Ptr{Cvoid}, Int32(nthreads)::Int32,
                                                                  Int64(per_thread)::Int64)::Ptr{Cvoid})
    wait_until(() -> received[] > 1_000, 30; what = "first events")
    GC.gc(true)
    # rrjl_queue_close stops the wakes before the condition is closed; later posts are refused.
    q = d.q
    @ccall RR.librrjl.rrjl_queue_close(q::Ptr{Cvoid})::Cvoid
    d.closed = true
    close(d.cond)
    wait(d.task)
    wait_until(() -> (@ccall RR.librrjl.rrjl_test_burst_done(burst::Ptr{Cvoid})::Int32) == 1, 60;
               what = "burst threads")
    refused = @ccall RR.librrjl.rrjl_test_burst_refused(burst::Ptr{Cvoid})::Int64
    posted = Int(@ccall RR.librrjl.rrjl_queue_posted_total(q::Ptr{Cvoid})::UInt64)
    @ccall RR.librrjl.rrjl_test_burst_free(burst::Ptr{Cvoid})::Cvoid
    @ccall RR.librrjl.rrjl_queue_free(q::Ptr{Cvoid})::Cvoid
    @test posted + refused == nthreads * per_thread
    @test received[] <= posted
    @test refused > 0   # the close happened while threads were still posting
    @info "close under load" received = received[] posted refused
end
