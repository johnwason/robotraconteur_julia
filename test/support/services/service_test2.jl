# Port of the test service com.robotraconteur.testing.TestService3 (testroot3), from
# robotraconteur_ruby/test/support/services/service_test2.rb, itself a port of the core's
# Python ServiceTest2.py. The fill and verify functions are shared with the client tests
# (../service_test2_values.jl).
module ServiceTest2

using RobotRaconteur
const RR = RobotRaconteur
using ...ClientUtil: tv
using ..ServiceImpl
import ...ServiceTest2Values as V

const TS3 = "com.robotraconteur.testing.TestService3"

mutable struct TestRoot3
    obj::ServiceObject
    timers::Vector{Timer}
end

function Base.close(t::TestRoot3)
    foreach(close, t.timers)
    empty!(t.timers)
end

# func4_gen: adds its step to each packet, for 8 steps.
mutable struct Func4Gen
    j::Int
end
function (g::Func4Gen)(v)
    g.j >= 8 && throw(StopIteration())
    a = UInt8.(v .+ g.j)
    g.j += 1
    a
end
Base.close(g::Func4Gen) = (g.j = 1000; nothing)

complex_vector(v, ::Type{T}) where {T} = T[complex(v[i], v[i+1]) for i in 1:2:length(v)]
cvec(name) = complex_vector(tv(Float64, name), ComplexF64)
fvec(name) = complex_vector(tv(Float32, name), ComplexF32)
cmd(name, v) = reshape(v, Int.(tv(UInt32, "$name.dims"))...)

# The transform's translation: its last 3 values (rotation is a quaternion of 4).
translation(t) = RRNamedArray("$TS3.vector3", collect(t)[5:7])

bool_of(v) = (v isa AbstractArray ? v[1] : v) in (true, 1)

exception_params(p1, p2) = VarValue(Dict{String,Any}("param1" => VarValue(Int32(p1), "int32"),
                                                     "param2" => VarValue(p2, "string")), "varvalue{string}")

zero_pod2() = RRPod("$TS3.testpod2"; i1 = Int8(0), i2 = zeros(Int8, 15), i3 = Int8[])
zero_transform() = RRNamedArray("$TS3.transform", zeros(7))

