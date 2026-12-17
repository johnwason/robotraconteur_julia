# Port of the ServiceTest2_* fill/verify helpers of the core's
# test/python/RobotRaconteurTest/ServiceTest2.py (by way of
# robotraconteur_ruby/test/support/service_test2_values.rb): TestService3 pods, namedarrays
# and teststruct3. Used by the client tests and by the Julia test services.
#
# Julia forms (src/values.jl): a pod is an RRPod; pod[N] and pod[N-] fields are Vectors and
# pod[M,N] fields Matrices of RRPod; a transform is an RRNamedArray of 7 doubles, and arrays of
# them are Vectors or Matrices. The verify functions return true, or throw VerifyError.
module ServiceTest2Values

using RobotRaconteur
using ..TestVectors

const TS3 = "com.robotraconteur.testing.TestService3"

const DOUBLE_CONSTANTS = Ref{Vector{Float64}}()
const UINT32_CONSTANTS = Ref{Vector{UInt32}}()
function constants()
    isassigned(DOUBLE_CONSTANTS) || (DOUBLE_CONSTANTS[] = TestVectors.vector(Float64, "seq.double_constants"))
    isassigned(UINT32_CONSTANTS) || (UINT32_CONSTANTS[] = TestVectors.vector(UInt32, "seq.uint32_constants"))
    DOUBLE_CONSTANTS[], UINT32_CONSTANTS[]
end

mutable struct SeqGen
    counter::Int
    step::Int
end
SeqGen(seed::Integer) = SeqGen(Int(seed % 7823), Int(seed % 17) + 7)

function get_double(g::SeqGen)
    g.counter += g.step
    d, _ = constants()
    d[g.counter % length(d) + 1]
end
function get_uint32(g::SeqGen)
    g.counter += g.step
    _, u = constants()
    u[g.counter % length(u) + 1]
end
function get_int8(g::SeqGen)
    g.counter += g.step
    Int8((g.counter % 0xFF) - 128)
end

struct VerifyError <: Exception
    msg::String
end
check(cond, msg) = cond || throw(VerifyError(msg))

create_double_array(g, n) = Float64[get_double(g) for _ in 1:n]
create_int8_array(g, n) = Int8[get_int8(g) for _ in 1:n]

# values compared in column-major order, as RR sends them
function verify_double_array(g, a, n)
    check(length(a) == n, "double array length $(length(a)) != $n")
    for x in a
        check(get_double(g) == x, "double array value mismatch")
    end
    true
end
function verify_int8_array(g, a, n)
    check(length(a) == n, "int8 array length $(length(a)) != $n")
    for x in a
        check(get_int8(g) == x, "int8 array value mismatch")
    end
    true
end

# ---- pods

function fill_testpod2(seed)
    g = SeqGen(seed)
    i1 = get_int8(g)
    i2 = create_int8_array(g, 15)
    i3 = create_int8_array(g, get_uint32(g) % 15)
    RRPod("$TS3.testpod2"; i1, i2, i3)
end

function verify_testpod2(s, seed)
    check(s isa RRPod, "testpod2 is $(typeof(s))")
    g = SeqGen(seed)
    check(s.i1 == get_int8(g), "testpod2.i1 mismatch")
    verify_int8_array(g, s.i2, 15)
    verify_int8_array(g, s.i3, get_uint32(g) % 15)
end

create_testpod2_array(g, n) = [fill_testpod2(get_uint32(g)) for _ in 1:n]

function verify_testpod2_array(g, v, n)
    check(length(v) == n, "testpod2 array length $(length(v)) != $n")
    for x in v
        verify_testpod2(x, get_uint32(g))
    end
    true
end

