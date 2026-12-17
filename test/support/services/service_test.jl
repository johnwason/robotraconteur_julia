# Port of the test service com.robotraconteur.testing.TestService1 (testroot and its
# sub-objects), from robotraconteur_ruby/test/support/services/service_test.rb, itself a port of
# the core's Python ServiceTest.py: the same values and behavior.
#
# Differences forced by the Julia binding:
# - Objrefs are served from a native registry (CLAUDE.md D5), so the indexed objrefs the client
#   tests use are registered up front instead of created on first request.
# - Monitor locks are native: sub1 objects are created monitor_lockable, with no impl code.
module ServiceTest1

using RobotRaconteur
const RR = RobotRaconteur
using ...ClientUtil: tv, tv_md
using ..ServiceImpl

const TS1 = "com.robotraconteur.testing.TestService1"
const TS2 = "com.robotraconteur.testing.TestService2"

ts2(mydat) = RRStructure("$TS1.teststruct2"; mydat = Float64.(mydat))

const I32_HUGE_LEN = 2_621_440

# The indexes of the objrefs the client tests request.
const O2_INDEXES = (0, 1, 10, 34)
const O3_INDEXES = (0, 1, 2, 3)
const O4_INDEXES = ("myind", "ind!@#\$%^&*().<>     ")

"""A running testroot: its ServiceObject and the timers to stop at shutdown."""
mutable struct TestRoot
    obj::ServiceObject
    timers::Vector{Timer}
end

function Base.close(t::TestRoot)
    foreach(close, t.timers)
    empty!(t.timers)
end

# ---- sub-objects

sub3_impl(ind) = Impl(fns = Dict(:add => d -> d + 42), store = Dict(:ind => ind, :data2 => "", :data3 => 0.0))

function attach_sub2!(parent, name; index = nothing, i_ind = 0, s_ind = "")
    o = set_objref(parent, name, Impl(store = Dict(:s_ind => s_ind, :i_ind => Int32(i_ind), :data => "")); index)
    for ind in ("ind1", "ind2")
        set_objref(o, "o3_1", sub3_impl(ind); index = ind)
    end
    o
end

# A sub1, monitor lockable (testroot is not: MonitorEnterFailureReleasesStubLock)
sub1(node; i_ind = 0, s_ind = "") =
    ServiceObject(node, "$TS1.sub1",
                  Impl(store = Dict(:d1 => nothing, :d2 => nothing, :s_ind => s_ind, :i_ind => Int32(i_ind)));
                  monitor_lockable = true)

# Serve a sub1 as parent.name[index], with its own objrefs.
function attach_sub1!(parent, name, child::ServiceObject; index = nothing)
    o = set_objref(parent, name, child; index)
    attach_sub2!(o, "o2_1")
    attach_sub2!(o, "o2_2"; index = 32, i_ind = 32)
    attach_sub2!(o, "o2_3"; index = "test", s_ind = "test")
    o
end

# ---- testroot