"""Serve a testroot3 as service `name` on node; returns (TestRoot3, Service)."""
function serve(node::Node, name::AbstractString)
    enum = RR.get_constants(node, TS3)["testenum1"]
    get = Dict{Symbol,Any}()
    set = Dict{Symbol,Any}()
    fns = Dict{Symbol,Any}()

    get[:testenum1_prop] = () -> enum["anothervalue"]
    set[:testenum1_prop] = v -> check(v == enum["hexval1"])
    get[:testpod1_prop] = () -> V.fill_testpod1(563_921_043)
    set[:testpod1_prop] = v -> V.verify_testpod1(v, 85_932_659)
    fns[:testpod1_func1] = s -> (V.verify_testpod1(s, 29_546_592); nothing)
    fns[:testpod1_func2] = () -> V.fill_testpod1(95_836_295)
    get[:teststruct3_prop] = () -> V.fill_teststruct3(16_483_675)
    set[:teststruct3_prop] = v -> V.verify_teststruct3(v, 858_362)

    fns[:gen_func1] = () -> collect(0.0:15.0)
    fns[:gen_func2] = name -> (check(name == "gen_func2_a_param"); [UInt8[i] for i in 0:15])
    fns[:gen_func4] = () -> Func4Gen(0)

    get[:testnamedarray1] = () -> translation(V.fill_transform(74_637))
    set[:testnamedarray1] = function (v)
        d = collect(V.fill_transform(3_956_378))
        d[5:7] .= collect(v)
        V.verify_transform(RRNamedArray("$TS3.transform", d), 3_956_378)
    end
    get[:testnamedarray2] = () -> V.fill_transform(1294)
    set[:testnamedarray2] = v -> V.verify_transform(v, 827_635)
    get[:testnamedarray3] = () -> V.create_transform_array(8, 837_512)
    set[:testnamedarray3] = v -> V.verify_transform_array(v, 6, 19_274)
    get[:testnamedarray4] = () -> V.create_transform_multidimarray(7, 2, 66_134)
    set[:testnamedarray4] = v -> V.verify_transform_multidimarray(v, 5, 2, 6385)
    get[:testnamedarray5] = () -> V.create_transform_multidimarray(3, 2, 773_142)
    set[:testnamedarray5] = v -> V.verify_transform_multidimarray(v, 3, 2, 7732)

    get[:c1] = () -> complex(5.708705e+01, -2.328294e-03)
    set[:c1] = v -> check_close(v, complex(5.708705e+01, -2.328294e-03))
    get[:c2] = () -> cvec("ts3.c2.to_client")
    set[:c2] = v -> check_close(v, cvec("ts3.c2.to_service"))
    get[:c3] = () -> cmd("ts3.c3.to_client", cvec("ts3.c3.to_client"))
    set[:c3] = v -> check_close(v, cmd("ts3.c3.to_service", cvec("ts3.c3.to_service")))
    get[:c5] = () -> Any[cvec("ts3.c5.to_client")]
    set[:c5] = v -> check_close(v[1], cvec("ts3.c5.to_service"))
    get[:c7] = () -> ComplexF32(-5.527021e-18, -9.848457e+03)
    # single precision value: compared with a single precision tolerance
    set[:c7] = v -> check_close(v, ComplexF32(9.303345e-12, -3.865684e-05); rtol = 1e-6)
    get[:c8] = () -> fvec("ts3.c8.to_client")
    set[:c8] = v -> check_close(v, fvec("ts3.c8.to_service"))
    get[:c9] = () -> cmd("ts3.c9.to_client", fvec("ts3.c9.to_client"))
    set[:c9] = v -> check_close(v, cmd("ts3.c9.to_service", fvec("ts3.c9.to_service")))

    get[:b1] = () -> true
    set[:b1] = v -> check(v == true)
    get[:b2] = () -> [true, false, true, true, false, true, false]
    set[:b2] = v -> check(collect(v) == [true, false, false, true, true, true, false, true])
    get[:b3] = () -> reshape([false, true, true, false], 2, 2)
    set[:b3] = v -> check(v == reshape([true, false], 2, 1))
    get[:b4] = () -> [true]
    set[:b4] = v -> check(bool_of(v[1]))
    get[:b5] = () -> Any[[false, true, false, false]]
    set[:b5] = v -> check(collect(v[1]) == [true, false])
    get[:b6] = () -> Any[reshape([false, true, true, false], 2, 2)]
    set[:b6] = v -> check(v[1] == reshape([true, false], 2, 1))

    fns[:test_exception_params1] = () -> throw(RRError("RobotRaconteur.InvalidOperation", "test error";
                                                       sub_name = "my_error", param = exception_params(10, "20")))
    fns[:test_exception_params2] = () -> throw(RRError("$TS3.test_exception4", "test error2";
                                                       sub_name = "my_error2", param = exception_params(30, "40")))

    o = ServiceObject(node, "$TS3.testroot3", Impl(; fns, get, set))
    svc = register_service(node, name, o)

    set_objref(o, "o4", Impl(store = Dict(:s_ind => "", :i_ind => Int32(0), :data => "")))
    o5 = set_objref(o, "nolock_test", Impl(fns = Dict(:f1 => () -> Int32(10), :f2 => () -> Int32(11)),
                                           store = Dict(:p1 => 0.0, :p2 => 0.0, :p3 => 0.0)))
    for m in ("m1", "m2", "m3")
        set_memory(o5, m, zeros(Int32, 100))
    end

    peek = WireBroadcaster(o, "peekwire")
    set_out_value(peek, Int32(56_295_674))
    WireUnicastReceiver(o, "pokewire")

    set_memory(o, "c_m1", zeros(ComplexF64, 100))
    set_memory(o, "c_m2", zeros(ComplexF64, 3, 3))
    set_memory(o, "c_m5", zeros(Bool, 512))
    set_memory(o, "c_m6", zeros(Bool, 10, 10))
    set_memory(o, "pod_m1", [zero_pod2() for _ in 1:1024])
    set_memory(o, "pod_m2", [zero_pod2() for _ in 1:3, _ in 1:3])
    set_memory(o, "namedarray_m1", [zero_transform() for _ in 1:512])
    set_memory(o, "namedarray_m2", [zero_transform() for _ in 1:10, _ in 1:10])

    t = Timer(0.1; interval = 0.1) do _
        try
            set_out_value(peek, Int32(56_295_674))
        catch e
            e isa RRError || rethrow()
        end
    end
    request_object_lock(svc, "$name.nolock_test", "server")
    TestRoot3(o, [t]), svc
end

end