function fill_testpod1(seed)
    g = SeqGen(seed)
    d1 = get_double(g)
    d2 = create_double_array(g, 6)
    d3 = create_double_array(g, get_uint32(g) % 6)
    d4 = reshape(create_double_array(g, 9), 3, 3)
    s1 = fill_testpod2(get_uint32(g))
    s2 = create_testpod2_array(g, 8)
    s3 = create_testpod2_array(g, get_uint32(g) % 9)
    s4 = reshape(create_testpod2_array(g, 8), 2, 4)
    t1 = fill_transform(get_uint32(g))
    t2 = create_transform_array_gen(g, 4)
    t3 = create_transform_array_gen(g, get_uint32(g) % 15)
    t4 = reshape(create_transform_array_gen(g, 8), 2, 4)
    RRPod("$TS3.testpod1"; d1, d2, d3, d4, s1, s2, s3, s4, t1, t2, t3, t4)
end

function verify_testpod1(s, seed)
    check(s isa RRPod, "testpod1 is $(typeof(s))")
    g = SeqGen(seed)
    check(s.d1 == get_double(g), "testpod1.d1 mismatch")
    verify_double_array(g, s.d2, 6)
    verify_double_array(g, s.d3, get_uint32(g) % 6)
    check(size(s.d4) == (3, 3), "testpod1.d4 size $(size(s.d4))")
    verify_double_array(g, s.d4, 9)
    verify_testpod2(s.s1, get_uint32(g))
    verify_testpod2_array(g, s.s2, 8)
    verify_testpod2_array(g, s.s3, get_uint32(g) % 9)
    check(size(s.s4) == (2, 4), "testpod1.s4 size $(size(s.s4))")
    verify_testpod2_array(g, s.s4, 8)
    verify_transform(s.t1, get_uint32(g))
    verify_transform_array_gen(g, s.t2, 4)
    verify_transform_array_gen(g, s.t3, get_uint32(g) % 15)
    check(size(s.t4) == (2, 4), "testpod1.t4 size $(size(s.t4))")
    verify_transform_array_gen(g, s.t4, 8)
end

function create_testpod1_array(n, seed)
    g = SeqGen(seed)
    [fill_testpod1(get_uint32(g)) for _ in 1:n]
end

function verify_testpod1_array(v, n, seed)
    g = SeqGen(seed)
    check(length(v) == n, "testpod1 array length $(length(v)) != $n")
    for x in v
        verify_testpod1(x, get_uint32(g))
    end
    true
end

create_testpod1_multidimarray(m, n, seed) = reshape(create_testpod1_array(m * n, seed), m, n)

function verify_testpod1_multidimarray(v, m, n, seed)
    check(v isa AbstractMatrix, "expected a pod matrix, got $(typeof(v))")
    check(size(v) == (m, n), "pod multidimarray size $(size(v)) != ($m, $n)")
    verify_testpod1_array(v, m * n, seed)
end

# ---- namedarrays

function fill_transform(seed)
    g = SeqGen(seed)
    RRNamedArray("$TS3.transform", Float64[get_double(g) for _ in 1:7])
end

# s: a transform, or a one-element array of them (a varvalue's form)
function verify_transform(s, seed)
    s isa AbstractArray && !(s isa RRNamedArray) && (check(length(s) == 1, "transform array of $(length(s))"); s = s[1])
    check(s isa RRNamedArray, "transform is $(typeof(s))")
    g = SeqGen(seed)
    v = collect(s)
    check(length(v) == 7, "transform has $(length(v)) values")
    for x in v
        y = get_double(g)
        check(x == y || abs(x - y) <= 1e-7 * abs(y), "transform value $x != $y")
    end
    true
end

create_transform_array_gen(g, n) = [fill_transform(get_uint32(g)) for _ in 1:n]

function verify_transform_array_gen(g, v, n)
    check(length(v) == n, "transform array length $(length(v)) != $n")
    for x in v
        verify_transform(x, get_uint32(g))
    end
    true
end

create_transform_array(n, seed) = create_transform_array_gen(SeqGen(seed), n)
verify_transform_array(v, n, seed) = verify_transform_array_gen(SeqGen(seed), v, n)

