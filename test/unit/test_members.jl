# Every member kind between a Julia client and a Julia service, two nodes over the intra
# transport: objrefs, events, callbacks both ways, wires (broadcaster, unicast receiver,
# peek and poke), pipes, memories and generators.

using Test
using RobotRaconteur
const RR = RobotRaconteur

const NS = "experimental.julia_members"
const ROBDEF = """
service $NS

stdver 0.10

struct Sample
    field double t
    field int32[] data
end

pod PSample
    field double x
    field int32[3-] tag
end

namedarray Vec3
    field double x
    field double y
    field double z
end

object Root
    property double value
    function double add(double a, double b)
    function void fire(string name, double v)
    event changed(string name, double v)
    callback double scale(double x)
    callback void notify(string msg)
    function double ask_scale(double x)
    function void ask_notify(string msg)
    objref Child child
    objref Child[] items
    objref Child{string} named
    objref Child missing
    wire double[] state [readonly]
    wire Sample command [writeonly]
    pipe Sample samples
    pipe double[] reports [readonly]
    function int32{generator} count(int32 n)
    function double{generator} accumulate(double{generator} x)
    function void sink(string{generator} s)
    function int32{generator} failing()
    memory double[] buf
    memory int16[*] grid
    memory cdouble[] cbuf [readonly]
    memory bool[] flags
    memory PSample[] pods
    memory PSample[*] podgrid
    memory Vec3[] vecs
    memory Vec3[*] vecgrid
end

object Child
    property string label
    function int32 twice(int32 x)
    wire int32 counter [readonly]
end
"""

mutable struct RootImpl
    value::Float64
    add::Function
    fire::Function
    ask_scale::Function
    ask_notify::Function
    count::Function
    accumulate::Function
    sink::Function
    failing::Function
end

# A generator with a parameter and a close method.
mutable struct Sink
    got::Vector{String}
    closed::Bool
end
(s::Sink)(x::String) = (push!(s.got, x); nothing)
Base.close(s::Sink) = (s.closed = true)

mutable struct ChildImpl
    label::String
    twice::Function
end

"""Wait until f() is true, or fail after timeout seconds."""
function wait_until(f; timeout = 10.0)
    t0 = time()
    while !f()
        time() - t0 > timeout && return false
        sleep(0.01)
    end
    true
end