"""Serve a testroot as service `name` on node. Returns the TestRoot."""
function serve(node::Node, name::AbstractString; security = nothing)
    holder = Ref{Any}(nothing)
    obj() = holder[]

    get = Dict{Symbol,Any}()
    set = Dict{Symbol,Any}()
    fns = Dict{Symbol,Any}()

    # -- numbers
    get[:d1] = () -> 12.345
    set[:d1] = v -> check(v == 3.456)
    for p in (:d2, :d3, :d4)
        get[p] = () -> tv(Float64, "ts1.$p.to_client")
        set[p] = v -> check_close(v, tv(Float64, "ts1.$p.to_service"))
    end
    for p in (:d5, :d6)
        get[p] = () -> tv_md(Float64, "ts1.$p.to_client")
        set[p] = v -> check_close(v, tv_md(Float64, "ts1.$p.to_service"))
    end
    get[:s1] = () -> Float32(7.8573)
    set[:s1] = v -> nothing
    get[:s2] = () -> tv(Float32, "ts1.s2.to_client")
    set[:s2] = v -> nothing
    scalars = ((:i8_1, Int8(-66), 45), (:u8_1, UInt8(222), 232), (:i16_1, Int16(-13_428), 2387),
               (:u16_1, UInt16(60_981), 54_732), (:i32_1, Int32(898_734), -9_837_284),
               (:u32_1, UInt32(547_919_123), 1_550_099_195),
               (:i64_1, Int64(-1_357_833_931_563_696_072), 8_621_740_821_050_813_024),
               (:u64_1, UInt64(13_389_861_970_863_644_378), 1_465_640_522_145_789_825))
    for (p, out, inv) in scalars
        get[p] = () -> out
        set[p] = v -> check(v == inv)
    end
    for (p, T) in ((:i8_2, Int8), (:u8_2, UInt8), (:i16_2, Int16), (:u16_2, UInt16), (:i32_2, Int32),
                   (:u32_2, UInt32), (:i64_2, Int64), (:u64_2, UInt64))
        get[p] = () -> tv(T, "ts1.$p.to_client")
        set[p] = v -> check_equal(v, tv(T, "ts1.$p.to_service"))
    end
    get[:u8_3] = () -> tv_md(UInt8, "ts1.u8_3.to_client")
    set[:u8_3] = v -> (exp = tv_md(UInt8, "ts1.u8_3.to_service"); check(size(v) == size(exp)); check_equal(v, exp))
    get[:i32_huge] = () -> Int32.(0:I32_HUGE_LEN-1)
    set[:i32_huge] = v -> (check(length(v) == I32_HUGE_LEN); check(v == Int32.(0:-1:-(I32_HUGE_LEN - 1))))

    # -- strings and structs
    get[:str1] = () -> "Hello Client!"
    set[:str1] = v -> check(v == "Hello Server!")
    get[:struct1] = function ()
        d1 = ts2(tv(Float64, "ts1.struct1.dstruct2_1.to_client"))
        d2 = ts2(tv(Float64, "ts1.struct1.dstruct2_3.to_client"))
        RRStructure("$TS1.teststruct1";
                    dat1 = tv(Float64, "ts1.struct1.dat1.to_client"),
                    str2 = "Hello world!",
                    vec3 = Dict{Int32,String}(1 => "Hello Client!", 2 => "Hello Client, again",
                                              4372 => "This is yet another test string"),
                    dict4 = Dict("teststring1" => "Hello Client!", "teststring2" => "Hello Client, again",
                                 "anotherstr" => "This is yet another test string"),
                    list5 = ["Hello Client!", "Hello Client, again", "This is yet another test string"],
                    struct1 = ts2(tv(Float64, "ts1.struct1.struct1_mydat.to_client")),
                    dstruct2 = Dict("test1" => d1, "anothertest" => d2),
                    lstruct3 = [d1, d2],
                    multidimarray = tv_md(Float64, "ts1.struct1.multidimarray.to_client"),
                    var3 = VarValue("This is a vartype string", "string"))
    end
    set[:struct1] = function (v)
        check_close(v.dat1, tv(Float64, "ts1.struct1.dat1.to_service"))
        check(v.str2 == "Hello world 2!")
        check(length(v.vec3) == 4)
        check(v.vec3[10] == "Hello Server!")
        check(v.vec3[11] == "Hello Server, again")
        check(v.vec3[46_372] == "Test string!")
        check(v.vec3[46_373] == "Test string again")
        check(length(v.dict4) == 2)
        check(v.dict4["cteststring1"] == "Hello Server!")
        check(v.dict4["cteststring2"] == "Hello Server, again")
        check_close(v.struct1.mydat, tv(Float64, "ts1.struct1.struct1_mydat.to_service"))
        check(length(v.dstruct2) == 2)
        check_close(v.dstruct2["ctest1"].mydat, tv(Float64, "ts1.struct1.dstruct2_1.to_service"))
        check_close(v.dstruct2["anothertest"].mydat, tv(Float64, "ts1.struct1.dstruct2_2.to_service"))
        check(length(v.lstruct3) == 2)
        check_close(v.lstruct3[1].mydat, tv(Float64, "ts1.struct1.dstruct2_1.to_service"))
        check_close(v.lstruct3[2].mydat, tv(Float64, "ts1.struct1.dstruct2_2.to_service"))
        check_close(v.multidimarray, tv_md(Float64, "ts1.struct1.multidimarray.to_service"))
        check_close(v.var3.data, tv(Float64, "ts1.struct1.var3.to_service"))
    end
    get[:struct2] = () -> ts2(tv(Float64, "ts1.struct2.to_client"))
    set[:struct2] = v -> check_close(v.mydat, tv(Float64, "ts1.struct2.to_service"))
    get[:struct3] = () -> RRStructure("$TS2.ostruct2"; a1 = tv(Float64, "ts1.struct3.to_client"))
    set[:struct3] = v -> check_close(v.a1, tv(Float64, "ts1.struct3.to_service"))

    # -- maps
    get[:is_d1] = () -> Dict{Int32,Float64}(9285 => 1.643392e-01, 74_822 => 1.537133e+09, 4 => 1.369505e-03)
    set[:is_d1] = v -> (check(length(v) == 3); check(v[928] == 4.074501e-07); check(v[394_820] == -4.535303e+05);
                        check(v[623] == -2.956241e-20))
    get[:is_d2] = () -> Dict("testval1" => -1.079664e+16, "testval2" => 2.224846e+00)
    set[:is_d2] = v -> (check(length(v) == 2); check(v["testval3"] == 5.242474e+10);
                        check(v["testval4"] == 2.208636e+08))
    get[:is_d3] = () -> Dict{Int32,Vector{Float64}}(12 => tv(Float64, "ts1.is_d3.to_client.a"),
                                                    832 => tv(Float64, "ts1.is_d3.to_client.b"))
    set[:is_d3] = v -> (check(length(v) == 2); check_close(v[47], tv(Float64, "ts1.is_d3.to_service.a"));
                        check_close(v[324], tv(Float64, "ts1.is_d3.to_service.b")))
    get[:is_d4] = () -> Dict("testval1" => tv(Float64, "ts1.is_d4.to_client.a"),
                             "testval2" => tv(Float64, "ts1.is_d4.to_client.b"))
    set[:is_d4] = v -> (check(length(v) == 2); check_close(v["testval3"], tv(Float64, "ts1.is_d4.to_service.a"));
                        check_close(v["testval4"], tv(Float64, "ts1.is_d4.to_service.b")))
    get[:is_d5] = () -> Dict{Int32,Any}(564 => tv_md(Float64, "ts1.is_d5.to_client"))
    set[:is_d5] = v -> (check(length(v) == 1); check_close(v[328], tv_md(Float64, "ts1.is_d5.to_service")))
    get[:is_d6] = () -> Dict{String,Any}("testval1" => tv_md(Float64, "ts1.is_d6.to_client"))
    # (the Python service returns, instead of raising, for a wrong count)
    set[:is_d6] = v -> (length(v) == 1 && check_close(v["testval2"], tv_md(Float64, "ts1.is_d6.to_service")); nothing)
    get[:is_str1] = () -> Dict{Int32,String}(23 => "Hello server")
    set[:is_str1] = v -> (check(length(v) == 1); check(v[24] == "Hello client"))
    get[:is_str2] = () -> Dict("testval1" => "Hello server")
    set[:is_str2] = v -> (check(length(v) == 1); check(v["testval2"] == "Hello client"))
    get[:is_struct1] = () -> Dict{Int32,Any}(748 => ts2(tv(Float64, "ts1.is_struct1.to_client")))
    set[:is_struct1] = v -> (check(length(v) == 1); check_close(v[372].mydat, tv(Float64, "ts1.is_struct1.to_service")))
    get[:is_struct2] = () -> Dict{String,Any}("testval1" => ts2(tv(Float64, "ts1.is_struct2.to_client")))
    set[:is_struct2] = v -> (check(length(v) == 1);
                             check_close(v["testval2"].mydat, tv(Float64, "ts1.is_struct2.to_service")))

    # -- lists
    get[:list_d1] = () -> [1.643392e-01, 1.537133e+09, 1.369505e-03]
    set[:list_d1] = v -> (check(length(v) == 3); check(v[1] == 4.074501e-07); check(v[2] == -4.535303e+05);
                          check(v[3] == -2.956241e-20))
    get[:list_d3] = () -> [tv(Float64, "ts1.is_d3.to_client.a"), tv(Float64, "ts1.is_d3.to_client.b")]
    set[:list_d3] = v -> (check(length(v) == 2); check_close(v[1], tv(Float64, "ts1.is_d3.to_service.a"));
                          check_close(v[2], tv(Float64, "ts1.is_d3.to_service.b")))
    get[:list_d5] = () -> Any[tv_md(Float64, "ts1.is_d5.to_client")]
    set[:list_d5] = v -> (check(length(v) == 1); check_close(v[1], tv_md(Float64, "ts1.is_d5.to_service")))
    get[:list_str1] = () -> ["Hello server"]
    set[:list_str1] = v -> (check(length(v) == 1); check(v[1] == "Hello client"))
    get[:list_struct1] = () -> Any[ts2(tv(Float64, "ts1.is_struct1.to_client"))]
    set[:list_struct1] = v -> (check(length(v) == 1);
                               check_close(v[1].mydat, tv(Float64, "ts1.is_struct1.to_service")))

    # -- varvalue
    get[:var_num] = () -> VarValue(tv(Int32, "ts1.var_num.to_client"), "int32[]")
    set[:var_num] = v -> check_equal(v.data, tv(Int32, "ts1.var_num.to_service"))
    get[:var_str] = () -> VarValue("Hello Client!", "string")
    set[:var_str] = v -> check(v.data == "Hello Server!")
    get[:var_struct] = () -> VarValue(ts2(tv(Float64, "ts1.var_struct.to_client")), "$TS1.teststruct2")
    set[:var_struct] = v -> check_close(v.data.mydat, tv(Float64, "ts1.var_struct.to_service"))
    get[:var_vector] = () -> VarValue(Dict{Int32,String}(10 => "Hello Client!"), "string{int32}")
    set[:var_vector] = v -> (check(length(v.data) == 1); check(vdata(v.data[11]) == "Hello Server!"))
    get[:var_dictionary] = () -> VarValue(Dict("test1" => "Hello Client!"), "string{string}")
    set[:var_dictionary] = v -> (check(length(v.data) == 1); check(vdata(v.data["test2"]) == "Hello Server!"))
    get[:var_list] = () -> VarValue(["Hello Client!"], "string{list}")
    set[:var_list] = v -> (check(length(v.data) == 1); check(vdata(v.data[1]) == "Hello Server!"))
    get[:var_multidimarray] = () -> VarValue(tv_md(Float64, "ts1.var_multidimarray.to_client"), "double[*]")
    set[:var_multidimarray] = v -> check_close(v.data, tv_md(Float64, "ts1.var_multidimarray.to_service"))

    # -- errors and null
    # (a C++ client expects a RemoteError for a std::exception, as the Go and Ruby services send)
    runtime_error() = throw(RRError("std::runtime_error", "This is a test"))
    get[:errtest] = runtime_error
    set[:errtest] = v -> runtime_error()
    get[:nulltest] = () -> nothing
    set[:nulltest] = v -> check(v === nothing)

    # -- functions
    fns[:func1] = () -> (errormonitor(@async (sleep(1); send_event(obj(), "ev1"))); nothing)
    fns[:func2] = (d1, d2) -> (errormonitor(@async (sleep(1); send_event(obj(), "ev2", d1, ts2([d2])))); nothing)
    fns[:func3] = (d1, d2) -> d1 + d2
    fns[:meaning_of_life] = () -> Int32(42)
    fns[:func_errtest] = runtime_error
    fns[:func_errtest1] = () -> throw(RRError("RobotRaconteur.DataTypeError", "This is a test 1"))
    fns[:func_errtest2] = () -> throw(RRError("$TS1.testexception1", "This is a test 2"))
    fns[:func_errtest3] = () -> throw(RRError("$TS2.testexception3", "This is a test 3"))

    # -- objrefs: o6 switches type with o6_op
    fns[:o6_op] = function (op)
        node_ = obj().node
        if op == 0
            attach_sub1!(obj(), "o6", sub1(node_))
        elseif op == 1
            o = set_objref(obj(), "o6", ServiceObject(node_, "$TS1.sub2",
                                                     Impl(store = Dict(:s_ind => "", :i_ind => Int32(0), :data => ""))))
            for ind in ("ind1", "ind2")
                set_objref(o, "o3_1", sub3_impl(ind); index = ind)
            end
        elseif op == 2
            set_objref(obj(), "o6", ServiceObject(node_, "$TS2.subobj", Impl(fns = Dict(:add_val => v -> v + 1))))
        else
            throw(RRError("RobotRaconteur.InvalidArgument", "Unknown op number"))
        end
        nothing
    end

    # -- pipes: p1 echoes and asks for acks; p2 echoes
    p1_lock = ReentrantLock()
    ack = (sent = Ref(false), packetnum = Ref(-1), recv = Ref(false))
    fns[:pipe_check_error] = () -> (check(ack.recv[], "pipe packet ack not received"); nothing)

    # -- callbacks
    fns[:test_callbacks] = function ()
        ep = current_endpoint()
        call_callback(obj(), "cb1"; endpoint = ep)
        call_callback(obj(), "cb2", 739.2, 0.392; endpoint = ep)
        res = call_callback(obj(), "cb3", 34.0, 45.0; endpoint = ep)
        check(res == 34 + 45 + 3.14)
        check(call_callback(obj(), "cb_meaning_of_life"; endpoint = ep) == 42)
        raised = try
            call_callback(obj(), "cb_errtest"; endpoint = ep)
            false
        catch e
            e isa RRError || rethrow()
            true
        end
        check(raised, "cb_errtest did not raise")
        nothing
    end

    impl = Impl(; fns, get, set)
    o = ServiceObject(node, "$TS1.testroot", impl)
    holder[] = o
    svc = register_service(node, name, o; security)

    attach_sub1!(o, "o1", sub1(node))
    for i in O2_INDEXES
        attach_sub1!(o, "o2", sub1(node; i_ind = i); index = i)
    end
    for i in O3_INDEXES
        attach_sub1!(o, "o3", sub1(node; i_ind = i); index = i)
    end
    for s in O4_INDEXES
        attach_sub1!(o, "o4", sub1(node; s_ind = s); index = s)
    end
    set_objref(o, "o5", Impl(fns = Dict(:add_val => v -> v + 1)))
    attach_sub1!(o, "o6", sub1(node))

    add_connect_listener(PipeServer(o, "p1")) do p
        set_request_packet_ack(p, true)
        add_ack_listener((p, n) -> (n == ack.packetnum[] && (ack.recv[] = true)), p)
        add_packet_listener(p) do p
            sleep(0.5)
            lock(p1_lock) do
                while (r = try_receive_packet(p)) !== nothing
                    n = send_packet(p, something(r))
                    if !ack.sent[]
                        ack.packetnum[] = n
                        ack.sent[] = true
                    end
                end
            end
        end
    end
    p2_lock = ReentrantLock()
    add_connect_listener(PipeServer(o, "p2")) do p
        add_packet_listener(p) do p
            sleep(0.5)
            lock(p2_lock) do
                while (r = try_receive_packet(p)) !== nothing
                    send_packet(p, something(r))
                end
            end
        end
    end
    bpipe = PipeBroadcaster(o, "broadcastpipe"; maximum_backlog = 3)

    for w in ("w1", "w2", "w3")
        add_connect_listener(WireServer(o, w)) do c
            add_value_listener(c) do v, ts
                try
                    set_out_value(c, v)
                catch e
                    e isa RRError || rethrow()   # the client closed the connection
                end
            end
        end
    end
    bwire = WireBroadcaster(o, "broadcastwire")

    set_memory(o, "m1", tv(Float64, "ts1.m1.initial"))
    set_memory(o, "m2", zeros(10, 10, 10, 10, 10))
    set_memory(o, "m3", zeros(UInt8, 1024, 1024))

    t1 = Timer(0.025; interval = 0.025) do _
        try
            for i in 0:99
                send_packet(bpipe, Float64(i))
            end
        catch e
            e isa RRError || rethrow()
        end
    end
    t2 = Timer(0.025; interval = 0.025) do _
        try
            for i in 0:99
                set_out_value(bwire, Float64(i))
            end
        catch e
            e isa RRError || rethrow()
        end
    end
    TestRoot(o, [t1, t2]), svc
end

# A varvalue map or list entry: the VarValue's data (or the value itself).
vdata(v) = v isa VarValue ? v.data : v

end