create_transform_multidimarray(m, n, seed) = reshape(create_transform_array(m * n, seed), m, n)

function verify_transform_multidimarray(v, m, n, seed)
    check(v isa AbstractMatrix, "expected a transform matrix, got $(typeof(v))")
    check(size(v) == (m, n), "namedarray multidimarray size $(size(v)) != ($m, $n)")
    verify_transform_array(v, m * n, seed)
end

# ---- teststruct3

function fill_teststruct3(seed)
    g = SeqGen(seed)
    s1 = fill_testpod1(get_uint32(g))
    s2_seed = get_uint32(g)
    s2 = create_testpod1_array(s2_seed % 17, s2_seed)
    s3 = create_testpod1_array(11, get_uint32(g))
    s4_seed = get_uint32(g)
    s4 = create_testpod1_array(s4_seed % 16, s4_seed)
    s5 = create_testpod1_multidimarray(3, 3, get_uint32(g))
    s6_seed = get_uint32(g)
    s6 = create_testpod1_multidimarray(s6_seed % 6, s6_seed % 3, s6_seed)
    s7 = [fill_testpod1(get_uint32(g))]
    s8 = [create_testpod1_array(2, get_uint32(g)), create_testpod1_array(4, get_uint32(g))]
    s9 = [create_testpod1_multidimarray(2, 3, get_uint32(g)), create_testpod1_multidimarray(4, 5, get_uint32(g))]
    s10 = VarValue([fill_testpod1(get_uint32(g))], "$TS3.testpod1[]")
    s11 = VarValue(create_testpod1_array(3, get_uint32(g)), "$TS3.testpod1[]")
    s12 = VarValue(create_testpod1_multidimarray(2, 2, get_uint32(g)), "$TS3.testpod1[*]")
    s13 = VarValue([[fill_testpod1(get_uint32(g))]], "$TS3.testpod1[]{list}")
    s14 = VarValue([create_testpod1_array(3, get_uint32(g)), create_testpod1_array(5, get_uint32(g))],
                   "$TS3.testpod1[]{list}")
    s15 = VarValue([create_testpod1_multidimarray(7, 2, get_uint32(g)), create_testpod1_multidimarray(5, 1, get_uint32(g))],
                   "$TS3.testpod1[*]{list}")
    t1 = fill_transform(get_uint32(g))
    t2 = create_transform_array(4, get_uint32(g))
    t3 = create_transform_multidimarray(2, 4, get_uint32(g))
    t4 = VarValue(create_transform_array(10, get_uint32(g)), "$TS3.transform[]")
    t5 = VarValue(create_transform_multidimarray(6, 5, get_uint32(g)), "$TS3.transform[*]")
    t6 = [fill_transform(get_uint32(g))]
    t7 = [create_transform_array(4, get_uint32(g)), create_transform_array(4, get_uint32(g))]
    t8 = [create_transform_multidimarray(2, 4, get_uint32(g)), create_transform_multidimarray(2, 4, get_uint32(g))]
    t9 = VarValue([fill_transform(get_uint32(g))], "$TS3.transform{list}")
    t10 = VarValue([create_transform_array(3, get_uint32(g)), create_transform_array(5, get_uint32(g))],
                   "$TS3.transform[]{list}")
    t11 = VarValue([create_transform_multidimarray(7, 2, get_uint32(g)),
                    create_transform_multidimarray(5, 1, get_uint32(g))], "$TS3.transform[*]{list}")
    RRStructure("$TS3.teststruct3"; s1, s2, s3, s4, s5, s6, s7, s8, s9, s10, s11, s12, s13, s14, s15,
                t1, t2, t3, t4, t5, t6, t7, t8, t9, t10, t11)
end

# A varvalue's data, or the value itself.
vdata(v) = v isa VarValue ? v.data : v