node = RR.Node(name = "$NS.service", request_timeout_ms = 10_000)
cnode = RR.Node(name = "$NS.client", request_timeout_ms = 10_000)
try
    RR.register_service_type(node, ROBDEF)
    RR.start_intra_server(node)
    holder = Ref{Any}(nothing)
    sinks = Sink[]
    impl = RootImpl(1.5, (a, b) -> a + b,
                    (name, v) -> send_event(holder[], "changed", name, v),
                    x -> call_callback(holder[], "scale", x),
                    msg -> call_callback(holder[], "notify", msg),
                    n -> Int32(1):Int32(n),
                    () -> (acc = Ref(0.0); x -> (acc[] += x)),
                    () -> (s = Sink(String[], false); push!(sinks, s); s),
                    () -> (i = Ref(0); () -> (i[] += 1) <= 2 ? Int32(i[]) : error("generator broke")))
    root = ServiceObject(node, "$NS.Root", impl)
    holder[] = root
    svc = register_service(node, "members", root)
    set_objref(root, "child", ChildImpl("only", x -> 2x))
    for i in 0:2
        set_objref(root, "items", ChildImpl("item $i", x -> 2x + i); index = i)
    end
    set_objref(root, "named", ChildImpl("alpha", x -> -x); index = "a")

    state = WireBroadcaster(root, "state")
    set_out_value(state, [1.0, 2.0])               # set before any client connects
    command = WireUnicastReceiver(root, "command")
    got_command = Channel{Any}(16)
    add_value_listener((v, ts) -> put!(got_command, v), command)
    samples = ServicePipe(root, "samples")
    add_packet_listener(samples) do p
        while (r = try_receive_packet(p)) !== nothing
            s = something(r)
            send_packet(p, RRStructure("$NS.Sample"; t = s.t + 1, data = s.data .* 2))
        end
    end
    reports = ServicePipe(root, "reports")

    c = connect_service(cnode, "rr+intra:///?nodename=$NS.service&service=members")

    @testset "members" begin
        @testset "property and function" begin
            @test get_property(c, "value") == 1.5
            set_property(c, "value", 2.5)
            @test impl.value == 2.5
            @test call_function(c, "add", 2.0, 3.0) == 5.0
        end

        @testset "objrefs" begin
            ch = get_objref(c, "child")
            @test RR.rrtype(ch) == "$NS.Child"
            @test get_property(ch, "label") == "only"
            @test call_function(ch, "twice", Int32(21)) == 42
            for i in 0:2
                it = get_objref(c, "items"; index = i)
                @test get_property(it, "label") == "item $i"
                @test call_function(it, "twice", Int32(10)) == 20 + i
            end
            @test get_property(get_objref(c, "named"; index = "a"), "label") == "alpha"
            @test_throws RRError get_objref(c, "items"; index = 7)
            @test_throws RRError get_objref(c, "missing")
            # replacing a child serves the new one
            set_objref(root, "items", ChildImpl("new 1", x -> x); index = 1)
            @test get_property(get_objref(c, "items"; index = 1), "label") == "new 1"
            set_objref(root, "items", nothing; index = 2)
            # The client drops its cached stub when the service's release notice arrives (async).
            @test wait_until(() -> try
                get_objref(c, "items"; index = 2); false
            catch e
                e isa RRError
            end)
        end

        @testset "events" begin
            got = Channel{Any}(8)
            add_event_listener((n, v) -> put!(got, (n, v)), c, "changed")
            call_function(c, "fire", "x", 4.25)        # the service sends the event
            @test take!(got) == ("x", 4.25)
            send_event(root, "changed", "direct", -1.0)
            @test take!(got) == ("direct", -1.0)
        end

        @testset "callbacks" begin
            set_callback(x -> 3x, c, "scale")
            @test call_function(c, "ask_scale", 2.0) == 6.0
            notes = Channel{String}(4)
            set_callback(m -> (put!(notes, m); nothing), c, "notify")
            call_function(c, "ask_notify", "hello")
            @test take!(notes) == "hello"
            # an error in the client's callback reaches the service, then this caller
            set_callback(x -> error("no scaling today"), c, "scale")
            err = try
                call_function(c, "ask_scale", 1.0); nothing
            catch e
                e
            end
            @test err isa RRError && occursin("no scaling today", err.message)
            # outside a request there is no endpoint to call back
            @test_throws ArgumentError call_callback(root, "scale", 1.0)
        end

        @testset "wires" begin
            w = connect_wire(c, "state")
            @test wait_until(() -> try_in_value(w) !== nothing)
            v, ts = try_in_value(w)
            @test v == [1.0, 2.0]
            @test ts isa TimeSpec
            seen = Channel{Any}(32)
            add_value_listener((v, ts) -> put!(seen, v), w)
            set_out_value(state, [3.0])
            @test wait_until(() -> in_value(w) == [3.0])
            @test take!(seen) == [3.0]
            @test_throws RRError set_out_value(w, [1.0])  # readonly wire: the client cannot send
            @test peek_in_value(c, "state")[1] == [3.0]
            close(w)

            wc = connect_wire(c, "command")
            set_out_value(wc, RRStructure("$NS.Sample"; t = 1.0, data = Int32[1, 2]))
            got = take!(got_command)
            @test got.t == 1.0 && got.data == Int32[1, 2]
            @test in_value(command).t == 1.0
            @test out_value(wc).data == Int32[1, 2]
            close(wc)
            poke_out_value(c, "command", RRStructure("$NS.Sample"; t = 9.0, data = Int32[]))
            @test take!(got_command).t == 9.0
            @test_throws RRError WireBroadcaster(root, "command")  # already a receiver

            # a wire of an objref child
            child = get_objref(c, "child")
            ccounter = WireBroadcaster(svc.root.children[("child", "")], "counter")
            set_out_value(ccounter, Int32(7))
            wcc = connect_wire(child, "counter")
            @test wait_until(() -> try_in_value(wcc) !== nothing)
            @test in_value(wcc) == 7
            close(wcc)
        end

        @testset "pipes" begin
            p = connect_pipe(c, "samples")
            @test endpoint_index(p) >= 0
            replies = Channel{Any}(64)
            add_packet_listener(p) do ep
                while (r = try_receive_packet(ep)) !== nothing
                    put!(replies, something(r))
                end
            end
            for i in 1:20
                @test send_packet(p, RRStructure("$NS.Sample"; t = Float64(i), data = Int32[i])) >= 1
            end
            got = [take!(replies) for _ in 1:20]
            @test [g.t for g in got] == Float64.(2:21)
            @test [g.data for g in got] == [Int32[2i] for i in 1:20]

            r = connect_pipe(c, "reports")
            @test wait_until(() -> send_packet(reports, [0.0]) == 1)   # the endpoint is connected
            @test wait_until(() -> available(r) >= 1)
            while available(r) > 0
                @test receive_packet(r) == [0.0]
            end
            @test try_receive_packet(r) === nothing
            @test_throws RRError receive_packet(r)
            @test_throws RRError send_packet(r, [1.0])   # readonly pipe
            close(r)
            close(p)
        end

        @testset "memories" begin
            sbuf = set_memory(root, "buf", collect(1.0:100.0))
            sgrid = set_memory(root, "grid", reshape(Int16.(1:24), 4, 6))
            set_memory(root, "cbuf", ComplexF64[1 + 2im, 3 - 4im])
            set_memory(root, "flags", [true, false, true])
            @test_throws ArgumentError set_memory(root, "buf", zeros(2, 2))

            buf = get_memory(c, "buf")
            @test eltype(buf) == Float64
            @test length(buf) == 100 && size(buf) == (100,)
            @test read_memory(buf, 5, 3) == [5.0, 6.0, 7.0]
            @test buf[10:12] == [10.0, 11.0, 12.0]
            @test buf[100] == 100.0
            write_memory(buf, 2, [-2.0, -3.0])
            @test sbuf[1:4] == [1.0, -2.0, -3.0, 4.0]     # the service's own handle sees it
            buf[50:51] = [0.5, 0.25]
            @test read_memory(sbuf, 50, 2) == [0.5, 0.25]
            @test_throws RRError read_memory(buf, 99, 5)   # past the end
            @test read_memory(buf, 1, 0) == Float64[]

            grid = get_memory(c, "grid")
            @test size(grid) == (4, 6) && ndims(grid) == 2
            @test read_memory(grid, (2, 3), (2, 2)) == Int16[10 14; 11 15]
            @test grid[1:4, 1:6] == reshape(Int16.(1:24), 4, 6)
            grid[3:4, 5:6] = Int16[-1 -3; -2 -4]
            @test sgrid[3:4, 5:6] == Int16[-1 -3; -2 -4]
            @test_throws InexactError grid[1, 1] = 1.5

            cb = get_memory(c, "cbuf")
            @test cb[1:2] == ComplexF64[1 + 2im, 3 - 4im]
            @test_throws RRError cb[1] = 0.0im       # readonly
            fl = get_memory(c, "flags")
            @test fl[1:3] == [true, false, true]
            fl[2] = true
            @test fl[1:3] == [true, true, true]

            # pod and namedarray memories (no generated types: values stay packed natively)
            ps(i) = RRPod("$NS.PSample"; x = Float64(i), tag = Int32[i, -i][1:(i % 3)])
            spods = set_memory(root, "pods", [ps(i) for i in 1:10])
            pods = get_memory(c, "pods")
            @test eltype(pods) == Any && length(pods) == 10
            @test read_memory(pods, 3, 2) == [ps(3), ps(4)]
            write_memory(pods, 9, [ps(90), ps(100)])
            @test spods[9:10] == [ps(90), ps(100)]
            @test pods[1] == ps(1)
            set_memory(root, "podgrid", [ps(i + 10j) for i in 1:3, j in 1:4])
            pg = get_memory(c, "podgrid")
            @test size(pg) == (3, 4)
            @test read_memory(pg, (2, 3), (2, 2)) == [ps(i + 10j) for i in 2:3, j in 3:4]
            write_memory(pg, (1, 1), [ps(-1) ps(-2)])
            @test pg[1:1, 1:2] == [ps(-1) ps(-2)]
            v3(i) = (v = RRNamedArray("$NS.Vec3", Float64[i, 2i, 3i]); v)
            svecs = set_memory(root, "vecs", [v3(i) for i in 1:8])
            vecs = get_memory(c, "vecs")
            @test length(vecs) == 8
            r = read_memory(vecs, 2, 3)
            @test r == [v3(2), v3(3), v3(4)] && r[2].y == 6.0
            write_memory(vecs, 8, [v3(80)])
            @test svecs[8] == v3(80)
            set_memory(root, "vecgrid", [v3(i + 10j) for i in 1:2, j in 1:3])
            vg = get_memory(c, "vecgrid")
            @test read_memory(vg, (1, 2), (2, 2)) == [v3(i + 10j) for i in 1:2, j in 2:3]
            # large enough for the core to split the transfers into chunks
            n = 60_000
            set_memory(root, "pods", [ps(i) for i in 1:n])
            @test length(pods) == n
            @test read_memory(pods, 1, n) == [ps(i) for i in 1:n]
            write_memory(pods, 1, [ps(-i) for i in 1:n])
            @test read_memory(pods, n - 1, 2) == [ps(1 - n), ps(-n)]
            set_memory(root, "vecs", [v3(i) for i in 1:n])
            @test read_memory(vecs, 1, n) == [v3(i) for i in 1:n]

            big = set_memory(root, "buf", rand(1_000_000))   # replaces the served buffer
            @test length(buf) == 1_000_000
            @test read_memory(buf, 1, 1_000_000) == read_memory(big, 1, 1_000_000)
        end

        @testset "generators" begin
            @test collect(call_function(c, "count", Int32(5))) == 1:5
            @test collect(call_generator(c, "count", Int32(0))) == Int32[]
            g = call_generator(c, "count", Int32(10))
            @test next_value(g) == 1
            @test something(try_next(g)) == 2
            close(g)
            @test try_next(g) === nothing   # finished locally
            g = call_generator(c, "count", Int32(1))
            @test next_value(g) == 1
            @test_throws StopIteration next_value(g)

            a = call_generator(c, "accumulate")
            @test next_value(a, 1.0) == 1.0
            @test next_value(a, 2.5) == 3.5
            @test_throws ArgumentError next_value(a)
            @test_throws ArgumentError collect(a)
            abort(a)

            s = call_generator(c, "sink")
            @test try_next(s, "one") == Some(nothing)
            next_value(s, "two")
            close(s)
            @test sinks[end].got == ["one", "two"]
            @test sinks[end].closed

            f = call_generator(c, "failing")
            @test next_value(f) == 1
            @test next_value(f) == 2
            err = try
                next_value(f); nothing
            catch e
                e
            end
            @test err isa RRError && occursin("generator broke", err.message)

            # many generators at once
            gs = [call_generator(c, "count", Int32(i)) for i in 1:20]
            sums = Vector{Int}(undef, 20)
            @sync for i in 1:20
                @async sums[i] = sum(gs[i])
            end
            @test sums == [sum(1:i) for i in 1:20]
        end

        @testset "concurrent calls with callbacks" begin
            set_callback(x -> x + 0.5, c, "scale")
            results = Vector{Float64}(undef, 50)
            @sync for i in 1:50
                @async results[i] = call_function(c, "ask_scale", Float64(i))
            end
            @test results == [i + 0.5 for i in 1:50]
        end
    end
    disconnect(c)
    close(svc)
finally
    RR.shutdown(cnode)
    RR.shutdown(node)
end
