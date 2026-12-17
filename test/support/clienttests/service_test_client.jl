# Port of the core's test/python/RobotRaconteurTest/ServiceTestClient.py (by way of
# robotraconteur_ruby/test/support/clienttests/service_test_client.rb): client tests of
# com.robotraconteur.testing.TestService1 (testroot), run against a service such as the C++
# robotraconteur_test_server, or the Julia port of the test services.
# Checks are Test macros, so the functions run inside a @testset.
module ServiceTestClient1

using Test
using RobotRaconteur
const RR = RobotRaconteur
using ..TestVectors
using ..LFSR
using ..ClientUtil

const TS1 = "com.robotraconteur.testing.TestService1"
const TS2 = "com.robotraconteur.testing.TestService2"

s2(mydat) = RRStructure("$TS1.teststruct2"; mydat = Float64.(mydat))

function run_full_test(node, url, authurl)
    c = connect_service(node, url)
    try
        test_properties(c)
        test_functions(c)
        test_events(c)
        test_objrefs(c)
        test_pipes(c)
        test_callbacks(c)
        test_wires(c)
        test_memories(c)
    finally
        disconnect(c)
    end
    test_authentication(node, authurl)
    test_object_lock(node, authurl)
    test_monitor_lock(node, url)
    test_async(node, authurl)
end