function verify_teststruct3(v, seed)
    check(v isa RRStructure, "teststruct3 is $(typeof(v))")
    g = SeqGen(seed)
    verify_testpod1(v.s1, get_uint32(g))
    s2_seed = get_uint32(g)
    verify_testpod1_array(v.s2, s2_seed % 17, s2_seed)
    verify_testpod1_array(v.s3, 11, get_uint32(g))
    s4_seed = get_uint32(g)
    verify_testpod1_array(v.s4, s4_seed % 16, s4_seed)
    verify_testpod1_multidimarray(v.s5, 3, 3, get_uint32(g))
    s6_seed = get_uint32(g)
    verify_testpod1_multidimarray(v.s6, s6_seed % 6, s6_seed % 3, s6_seed)
    check(v.s7 !== nothing && length(v.s7) == 1, "teststruct3.s7")
    verify_testpod1(v.s7[1], get_uint32(g))
    check(v.s8 !== nothing && length(v.s8) == 2, "teststruct3.s8")
    verify_testpod1_array(v.s8[1], 2, get_uint32(g))
    verify_testpod1_array(v.s8[2], 4, get_uint32(g))
    check(v.s9 !== nothing && length(v.s9) == 2, "teststruct3.s9")
    verify_testpod1_multidimarray(v.s9[1], 2, 3, get_uint32(g))
    verify_testpod1_multidimarray(v.s9[2], 4, 5, get_uint32(g))
    verify_testpod1(vdata(v.s10)[1], get_uint32(g))
    verify_testpod1_array(vdata(v.s11), 3, get_uint32(g))
    verify_testpod1_multidimarray(vdata(v.s12), 2, 2, get_uint32(g))
    verify_testpod1(vdata(vdata(v.s13)[1])[1], get_uint32(g))
    s14 = vdata(v.s14)
    check(length(s14) == 2, "teststruct3.s14 length")
    verify_testpod1_array(vdata(s14[1]), 3, get_uint32(g))
    verify_testpod1_array(vdata(s14[2]), 5, get_uint32(g))
    s15 = vdata(v.s15)
    check(length(s15) == 2, "teststruct3.s15 length")
    verify_testpod1_multidimarray(vdata(s15[1]), 7, 2, get_uint32(g))
    verify_testpod1_multidimarray(vdata(s15[2]), 5, 1, get_uint32(g))

    verify_transform(v.t1, get_uint32(g))
    verify_transform_array(v.t2, 4, get_uint32(g))
    verify_transform_multidimarray(v.t3, 2, 4, get_uint32(g))
    verify_transform_array(vdata(v.t4), 10, get_uint32(g))
    verify_transform_multidimarray(vdata(v.t5), 6, 5, get_uint32(g))
    check(length(v.t6) == 1, "teststruct3.t6 length")
    verify_transform(v.t6[1], get_uint32(g))
    check(length(v.t7) == 2, "teststruct3.t7 length")
    verify_transform_array(v.t7[1], 4, get_uint32(g))
    verify_transform_array(v.t7[2], 4, get_uint32(g))
    check(length(v.t8) == 2, "teststruct3.t8 length")
    verify_transform_multidimarray(v.t8[1], 2, 4, get_uint32(g))
    verify_transform_multidimarray(v.t8[2], 2, 4, get_uint32(g))
    t9 = vdata(v.t9)
    check(length(t9) == 1, "teststruct3.t9 length")
    verify_transform(vdata(t9[1]), get_uint32(g))
    t10 = vdata(v.t10)
    check(length(t10) == 2, "teststruct3.t10 length")
    verify_transform_array(vdata(t10[1]), 3, get_uint32(g))
    verify_transform_array(vdata(t10[2]), 5, get_uint32(g))
    t11 = vdata(v.t11)
    check(length(t11) == 2, "teststruct3.t11 length")
    verify_transform_multidimarray(vdata(t11[1]), 7, 2, get_uint32(g))
    verify_transform_multidimarray(vdata(t11[2]), 5, 1, get_uint32(g))
end

end
