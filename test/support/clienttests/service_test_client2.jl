# Port of the core's test/python/RobotRaconteurTest/ServiceTestClient2.py (by way of
# robotraconteur_ruby/test/support/clienttests/service_test_client2.rb): client tests of
# com.robotraconteur.testing.TestService3 (testroot3). Checks are Test macros.
module ServiceTestClient2

using Test
using RobotRaconteur
const RR = RobotRaconteur
using ..TestVectors
using ..ClientUtil
using ..ServiceTest2Values
const V = ServiceTest2Values

const TS3 = "com.robotraconteur.testing.TestService3"

# The Python RunFullTest calls TestPod and TestBool, which do not exist; it runs TestPods and TestBools.
function run_full_test(node, url)
    r = connect_service(node, url)
    try
        test_wire_peek_poke(r)
        test_async_wire_peek_poke(r)
        test_enums(r)
        test_pods(r)
        test_generators(r)
        test_memories(r)
        test_named_arrays(r)
        test_named_array_memories(r)
        test_complex(r)
        test_complex_memories(r)
        test_no_lock(r)
        test_bools(r)
        test_bool_memories(r)
        test_exception_params(r)
    finally
        disconnect(r)
    end
end

function test_wire_peek_poke(r)
    @test peek_in_value(r, "peekwire")[1] == 56295674
    poke_out_value(r, "pokewire", Int32(75738265))
    @test peek_out_value(r, "pokewire")[1] == 75738265
    w = connect_wire(r, "pokewire")
    for _ in 1:3
        set_out_value(w, Int32(8638356))
    end
    sleep(0.1)
    @test peek_out_value(r, "pokewire")[1] == 8638356
    close(w)
end

# The Python test chains async peeks and pokes; here they run in another task.
function test_async_wire_peek_poke(r)
    t = Threads.@spawn begin
        ok = peek_in_value(r, "peekwire")[1] == 56295674
        poke_out_value(r, "pokewire", Int32(75738261))
        ok && peek_out_value(r, "pokewire")[1] == 75738261
    end
    @test fetch_timeout(t, 5) === true
end

function test_enums(r)
    c = get_constants(r, TS3)
    @test get_property(r, "testenum1_prop") == c["testenum1"]["anothervalue"]
    set_property(r, "testenum1_prop", c["testenum1"]["hexval1"])
    set_property(r, "testenum1_prop", :hexval1)       # by name works too
end

roundtrip(r, v, t) = (tt = RR.parse_type(t); RR.unpack(RR.pack_value(v, tt, r.types), tt, r.types))

function test_pods(r)
    s1 = V.fill_testpod1(563921043)
    @test V.verify_testpod1(s1, 563921043)
    @test V.verify_testpod1(roundtrip(r, s1, "$TS3.testpod1"), 563921043)
    s3 = V.fill_teststruct3(858362)
    @test V.verify_teststruct3(roundtrip(r, s3, "$TS3.teststruct3"), 858362)

    @test V.verify_testpod1(get_property(r, "testpod1_prop"), 563921043)
    set_property(r, "testpod1_prop", V.fill_testpod1(85932659))
    @test V.verify_testpod1(call_function(r, "testpod1_func2"), 95836295)
    call_function(r, "testpod1_func1", V.fill_testpod1(29546592))
    # (verifying teststruct3_prop with seed 16483675 is commented out in the Python test)
    set_property(r, "teststruct3_prop", V.fill_teststruct3(858362))
end

function test_generators(r)
    @test collect(call_function(r, "gen_func1")) == 0:15
    g = call_function(r, "gen_func4")
    for _ in 1:3
        next_value(g, UInt8[])
    end
    @test next_value(g, UInt8[2, 3, 4]) isa Vector{UInt8}
    abort(g)
    @test_throws Exception next_value(g, UInt8[])
    g2 = call_function(r, "gen_func4")
    next_value(g2, UInt8[2, 3, 4])
    close(g2)
    @test_throws Exception next_value(g2, UInt8[])
    @test collect(call_function(r, "gen_func2", "gen_func2_a_param")) == [UInt8[i] for i in 0:15]
    g3 = call_function(r, "gen_func4")
    for _ in 1:3
        @test try_next(g3, UInt8[]) !== nothing
    end
    @test try_next(g3, UInt8[2, 3, 4]) !== nothing
    abort(g3)
    # after abort: at its end, or an OperationAborted error
    @test try try_next(g3, UInt8[]) === nothing catch e; e isa RRError end
    g4 = call_function(r, "gen_func4")
    @test try_next(g4, UInt8[2, 3, 4]) !== nothing
    close(g4)
    @test try_next(g4, UInt8[]) === nothing