function test_properties(r)
    set_property(r, "d1", 3.456)
    @test get_property(r, "d1") == 12.345
    for n in ("d2", "d3", "d4")
        set_property(r, n, tv(Float64, "ts1.$n.to_service"))
        @test close_to(get_property(r, n), tv(Float64, "ts1.$n.to_client"))
    end
    for n in ("d5", "d6")
        set_property(r, n, tv_md(Float64, "ts1.$n.to_service"))
        @test close_to(get_property(r, n), tv_md(Float64, "ts1.$n.to_client"))
    end

    set_property(r, "s1", Float32(3847.9283))
    @test close_to(get_property(r, "s1"), 7.8573; rtol = 1e-6)
    set_property(r, "s2", tv(Float32, "ts1.s2.to_service"))
    # (the check of s2 is commented out in the Python test)
    set_property(r, "i8_1", Int8(45))
    @test get_property(r, "i8_1") === Int8(-66)
    set_property(r, "u8_1", UInt8(232))
    @test get_property(r, "u8_1") === UInt8(222)
    set_property(r, "i16_1", Int16(2387))
    @test get_property(r, "i16_1") === Int16(-13428)
    set_property(r, "u16_1", UInt16(54732))
    @test get_property(r, "u16_1") === UInt16(60981)
    set_property(r, "i32_1", Int32(-9837284))
    @test get_property(r, "i32_1") === Int32(898734)
    set_property(r, "u32_1", UInt32(1550099195))
    @test get_property(r, "u32_1") === UInt32(547919123)
    set_property(r, "i64_1", Int64(8621740821050813024))
    @test get_property(r, "i64_1") === Int64(-1357833931563696072)
    set_property(r, "u64_1", UInt64(1465640522145789825))
    @test get_property(r, "u64_1") === UInt64(13389861970863644378)
    for (n, T) in (("i8_2", Int8), ("u8_2", UInt8), ("i16_2", Int16), ("u16_2", UInt16), ("i32_2", Int32),
                   ("u32_2", UInt32), ("i64_2", Int64), ("u64_2", UInt64))
        set_property(r, n, tv(T, "ts1.$n.to_service"))
        v = get_property(r, n)
        @test v isa Vector{T} && v == tv(T, "ts1.$n.to_client")
    end
    set_property(r, "u8_3", tv_md(UInt8, "ts1.u8_3.to_service"))
    @test get_property(r, "u8_3") == tv_md(UInt8, "ts1.u8_3.to_client")
    set_property(r, "str1", "Hello Server!")
    @test get_property(r, "str1") == "Hello Client!"

    # structures
    s1 = get_property(r, "struct1")
    @test close_to(s1.dat1, tv(Float64, "ts1.struct1.dat1.to_client"))
    @test s1.str2 == "Hello world!"
    @test length(s1.vec3) == 3
    @test s1.vec3[1] == "Hello Client!" && s1.vec3[2] == "Hello Client, again"
    @test s1.vec3[4372] == "This is yet another test string"
    @test length(s1.dict4) == 3
    @test s1.dict4["teststring1"] == "Hello Client!" && s1.dict4["teststring2"] == "Hello Client, again"
    @test s1.dict4["anotherstr"] == "This is yet another test string"
    @test close_to(s1.struct1.mydat, tv(Float64, "ts1.struct1.struct1_mydat.to_client"))
    @test length(s1.dstruct2) == 2
    @test close_to(s1.dstruct2["test1"].mydat, tv(Float64, "ts1.struct1.dstruct2_1.to_client"))
    @test close_to(s1.dstruct2["anothertest"].mydat, tv(Float64, "ts1.struct1.dstruct2_3.to_client"))
    @test close_to(s1.multidimarray, tv_md(Float64, "ts1.struct1.multidimarray.to_client"))
    @test s1.var3.data == "This is a vartype string"

    s = RRStructure("$TS1.teststruct1";
        dat1 = tv(Float64, "ts1.struct1.dat1.to_service"),
        str2 = "Hello world 2!",
        vec3 = Dict{Int32,String}(10 => "Hello Server!", 11 => "Hello Server, again", 46372 => "Test string!",
                                  46373 => "Test string again"),
        dict4 = Dict("cteststring1" => "Hello Server!", "cteststring2" => "Hello Server, again"),
        list5 = ["Hello Server!", "Hello Server, again"],
        struct1 = s2(tv(Float64, "ts1.struct1.struct1_mydat.to_service")),
        dstruct2 = Dict("ctest1" => s2(tv(Float64, "ts1.struct1.dstruct2_1.to_service")),
                        "anothertest" => s2(tv(Float64, "ts1.struct1.dstruct2_2.to_service"))),
        lstruct3 = [s2(tv(Float64, "ts1.struct1.dstruct2_1.to_service")),
                    s2(tv(Float64, "ts1.struct1.dstruct2_2.to_service"))],
        multidimarray = tv_md(Float64, "ts1.struct1.multidimarray.to_service"),
        var3 = VarValue(tv(Float64, "ts1.struct1.var3.to_service"), "double[]"))
    set_property(r, "struct1", s)
    set_property(r, "struct2", s2(tv(Float64, "ts1.struct2.to_service")))
    @test close_to(get_property(r, "struct2").mydat, tv(Float64, "ts1.struct2.to_client"))

    # maps and lists
    is_d1 = get_property(r, "is_d1")
    @test length(is_d1) == 3
    @test is_d1[9285] == 1.643392e-01 && is_d1[74822] == 1.537133e+09 && is_d1[4] == 1.369505e-03
    set_property(r, "is_d1", Dict{Int32,Float64}(928 => 4.074501e-07, 394820 => -4.535303e+05, 623 => -2.956241e-20))
    is_d2 = get_property(r, "is_d2")
    @test length(is_d2) == 2 && is_d2["testval1"] == -1.079664e+16 && is_d2["testval2"] == 2.224846e+00
    set_property(r, "is_d2", Dict("testval3" => 5.242474e+10, "testval4" => 2.208636e+08))
    is_d3 = get_property(r, "is_d3")
    @test length(is_d3) == 2
    @test close_to(is_d3[12], tv(Float64, "ts1.is_d3.to_client.a"))
    @test close_to(is_d3[832], tv(Float64, "ts1.is_d3.to_client.b"))
    set_property(r, "is_d3", Dict{Int32,Vector{Float64}}(47 => tv(Float64, "ts1.is_d3.to_service.a"),
                                                         324 => tv(Float64, "ts1.is_d3.to_service.b")))
    is_d4 = get_property(r, "is_d4")
    @test length(is_d4) == 2
    @test close_to(is_d4["testval1"], tv(Float64, "ts1.is_d4.to_client.a"))
    @test close_to(is_d4["testval2"], tv(Float64, "ts1.is_d4.to_client.b"))
    set_property(r, "is_d4", Dict("testval3" => tv(Float64, "ts1.is_d4.to_service.a"),
                                  "testval4" => tv(Float64, "ts1.is_d4.to_service.b")))
    is_d5 = get_property(r, "is_d5")
    @test length(is_d5) == 1 && close_to(is_d5[564], tv_md(Float64, "ts1.is_d5.to_client"))
    set_property(r, "is_d5", Dict{Int32,Array{Float64}}(328 => tv_md(Float64, "ts1.is_d5.to_service")))
    is_d6 = get_property(r, "is_d6")
    @test length(is_d6) == 1 && close_to(is_d6["testval1"], tv_md(Float64, "ts1.is_d6.to_client"))
    set_property(r, "is_d6", Dict("testval2" => tv_md(Float64, "ts1.is_d6.to_service")))
    is_str1 = get_property(r, "is_str1")
    @test length(is_str1) == 1 && is_str1[23] == "Hello server"
    set_property(r, "is_str1", Dict{Int32,String}(24 => "Hello client"))
    is_str2 = get_property(r, "is_str2")
    @test length(is_str2) == 1 && is_str2["testval1"] == "Hello server"
    set_property(r, "is_str2", Dict("testval2" => "Hello client"))
    @test close_to(get_property(r, "is_struct1")[748].mydat, tv(Float64, "ts1.is_struct1.to_client"))
    set_property(r, "is_struct1", Dict{Int32,Any}(372 => s2(tv(Float64, "ts1.is_struct1.to_service"))))
    @test close_to(get_property(r, "is_struct2")["testval1"].mydat, tv(Float64, "ts1.is_struct2.to_client"))
    set_property(r, "is_struct2", Dict("testval2" => s2(tv(Float64, "ts1.is_struct2.to_service"))))

    list_d1 = get_property(r, "list_d1")
    @test list_d1 == [1.643392e-01, 1.537133e+09, 1.369505e-03]
    set_property(r, "list_d1", [4.074501e-07, -4.535303e+05, -2.956241e-20])
    @test close_to(get_property(r, "struct3").a1, tv(Float64, "ts1.struct3.to_client"))
    set_property(r, "struct3", RRStructure("$TS2.ostruct2"; a1 = tv(Float64, "ts1.struct3.to_service")))
    list_d3 = get_property(r, "list_d3")
    @test length(list_d3) == 2
    @test close_to(list_d3[1], tv(Float64, "ts1.is_d3.to_client.a"))
    @test close_to(list_d3[2], tv(Float64, "ts1.is_d3.to_client.b"))
    set_property(r, "list_d3", [tv(Float64, "ts1.is_d3.to_service.a"), tv(Float64, "ts1.is_d3.to_service.b")])
    list_d5 = get_property(r, "list_d5")
    @test length(list_d5) == 1 && close_to(list_d5[1], tv_md(Float64, "ts1.is_d5.to_client"))
    set_property(r, "list_d5", [tv_md(Float64, "ts1.is_d5.to_service")])
    @test close_to(get_property(r, "list_struct1")[1].mydat, tv(Float64, "ts1.is_struct1.to_client"))
    set_property(r, "list_struct1", [s2(tv(Float64, "ts1.is_struct1.to_service"))])

    # varvalues
    @test get_property(r, "var_num").data == tv(Int32, "ts1.var_num.to_client")
    set_property(r, "var_num", VarValue(tv(Int32, "ts1.var_num.to_service"), "int32[]"))
    @test get_property(r, "var_str").data == "Hello Client!"
    set_property(r, "var_str", VarValue("Hello Server!", "string"))
    @test close_to(get_property(r, "var_struct").data.mydat, tv(Float64, "ts1.var_struct.to_client"))
    set_property(r, "var_struct", VarValue(s2(tv(Float64, "ts1.var_struct.to_service")), "$TS1.teststruct2"))
    @test get_property(r, "var_vector").data[10].data == "Hello Client!"
    set_property(r, "var_vector", VarValue(Dict{Int32,VarValue}(11 => VarValue("Hello Server!", "string")),
                                           "varvalue{int32}"))
    @test get_property(r, "var_dictionary").data["test1"].data == "Hello Client!"
    set_property(r, "var_dictionary", VarValue(Dict("test2" => VarValue("Hello Server!", "string")),
                                               "varvalue{string}"))
    @test get_property(r, "var_list").data[1].data == "Hello Client!"
    set_property(r, "var_list", VarValue([VarValue("Hello Server!", "string")], "varvalue{list}"))
    @test close_to(get_property(r, "var_multidimarray").data, tv_md(Float64, "ts1.var_multidimarray.to_client"))
    set_property(r, "var_multidimarray", VarValue(tv_md(Float64, "ts1.var_multidimarray.to_service"), "double[*]"))

    # errors
    @test_throws RRError set_property(r, "errtest", 1.0)
    @test_throws RRError get_property(r, "errtest")
    @test get_property(r, "nulltest") === nothing
    set_property(r, "nulltest", nothing)
