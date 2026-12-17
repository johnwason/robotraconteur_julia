# Phase 2, milestone 1: pack and unpack every data type. Round trips in Julia (pack then
# unpack), and the same values through a Julia service over the intra transport, so the
# element trees also pass through the core's serializer.

using Test
using RobotRaconteur
const RR = RobotRaconteur

const ROBDEF = """
service experimental.julia_types

stdver 0.10

enum Color
    red = 1,
    green,
    blue = 10
end

struct Inner
    field double a
    field string s
end

pod Sub
    field single w
end

namedarray Vec3
    field double x
    field double y
    field double z
end

namedarray Pose
    field Vec3 position
    field double[4] quat
end

pod Pt
    field double x
    field int32[3] idx
    field uint8[3-] bounded
    field uint8[2,2] m
    field Vec3 v
    field Vec3[2] vv
    field Vec3[2,2] vm
    field Sub[2] subs
    field Sub one
    field Sub[2,2] submd
end

struct Everything
    field double d
    field single f
    field int8 i8
    field uint8 u8
    field int16 i16
    field uint16 u16
    field int32 i32
    field uint32 u32
    field int64 i64
    field uint64 u64
    field cdouble cd
    field csingle cs
    field bool b
    field double[] da
    field uint8[4] fixed
    field int32[6-] maxlen
    field double[*] md
    field int16[2,3] mdfixed
    field bool[] bools
    field cdouble[] cds
    field string str
    field Inner inner
    field Inner nullinner
    field Inner{list} inners
    field double{int32} imap
    field string{string} smap
    field double[]{list} arrays
    field varvalue vv
    field varvalue{string} vmap
    field Color color
    field Pt pt
    field Pt[] pts
    field Pt[*] ptmd
    field Vec3 v
    field Vec3[] vs
    field Vec3[*] vmd
    field Pose pose
    field Pose[] poses
end

object Store
    property Everything e
    property varvalue any
    function Everything echo(Everything x)
end
"""

const NS = "experimental.julia_types"
T(s) = RR.parse_type(occursin('.', split(s, r"[\[{]")[1]) || haskey(RR.DATATYPE_CODES, split(s, r"[\[{]")[1]) ?
                     s : "$NS.$s")

node = RR.Node(name = "experimental.julia_types_test", request_timeout_ms = 15_000)
RR.register_service_type(node, ROBDEF)
ctx = node.types

roundtrip(v, t::RR.TypeDef) = RR.unpack(RR.pack_value(v, t, ctx), t, ctx)
roundtrip(v, s::AbstractString) = roundtrip(v, T(s))

vec3(x, y, z) = RRNamedArray("$NS.Vec3", [x, y, z])
pose(p, q) = RRNamedArray("$NS.Pose", vcat(p, q))
sub(w) = RRPod("$NS.Sub"; w = Float32(w))

function make_pt(k)
    RRPod("$NS.Pt"; x = 1.5k, idx = Int32[k, k + 1, k + 2], bounded = UInt8[k],
          m = UInt8[1 2; 3 4] .+ UInt8(k), v = vec3(k, 2k, 3k), vv = [vec3(1, 2, 3), vec3(4, 5, 6)],
          vm = reshape([vec3(i, i, i) for i in 1.0:4.0], 2, 2), subs = [sub(1), sub(2)],
          one = sub(k), submd = reshape([sub(i) for i in 1:4], 2, 2))
end

function make_everything()
    RRStructure("$NS.Everything";
        d = 1.25, f = 2.5f0, i8 = Int8(-8), u8 = UInt8(200), i16 = Int16(-1600), u16 = UInt16(60000),
        i32 = Int32(-320000), u32 = UInt32(4000000000), i64 = typemin(Int64), u64 = typemax(UInt64),
        cd = 1.0 + 2.0im, cs = ComplexF32(3, -4), b = true,
        da = [1.0, -2.0, 3.5], fixed = UInt8[1, 2, 3, 4], maxlen = Int32[1, 2, 3],
        md = reshape(collect(1.0:24.0), 2, 3, 4), mdfixed = Int16[1 2 3; 4 5 6],
        bools = [true, false, true], cds = [1.0 + 1im, 2.0 - 2im],
        str = "héllo ✓\0nul", inner = RRStructure("$NS.Inner"; a = 4.0, s = "in"), nullinner = nothing,
        inners = Any[RRStructure("$NS.Inner"; a = 1.0, s = "a"), nothing, RRStructure("$NS.Inner"; a = 2.0, s = "")],
        imap = Dict(Int32(1) => 1.0, Int32(-5) => 2.0), smap = Dict("k" => "v", "" => "empty"),
        arrays = Any[[1.0, 2.0], Float64[]],
        vv = [1.0, 2.0], vmap = Dict("a" => Int32(5), "b" => "text"),
        color = Int32(2), pt = make_pt(1), pts = [make_pt(2), make_pt(3)],
        ptmd = reshape([make_pt(i) for i in 1:6], 3, 2),
        v = vec3(1, 2, 3), vs = [vec3(1, 1, 1), vec3(2, 2, 2)], vmd = reshape([vec3(i, i, i) for i in 1.0:6.0], 2, 3),
        pose = pose([1.0, 2, 3], [1.0, 0, 0, 0]), poses = [pose([0.0, 0, 0], [0.0, 1, 0, 0])])