end

function test_memories(r)
    # pod_m1: write(52, o1, 3, 17); read(53, o2, 2, 16) (0-based memory and buffer positions)
    m1 = get_memory(r, "pod_m1")
    o1 = [V.fill_testpod2(59174 + i) for i in 0:31]
    @test length(m1) == 1024
    write_memory(m1, 53, o1[4:20])
    o2 = read_memory(m1, 54, 16)              # o2[i] (0-based i >= 2) = o2_read[i - 1]
    for i in 2:15
        @test V.verify_testpod2(o2[i-1], 59174 + i + 2)
    end
    # pod_m2: a 3x3 block, column-major
    m2 = get_memory(r, "pod_m2")
    s = reshape([V.fill_testpod2(75721 + i) for i in 0:8], 3, 3)
    write_memory(m2, (1, 1), s)
    s2 = read_memory(m2, (1, 1), (3, 3))
    @test size(s2) == (3, 3)
    for i in 0:8
        @test V.verify_testpod2(s2[i+1], 75721 + i)
    end
end

function test_named_arrays(r)
    get_property(r, "testnamedarray2")       # (makes the transform layout known for field access)
    set_property(r, "testnamedarray1", V.fill_transform(3956378).translation)
    a1_2 = V.fill_transform(74637)
    a1_2.translation = get_property(r, "testnamedarray1")
    @test V.verify_transform(a1_2, 74637)
    set_property(r, "testnamedarray2", V.fill_transform(827635))
    @test V.verify_transform(get_property(r, "testnamedarray2"), 1294)
    set_property(r, "testnamedarray3", V.create_transform_array(6, 19274))
    @test V.verify_transform_array(get_property(r, "testnamedarray3"), 8, 837512)
    set_property(r, "testnamedarray4", V.create_transform_multidimarray(5, 2, 6385))
    @test V.verify_transform_multidimarray(get_property(r, "testnamedarray4"), 7, 2, 66134)
    set_property(r, "testnamedarray5", V.create_transform_multidimarray(3, 2, 7732))
    @test V.verify_transform_multidimarray(get_property(r, "testnamedarray5"), 3, 2, 773142)
    # (namedarray_to_array / array_to_namedarray: a Julia namedarray already is its flat data,
    # collect(a) and RRNamedArray(type, data))
    a = V.fill_transform(174)
    @test RRNamedArray("$TS3.transform", collect(a)) == a
end

function test_named_array_memories(r)
    # namedarray_m1: write(23, s, 3, 21); read(24, s2, 2, 18)
    m1 = get_memory(r, "namedarray_m1")
    s = [V.fill_transform(79174 + i) for i in 0:31]
    @test length(m1) == 512
    write_memory(m1, 24, s[4:24])
    s2 = read_memory(m1, 25, 18)
    for i in 2:15
        @test V.verify_transform(s2[i-1], 79174 + i + 2)
    end
    m2 = get_memory(r, "namedarray_m2")
    s = reshape([V.fill_transform(15721 + i) for i in 0:8], 3, 3)
    write_memory(m2, (1, 1), s)
    s2 = read_memory(m2, (1, 1), (3, 3))
    for i in 0:8
        @test V.verify_transform(s2[i+1], 15721 + i)
    end
end

cplx(v) = [Complex(v[i], v[i+1]) for i in 1:2:length(v)]
cplx_md(T, name) = reshape(cplx(tv(T, name)), Int.(tv(UInt32, "$name.dims"))...)

function test_complex(r)
    @test get_property(r, "c1") == ComplexF64(5.708705e+01, -2.328294e-03)
    set_property(r, "c1", ComplexF64(5.708705e+01, -2.328294e-03))
    @test close_to(get_property(r, "c2"), cplx(tv(Float64, "ts3.c2.to_client")))
    set_property(r, "c2", cplx(tv(Float64, "ts3.c2.to_service")))
    @test close_to(get_property(r, "c3"), cplx_md(Float64, "ts3.c3.to_client"))
    set_property(r, "c3", cplx_md(Float64, "ts3.c3.to_service"))
    @test close_to(get_property(r, "c5")[1], cplx(tv(Float64, "ts3.c5.to_client")))
    set_property(r, "c5", [cplx(tv(Float64, "ts3.c5.to_service"))])
    @test close_to(get_property(r, "c7"), ComplexF32(-5.527021e-18, -9.848457e+03); rtol = 1e-6)
    set_property(r, "c7", ComplexF32(9.303345e-12, -3.865684e-05))
    @test close_to(get_property(r, "c8"), cplx(tv(Float32, "ts3.c8.to_client")))
    set_property(r, "c8", cplx(tv(Float32, "ts3.c8.to_service")))
    @test close_to(get_property(r, "c9"), cplx_md(Float32, "ts3.c9.to_client"))
    set_property(r, "c9", cplx_md(Float32, "ts3.c9.to_service"))