end

function test_functions(r)
    call_function(r, "func1")
    call_function(r, "func2", 10.0, 20.34)
    @test call_function(r, "func3", 2.0, 3.45) == 5.45
    @test call_function(r, "meaning_of_life") === Int32(42)
    @test_throws RRError call_function(r, "func_errtest")
    e1 = try call_function(r, "func_errtest1"); nothing catch e; e end
    @test e1 isa RRError && e1.name == "RobotRaconteur.DataTypeError"
    e2 = try call_function(r, "func_errtest2"); nothing catch e; e end
    @test e2 isa RRError && e2.name == "$TS1.testexception1"
    e3 = try call_function(r, "func_errtest3"); nothing catch e; e end
    @test e3 isa RRError && e3.name == "$TS2.testexception3"
end

function test_events(r)
    ev1 = Channel{Bool}(4)
    ev2 = Channel{Bool}(4)
    add_event_listener(() -> put!(ev1, true), r, "ev1")
    # only the matching event: an earlier func2 (another test) may still deliver its ev2
    add_event_listener((d, s) -> (d == 27.3 && s.mydat[1] == 98.23 && put!(ev2, true)), r, "ev2")
    call_function(r, "func1")
    call_function(r, "func2", 27.3, 98.23)
    @test take_timeout(ev1, 2) === true
    @test take_timeout(ev2, 2) === true