end

# Unpacked varvalues are VarValue; compare the rest field by field.
function check_everything(a, b)
    for k in propertynames(b)
        k in (:vv, :vmap) && continue
        @test isequal(getproperty(a, k), getproperty(b, k)) || (println("field $k differs: ", getproperty(a, k), " vs ", getproperty(b, k)); false)
    end
    @test a.vv == VarValue([1.0, 2.0], "double[]")
    @test a.vmap["a"] == VarValue(Int32[5], "int32[]")
    @test a.vmap["b"] == VarValue("text", "string")
end

try
    @testset "pack/unpack" begin
        @testset "numeric scalars, arrays and multidimarrays: $Tn" for Tn in
                ["double", "single", "int8", "uint8", "int16", "uint16", "int32", "uint32", "int64", "uint64",
                 "cdouble", "csingle", "bool"]
            J = RR.NUMERIC_TYPES[RR.DATATYPE_CODES[Tn]]
            x = J === Bool ? true : J <: Complex ? J(1, -2) : typemax(J)
            @test roundtrip(x, Tn) === x
            a = J === Bool ? [true, false, true] : J <: Complex ? J[1+2im, 3-4im] : J[typemin(J), 0, typemax(J)]
            r = roundtrip(a, "$Tn[]")
            @test r == a && eltype(r) === J
            @test roundtrip(J[], "$Tn[]") == J[]
            m = J === Bool ? rand(Bool, 2, 3, 2) : J <: Complex ? J.(reshape(1:12, 3, 4), 1) : J.(reshape(0:11, 3, 4))
            r = roundtrip(m, "$Tn[*]")
            @test r == m && size(r) == size(m) && eltype(r) === J
        end

        @testset "the Everything structure" begin
            check_everything(roundtrip(make_everything(), "Everything"), make_everything())
            @test roundtrip(nothing, "Everything") === nothing
        end

        @testset "conversions and checks" begin
            @test roundtrip(3, "double") === 3.0                       # exact conversion
            @test roundtrip([1, 2], "int16[]") == Int16[1, 2]
            @test_throws InexactError roundtrip(300, "int8")
            @test_throws InexactError roundtrip(1.5, "int32")
            @test_throws RRError roundtrip(UInt8[1, 2], "uint8[4]")      # fixed length
            @test_throws RRError roundtrip(Int32.(1:7), "int32[6-]")     # bounded length
            @test_throws RRError roundtrip(zeros(Int16, 3, 2), "int16[2,3]")
            @test_throws RRError roundtrip(nothing, "string")
            @test_throws RRError roundtrip(RRStructure("$NS.Inner"; a = 1.0, s = "x"), "Everything")
            @test_throws RRError roundtrip(RRPod("$NS.Sub"; w = 1.0f0), "Pt")
            @test_throws RRError roundtrip(RRNamedArray("$NS.Vec3", [1.0, 2.0]), "Vec3")
        end

        @testset "invalid definitions are rejected when registered" begin
            bad = "service experimental.julia_bad\n\nstdver 0.10\n\npod P\n    field string s\nend\n"
            @test_throws RRError RR.register_service_type(node, bad)
        end

        @testset "enums" begin
            @test roundtrip(:blue, "Color") === Int32(10)
            @test roundtrip("green", "Color") === Int32(2)
            @test roundtrip(1, "Color") === Int32(1)
            @test_throws RRError roundtrip(:purple, "Color")
        end

        @testset "namedarrays" begin
            p = roundtrip(pose([1.0, 2, 3], [0.5, 0.5, 0.5, 0.5]), "Pose")
            @test p.position == vec3(1, 2, 3)
            @test p.position.y == 2.0
            @test p.quat == [0.5, 0.5, 0.5, 0.5]
            p.quat = [1.0, 0, 0, 0]
            @test p == pose([1.0, 2, 3], [1.0, 0, 0, 0])
            @test roundtrip((x = 1.0, y = 2.0, z = 3.0), "Vec3") == vec3(1, 2, 3)   # by field
            @test roundtrip([4.0, 5, 6], "Vec3") == vec3(4, 5, 6)                    # flat data
        end

        @testset "pods accept NamedTuples and Dicts" begin
            r = roundtrip(Dict(:w => 2.0f0), "Sub")
            @test r == sub(2)
            @test roundtrip([(w = 1.0f0,), (w = 2.0f0,)], "Sub[]") == [sub(1), sub(2)]
        end

        @testset "containers" begin
            @test roundtrip(Any[1.0, 2.0], "double{list}") == [1.0, 2.0]
            @test roundtrip(Dict(Int32(3) => "x"), "string{int32}") == Dict(Int32(3) => "x")
            @test roundtrip(nothing, "double{list}") === nothing
            @test roundtrip(Any[], "string{list}") == Any[]
        end

        @testset "varvalue" begin
            @test roundtrip(VarValue(Int16[1, 2], "int16[]"), "varvalue") == VarValue(Int16[1, 2], "int16[]")
            @test roundtrip(Int16[1, 2], "varvalue") == VarValue(Int16[1, 2], "int16[]")
            @test roundtrip(2.5, "varvalue") == VarValue([2.5], "double[]")
            @test roundtrip("s", "varvalue") == VarValue("s", "string")
            @test roundtrip(ones(UInt8, 2, 2), "varvalue") == VarValue(ones(UInt8, 2, 2), "uint8[*]")
            @test roundtrip(nothing, "varvalue") === nothing
            inner = RRStructure("$NS.Inner"; a = 1.0, s = "q")
            @test roundtrip(inner, "varvalue") == VarValue(inner, "$NS.Inner")
            @test roundtrip([make_pt(1)], "varvalue") == VarValue([make_pt(1)], "$NS.Pt[]")
            @test roundtrip(reshape([sub(1), sub(2)], 1, 2), "varvalue") ==
                  VarValue(reshape([sub(1), sub(2)], 1, 2), "$NS.Sub[*]")
            @test roundtrip(vec3(1, 2, 3), "varvalue") == VarValue([vec3(1, 2, 3)], "$NS.Vec3[]")
            @test roundtrip(reshape([vec3(1, 2, 3)], 1, 1), "varvalue") ==
                  VarValue(reshape([vec3(1, 2, 3)], 1, 1), "$NS.Vec3[*]")
            l = roundtrip(Any["a", 1.0], "varvalue")
            @test l.datatype == "varvalue{list}" && l.data == Any[VarValue("a", "string"), VarValue([1.0], "double[]")]
            m = roundtrip(Dict(1 => "a"), "varvalue")
            @test m.datatype == "varvalue{int32}" && m.data == Dict(Int32(1) => VarValue("a", "string"))
            @test_throws RRError roundtrip(:sym => 1, "varvalue")
        end

        @testset "through a service over the intra transport" begin
            mutable struct Store
                e::Any
                any::Any
                echo::Function
            end
            store = Store(nothing, nothing, x -> x)
            RR.start_intra_server(node)
            svc = RR.register_service(node, "store", "$NS.Store", store)
            cnode = RR.Node(name = "experimental.julia_types_client", request_timeout_ms = 15_000)
            try
                c = RR.connect_service(cnode, "rr+intra:///?nodename=experimental.julia_types_test&service=store")
                RR.set_property(c, "e", make_everything())
                check_everything(RR.get_property(c, "e"), make_everything())
                @test store.e.pt == make_pt(1)                          # the service got Julia values
                check_everything(RR.call_function(c, "echo", make_everything()), make_everything())
                RR.set_property(c, "any", reshape([make_pt(1), make_pt(2)], 2, 1))
                @test store.any == VarValue(reshape([make_pt(1), make_pt(2)], 2, 1), "$NS.Pt[*]")
                @test RR.get_property(c, "any") == store.any
                RR.disconnect(c)
            finally
                close(svc)
                RR.shutdown(cnode)
            end
        end
    end
finally
    RR.shutdown(node)
end