end

function test_complex_memories(r)
    m1 = get_memory(r, "c_m1")
    c1 = cplx(tv(Float64, "ts3.client.c_m1_1"))
    write_memory(m1, 11, c1[1:8])
    @test close_to(read_memory(m1, 11, 8), c1[1:8])
    m2 = get_memory(r, "c_m2")
    c2 = cplx_md(Float64, "ts3.client.c_m2_2")
    write_memory(m2, (1, 1), c2[1:3, 1:3])
    @test close_to(read_memory(m2, (1, 1), (3, 3)), c2[1:3, 1:3])
end

locked(f) = try f(); false catch e; e isa RRError && e.name == "RobotRaconteur.ObjectLockedError" || rethrow(); true end

function test_no_lock(r)
    o5 = get_objref(r, "nolock_test")
    @test locked(() -> get_property(o5, "p1"))
    get_property(o5, "p2")
    set_property(o5, "p2", 0.0)
    get_property(o5, "p3")
    @test locked(() -> set_property(o5, "p3", 0.0))
    @test locked(() -> call_function(o5, "f1"))
    call_function(o5, "f2")
    @test locked(() -> close(connect_pipe(o5, "q1")))
    close(connect_pipe(o5, "q2"))
    @test locked(() -> close(connect_wire(o5, "w1")))
    close(connect_wire(o5, "w2"))
    @test locked(() -> length(get_memory(o5, "m1")))
    m2 = get_memory(o5, "m2")
    length(m2)
    read_memory(m2, 1, 10)
    write_memory(m2, 1, zeros(Int32, 10))
    m3 = get_memory(o5, "m3")
    length(m3)
    read_memory(m3, 1, 10)
    @test locked(() -> write_memory(m3, 1, zeros(Int32, 10)))
end

function test_bools(r)
    set_property(r, "b1", true)
    @test get_property(r, "b1") === true
    set_property(r, "b2", [true, false, false, true, true, true, false, true])
    @test get_property(r, "b2") == [true, false, true, true, false, true, false]
    set_property(r, "b3", reshape([true, false], 2, 1))
    @test get_property(r, "b3") == reshape([false, true, true, false], 2, 2)
    set_property(r, "b4", [true])
    @test get_property(r, "b4")[1] === true
    set_property(r, "b5", [[true, false]])
    @test get_property(r, "b5")[1] == [false, true, false, false]
    set_property(r, "b6", [reshape([true, false], 2, 1)])
    @test get_property(r, "b6")[1] == reshape([false, true, true, false], 2, 2)
end

function test_bool_memories(r)
    v = [true, false, false, true, true, false, false, false, true, true]
    m5 = get_memory(r, "c_m5")
    write_memory(m5, 101, v[2:9])              # write(100, v, 1, 8)
    @test read_memory(m5, 100, 10)[2:9] == v[2:9]   # read(99, buf, 0, 10)
    m6 = get_memory(r, "c_m6")
    v2 = reshape(v, 2, 5)
    write_memory(m6, (1, 1), v2)
    @test read_memory(m6, (1, 1), (2, 5)) == v2
end

function caught(f)
    try
        f()
        nothing
    catch e
        e isa RRError || rethrow()
        e
    end
end

function test_exception_params(r)
    e1 = caught(() -> call_function(r, "test_exception_params1"))
    @test e1 !== nothing
    @test e1.name == "RobotRaconteur.InvalidOperation" && e1.message == "test error" && e1.sub_name == "my_error"
    @test length(e1.param.data) == 2
    @test e1.param.data["param1"].data[1] == 10 && e1.param.data["param2"].data == "20"
    e2 = caught(() -> call_function(r, "test_exception_params2"))
    @test e2 !== nothing
    @test e2.name == "$TS3.test_exception4" && e2.message == "test error2" && e2.sub_name == "my_error2"
    @test length(e2.param.data) == 2
    @test e2.param.data["param1"].data[1] == 30 && e2.param.data["param2"].data == "40"
end

end