end

function test_objrefs(r)
    o1 = get_objref(r, "o1")
    o2_10 = get_objref(r, "o2"; index = 10)
    o2_34 = get_objref(r, "o2"; index = 34)
    o3_1 = get_objref(r, "o3"; index = 1)
    o4_myind = get_objref(r, "o4"; index = "myind")
    o4_special = get_objref(r, "o4"; index = "ind!@#\$%^&*().<>     ")
    o2_10_o2_32 = get_objref(o2_10, "o2_2"; index = 32)
    o3_ind1 = get_objref(o2_10_o2_32, "o3_1"; index = "ind1")
    o3_ind2 = get_objref(o2_10_o2_32, "o3_1"; index = "ind2")
    set_property(o1, "d1", tv(Float64, "ts1.client.o_d1a"))
    set_property(o2_10, "d1", tv(Float64, "ts1.client.o_d1b"))
    set_property(o2_34, "d1", tv(Float64, "ts1.client.o_d1c"))
    set_property(o3_1, "d1", tv(Float64, "ts1.client.o_d1d"))
    set_property(o4_myind, "d1", tv(Float64, "ts1.client.o_d1e"))
    set_property(o4_special, "d1", tv(Float64, "ts1.client.o_d1f"))
    set_property(o2_10_o2_32, "data", "Hello world!")
    set_property(o3_ind1, "data2", "Test string 1")
    set_property(o3_ind2, "data2", "Test string 2")

    call_function(r, "o6_op", Int32(0))
    sleep(0.1)
    o6_1 = get_objref(r, "o6")
    o6_1_1 = get_objref(o6_1, "o2_1")
    set_property(o6_1, "d1", [0.0])
    set_property(o6_1_1, "data", "Hello world!")
    call_function(r, "o6_op", Int32(1))
    sleep(0.1)
    @test_throws RRError set_property(o6_1, "d1", [0.0])
    @test_throws RRError set_property(o6_1_1, "data", "Hello world!")
    o6_2 = get_objref(r, "o6")
    set_property(o6_2, "data", "Hello world!")
    call_function(r, "o6_op", Int32(2))
    sleep(0.1)
    @test_throws RRError set_property(o6_2, "data", "Hello world!")
    o6_3 = get_objref(r, "o6")
    call_function(o6_3, "add_val", 2.0)
end

function test_pipes(r)
    e1 = connect_pipe(r, "p1")
    e2 = connect_pipe(r, "p1"; index = 3432)
    e3 = connect_pipe(r, "p2")
    got1 = Channel{Bool}(16); got2 = Channel{Bool}(16); got3 = Channel{Bool}(16)
    add_packet_listener(_ -> put!(got1, true), e1)
    add_packet_listener(_ -> put!(got2, true), e2)
    add_packet_listener(_ -> put!(got3, true), e3)
    send_packet(e1, [1.0, 2.0, 3.0, 4.0])
    send_packet(e1, [5.0, 6.0, 7.0, 8.0])
    send_packet(e1, tv(Float64, "ts1.client.d3"))
    send_packet(e2, [3.21])
    send_packet(e2, [4.72])
    send_packet(e2, [72.34])
    send_packet(e3, s2([738.29]))
    send_packet(e3, s2([89.83]))
    @test take_timeout(got1, 5) && take_timeout(got2, 5) && take_timeout(got3, 5)

    @test close_to(receive_wait(e1, 1), [1.0, 2.0, 3.0, 4.0])
    @test close_to(receive_wait(e1, 1), [5.0, 6.0, 7.0, 8.0])
    @test close_to(receive_wait(e1, 1), tv(Float64, "ts1.client.d3"))
    @test close_to(receive_wait(e2, 1), [3.21])
    @test close_to(receive_wait(e2, 1), [4.72])
    @test close_to(receive_wait(e2, 1), [72.34])
    @test close_to(receive_wait(e3, 1).mydat, [738.29])
    @test close_to(receive_wait(e3, 1).mydat, [89.83])
    sleep(0.5)
    call_function(r, "pipe_check_error")
    close(e1); close(e2); close(e3)
end

function test_callbacks(r)
    called = Dict{String,Bool}()
    set_callback(() -> (called["cb1"] = true; nothing), r, "cb1")
    set_callback(r, "cb2") do d1, d2
        called["cb2"] = d1 == 739.2 && d2 == 0.392
        nothing
    end
    set_callback(r, "cb3") do d1, d2
        called["cb3"] = true
        d1 + d2 + 3.14
    end
    set_callback(() -> (called["cb4"] = true; Int32(42)), r, "cb_meaning_of_life")
    set_callback(r, "cb_errtest") do
        called["cb5"] = true
        error("This is a test")
    end
    call_function(r, "test_callbacks")
    for k in ("cb1", "cb2", "cb3", "cb4", "cb5")
        @test get(called, k, false)
    end
end

function test_wires(r)
    w1 = connect_wire(r, "w1")
    w2 = connect_wire(r, "w2")
    w3 = connect_wire(r, "w3")
    set_lifespan(w1, 10_000)
    called = Dict{String,Bool}()
    add_value_listener((_, _) -> (called["w1"] = true), w1)
    add_value_listener((_, _) -> (called["w2"] = true), w2)
    add_value_listener((_, _) -> (called["w3"] = true), w3)
    set_out_value(w1, [0.0])
    set_out_value(w2, s2([0.0]))
    set_out_value(w3, zeros(Int32, 1, 1))
    set_out_value(w1, tv(Float64, "ts1.client.d1"))
    set_out_value(w2, s2(tv(Float64, "ts1.client.d2")))
    set_out_value(w3, tv_md(Int32, "ts1.client.i3"))
    sleep(0.5)
    @test close_to(in_value(w1), tv(Float64, "ts1.client.d1"))
    @test close_to(in_value(w2).mydat, tv(Float64, "ts1.client.d2"))
    @test in_value(w3) == tv_md(Int32, "ts1.client.i3")
    @test get(called, "w1", false) && get(called, "w2", false) && get(called, "w3", false)
    r1 = try_in_value(w1)
    @test r1 !== nothing && close_to(r1[1], tv(Float64, "ts1.client.d1"))
    r2 = try_out_value(w1)
    @test r2 !== nothing && close_to(r2[1], tv(Float64, "ts1.client.d1"))
    set_lifespan(w1, 1)
    sleep(0.01)
    @test_throws RRError in_value(w1)
    close(w1); close(w2); close(w3)
end

function test_memories(r)
    test_m1(r)
    test_m2(r)
    test_m3(r)
end

function test_m1(r)
    m1 = get_memory(r, "m1")
    @test length(m1) == 100
    # read(10, buf, 1, 10): memory elements 10..19 into buf[1..10] (0-based)
    @test close_to(read_memory(m1, 11, 10), tv(Float64, "ts1.client.m1_1a")[2:11])
    m1_2 = tv(Float64, "ts1.client.m1_2a")
    write_memory(m1, 21, m1_2[3:10])          # write(20, m1_2, 2, 8)
    m1_4 = tv(Float64, "ts1.m1.initial")
    m1_4[21:28] = m1_2[3:10]
    @test close_to(read_memory(m1, 1, 100), m1_4)
end

# Julia arrays are column-major, as RR multidimarrays: a memory of dims d is an Array of size d.
sub(a, pos, count) = a[(p+1:p+c for (p, c) in zip(pos, count))...]
set_sub!(a, pos, src) = (a[(p+1:p+c for (p, c) in zip(pos, size(src)))...] = src)

# Random bit patterns include NaNs: compare with isequal.
function test_m2(r)
    m = get_memory(r, "m2")
    rng = LFSRSeqGen(1234, "multidimarray_test_double")
    @test ndims(m) == 5
    @test size(m) == (10, 10, 10, 10, 10)
    m1 = reshape(next_array(rng, Float64, 10^5), 10, 10, 10, 10, 10)
    m2 = reshape(next_array(rng, Float64, 2 * 8 * 8 * 2 * 2), 2, 8, 8, 2, 2)
    m2_1 = sub(m2, [0, 2, 0, 0, 0], [1, 5, 5, 2, 1])
    m3 = copy(m1)
    set_sub!(m3, [2, 2, 3, 3, 4], m2_1)
    m4 = sub(m3, [4, 2, 2, 8, 0], [2, 2, 1, 1, 10])
    write_memory(m, ones(Int, 5), m1)
    @test isequal(read_memory(m, ones(Int, 5), size(m1)), m1)
    write_memory(m, [2, 2, 3, 3, 4] .+ 1, m2_1)
    @test isequal(read_memory(m, ones(Int, 5), size(m1)), m3)
    @test isequal(read_memory(m, [4, 2, 2, 8, 0] .+ 1, (2, 2, 1, 1, 10)), m4)
end

function test_m3(r)
    m = get_memory(r, "m3")
    rng = LFSRSeqGen(1234, "multidimarray_test_byte")
    m1 = reshape(next_array(rng, UInt8, 1024 * 1024), 1024, 1024)
    m2 = reshape(next_array(rng, UInt8, 450 * 450), 450, 450)
    m2_1 = sub(m2, [20, 25], [200, 200])
    m3 = copy(m1)
    set_sub!(m3, [50, 100], m2_1)
    m4 = sub(m3, [65, 800], [200, 200])
    write_memory(m, [1, 1], m1)
    @test read_memory(m, [1, 1], (1024, 1024)) == m1
    write_memory(m, [51, 101], m2_1)
    @test read_memory(m, [1, 1], (1024, 1024)) == m3
    @test read_memory(m, [66, 801], (200, 200)) == m4
end

password(p) = Dict("password" => VarValue(p, "string"))

function test_authentication(node, url)
    r1 = connect_service(node, url; username = "testuser1", credentials = password("testpass1"))
    call_function(r1, "func3", 2.2, 3.3)
    disconnect(r1)
    r2 = connect_service(node, url; username = "testuser2", credentials = password("testpass2"))
    call_function(r2, "func3", 2.2, 3.3)
    disconnect(r2)
    # a wrong password, and none: the connect or the first request fails
    for (user, cred) in (("testuser2", password("testpass1")), ("", nothing))
        ok = try
            r3 = connect_service(node, url; username = user, credentials = cred)
            try
                call_function(r3, "func3", 2.2, 3.3)
                true
            finally
                try disconnect(r3) catch end
            end
        catch e
            e isa RRError || rethrow()
            false
        end
        @test !ok
    end
end

# Messages over 512 KiB are allowed once the client has authenticated (test_authenticated_large_transfer).
function test_authenticated_large_transfer(node, url)
    r1 = connect_service(node, url; username = "testuser1", credentials = password("testpass1"))
    try
        call_function(r1, "func3", 2.2, 3.3)
        # ~800 KB; the server's setter rejects the value, which is fine if the connection stays up
        try
            set_property(r1, "d2", zeros(100_000))
        catch e
            (e isa RRError && !occursin("Connection", e.name)) || rethrow()
        end
        @test call_function(r1, "func3", 2.2, 3.3) ≈ 5.5
    finally
        try disconnect(r1) catch end
    end
end

fails(f) = try f(); false catch e; e isa RRError || rethrow(); true end

function test_object_lock(node, url)
    cred1 = password("testpass1"); cred2 = password("testpass2")
    r1 = connect_service(node, url; username = "testuser1", credentials = cred1)
    r2 = connect_service(node, url; username = "testuser1", credentials = cred1)
    r1_o = get_objref(r1, "o1"); r1_o_o2 = get_objref(r1_o, "o2_1")
    r2_o = get_objref(r2, "o1"); r2_o_o2 = get_objref(r2_o, "o2_1")
    r3 = connect_service(node, url; username = "testuser2", credentials = cred2)
    r3_o = get_objref(r3, "o1"); r3_o_o2 = get_objref(r3_o, "o2_1")
    all_work(rs...) = for (r, o, o2) in rs
        call_function(r, "func3", 2.2, 3.3)
        set_property(o, "d1", [1.0])
        set_property(o2, "data", "Hello world")
    end
    all_work((r1, r1_o, r1_o_o2), (r2, r2_o, r2_o_o2), (r3, r3_o, r3_o_o2))

    # a user lock: the same user's other session works, another user is refused
    @test request_object_lock(r1_o) == "OK"
    all_work((r1, r1_o, r1_o_o2), (r2, r2_o, r2_o_o2))
    call_function(r3, "func3", 2.2, 3.3)
    @test fails(() -> set_property(r3_o, "d1", [1.0]))
    @test fails(() -> set_property(r3_o_o2, "data", "Hello world"))
    @test release_object_lock(r1_o) == "OK"
    all_work((r1, r1_o, r1_o_o2), (r2, r2_o, r2_o_o2), (r3, r3_o, r3_o_o2))

    # closing the second session keeps the lock; closing the first releases it
    request_object_lock(r1_o)
    @test fails(() -> set_property(r3_o, "d1", [1.0]))
    set_property(r2_o, "d1", [1.0])
    disconnect(r2)
    @test fails(() -> set_property(r3_o, "d1", [1.0]))
    disconnect(r1)
    set_property(r3_o, "d1", [1.0])

    # a client lock: other sessions of the same user are refused too
    r1 = connect_service(node, url; username = "testuser1", credentials = cred1)
    r2 = connect_service(node, url; username = "testuser2", credentials = cred2)
    r1_o = get_objref(r1, "o1")
    r2_o = get_objref(r2, "o1")
    request_object_lock(r1_o; client_lock = true)
    set_property(r1_o, "d1", [1.0])
    @test fails(() -> set_property(r2_o, "d1", [1.0]))
    @test fails(() -> set_property(r3_o, "d1", [1.0]))

    # the super user overrides it
    r5 = connect_service(node, url; username = "testsuperuser", credentials = password("superpass1"))
    r5_o = get_objref(r5, "o1")
    release_object_lock(r5_o)
    set_property(r2_o, "d1", [1.0])
    set_property(r3_o, "d1", [1.0])
    foreach(disconnect, (r1, r2, r3, r5))
end

# The monitor lock gives one client task exclusive access; a second client waits for it.
function test_monitor_lock(node, url)
    r1 = connect_service(node, url)
    r2 = connect_service(node, url)
    r1_o = get_objref(r1, "o1"); r1_o_o2 = get_objref(r1_o, "o2_1")
    r2_o = get_objref(r2, "o1"); r2_o_o2 = get_objref(r2_o, "o2_1")
    call_function(r1, "func3", 2.2, 3.3); set_property(r1_o, "d1", [1.0]); set_property(r1_o_o2, "data", "Hello world")
    call_function(r2, "func3", 2.2, 3.3); set_property(r2_o, "d1", [1.0]); set_property(r2_o_o2, "data", "Hello world")
    t1 = Threads.Atomic{Bool}(false)
    t2 = Threads.Atomic{Bool}(false)
    other = nothing
    monitor(r1_o) do
        other = Threads.@spawn begin
            call_function(r2, "func3", 2.2, 3.3)
            set_property(r2_o_o2, "data", "Hello world")   # the service holds this until r1 exits
            monitor(r2_o) do
                ok = !t1[]          # r1 has left its monitor
                t2[] = true
                set_property(r2_o, "d1", [0.0])
                ok
            end
        end
        t1[] = true
        sleep(0.01)
        call_function(r1, "func3", 2.2, 3.3)
        set_property(r1_o, "d1", [0.0])
        @test !t2[]                  # r2 is still waiting
        t1[] = false
    end
    @test fetch_timeout(other, 10) === true
    disconnect(r1)
    disconnect(r2)
end

# test_async: the Python test chains async calls; here the same sequence runs in another task
# while this one waits, which exercises the same completion paths.
function test_async(node, url)
    t = Threads.@spawn begin
        r = connect_service(node, url; username = "testuser1", credentials = password("testpass1"))
        ok = close_to(get_property(r, "d2"), tv(Float64, "ts1.d2.to_client"))
        set_property(r, "d2", tv(Float64, "ts1.d2.to_service"))
        call_function(r, "func1")
        ok &= call_function(r, "func3", 2.0, 3.45) == 5.45
        ok &= fails(() -> call_function(r, "func_errtest"))
        o1 = get_objref(r, "o1")
        set_property(o1, "d1", [10.2])
        get_property(o1, "d1")
        e1 = connect_pipe(r, "p1")
        send_packet(e1, [1.0, 2.0, 3.0, 4.0])
        close(e1)
        w1 = connect_wire(r, "w1")
        set_out_value(w1, [0.0])
        close(w1)
        ok &= request_object_lock(r; client_lock = true) == "OK"
        ok &= release_object_lock(r) == "OK"
        disconnect(r)
        ok
    end
    @test fetch_timeout(t, 60) === true
end

end
