# The JSON codec: a port of the core's test/python/RobotRaconteurTest/test_json_codec.py,
# including the pulled-types test with two nodes over the intra transport.

using Test
using RobotRaconteur
const RR = RobotRaconteur

const NS = "experimental.json_jl_test"
const ROBDEF = """service $NS
stdver 0.10

enum testenum
    a = 1,
    b = 5
end

namedarray vec3
    field double x
    field double y
    field double z
end

pod testpod
    field double a
    field int32[3] b
    field vec3 v
end

struct teststruct
    field string s
    field double[] d
    field int32 i
    field testenum e
    field vec3 v
    field testpod p
    field varvalue vv
    field teststruct{list} children
    field string{int32} m
end

object testobj
    property double p
end
"""

vec3(x = 0.0, y = 0.0, z = 0.0) = RRNamedArray("$NS.vec3", Float64[x, y, z])
testpod(a = 0.0) = RRPod("$NS.testpod"; a = a, b = Int32[0, 0, 0], v = vec3())

function roundtrip(codec, value, type1)
    j = RR.encode_value(codec, value, type1)
    v2 = RR.decode_value(codec, j, type1)
    doc = RR.encode_document(codec, value, type1)
    @test occursin("\"\$type\":\"$type1\"", replace(doc, r"\s" => ""))
    v3, t3 = RR.decode_document(codec, doc)
    @test t3 == type1
    j, v2, v3
end

node = RR.Node(name = "$NS.node")
RR.register_service_type(node, ROBDEF)
try
    @testset "JSON codec" begin
        codec = RR.JsonCodec(node)

        @testset "numbers" begin
            j, v2, v3 = roundtrip(codec, 1.5, "double")
            @test j == "1.5"
            @test v2 == 1.5 && v3 == 1.5
            a = Int32[1, 2, 3]
            j, v2, v3 = roundtrip(codec, a, "int32[]")
            @test j == "[1,2,3]"
            @test v2 == a && v3 == a && eltype(v2) == Int32
            _, v2, _ = roundtrip(codec, [1.0, 2.5], "double[2]")
            @test v2 == [1.0, 2.5]
            c = ComplexF64[1 + 2im, 3 - 4im]
            _, v2, _ = roundtrip(codec, c, "cdouble[]")
            @test v2 == c
            _, v2, _ = roundtrip(codec, true, "bool")
            @test v2 === true
            _, v2, _ = roundtrip(codec, typemin(Int64), "int64")
            @test v2 == typemin(Int64)
            m = reshape(collect(0.0:5.0), 2, 3)
            _, v2, v3 = roundtrip(codec, m, "double[*]")
            @test v2 == m && v3 == m && size(v2) == (2, 3)
        end

        @testset "strings and containers" begin
            s = "hello é 日本"
            _, v2, _ = roundtrip(codec, s, "string")
            @test v2 == s
            _, v2, _ = roundtrip(codec, ["a", "b"], "string{list}")
            @test v2 == ["a", "b"]
            _, v2, _ = roundtrip(codec, Dict(Int32(1) => "a", Int32(5) => "b"), "string{int32}")
            @test v2 == Dict(Int32(1) => "a", Int32(5) => "b")
            _, v2, _ = roundtrip(codec, Dict("k" => [1.0]), "double[]{string}")
            @test v2["k"] == [1.0]
            _, v2, v3 = roundtrip(codec, nothing, "string{list}")
            @test v2 === nothing && v3 === nothing
        end

        @testset "named types" begin
            _, v2, _ = roundtrip(codec, 5, "$NS.testenum")
            @test v2 == 5
            va = [vec3(), vec3(2.0)]
            _, v2, _ = roundtrip(codec, va, "$NS.vec3[]")
            @test v2[2].x == 2.0
            p = RRPod("$NS.testpod"; a = 3.0, b = Int32[1, 2, 3], v = vec3())
            _, v2, _ = roundtrip(codec, p, "$NS.testpod")
            @test v2.a == 3.0
            @test v2.b == [1, 2, 3]

            child = RRStructure("$NS.teststruct"; s = "child", d = Float64[], i = Int32(0), e = 1, v = vec3(),
                                p = testpod(), vv = nothing, children = nothing, m = nothing)
            st = RRStructure("$NS.teststruct"; s = "abc", d = [1.0, 2.0], i = Int32(7), e = 5, v = vec3(),
                             p = testpod(), vv = VarValue(UInt8[4, 5], "uint8[]"), children = [child],
                             m = Dict(Int32(2) => "two"))
            _, v2, v3 = roundtrip(codec, st, "$NS.teststruct")
            for v in (v2, v3)
                @test v.s == "abc"
                @test v.d == [1.0, 2.0]
                @test v.i == 7
                @test v.e == 5
                @test v.vv.datatype == "uint8[]"
                @test v.vv.data == [4, 5]
                @test v.children[1].s == "child"
                @test v.children[1].vv === nothing
                @test v.m == Dict(Int32(2) => "two")
            end
        end

        @testset "varvalue" begin
            # The root type must be concrete: a varvalue is encoded with the type of its data.
            vv = VarValue([1.0, 2.0], "double[]")
            @test_throws RRError RR.encode_value(codec, vv, "varvalue")
            _, v2, _ = roundtrip(codec, vv.data, vv.datatype)
            @test v2 == [1.0, 2.0]
            st = RRStructure("$NS.teststruct"; s = "", d = Float64[], i = Int32(0), e = 1, v = vec3(), p = testpod(),
                             vv = VarValue("x", "string"), children = nothing, m = nothing)
            _, v2, _ = roundtrip(codec, st, "$NS.teststruct")
            @test v2.vv.datatype == "string"
            @test v2.vv.data == "x"
        end

        @testset "options" begin
            a = [1.0, 2.0, 3.0]
            c = RR.JsonCodec(node)
            @test c.node === node
            @test c.use_base64 == false
            @test c.base64_array_length_threshold == -1
            @test c.indent == -1
            @test c.embed_service_definitions == false

            c.use_base64 = true
            @test c.use_base64
            j = RR.encode_value(c, a, "double[]")
            @test occursin("\$b64value", j)
            @test RR.decode_value(c, j, "double[]") == a
            c.use_base64 = false
            c.base64_array_length_threshold = 2
            @test c.base64_array_length_threshold == 2
            @test occursin("\$b64value", RR.encode_value(c, a, "double[]"))
            c.base64_array_length_threshold = 3
            @test !occursin("\$b64value", RR.encode_value(c, a, "double[]"))
            c.indent = 2
            @test c.indent == 2
            @test occursin("\n", RR.encode_document(c, a, "double[]"))
            c.indent = -1

            @test !occursin("\$robotraconteur-robdef", RR.encode_document(c, 5, "$NS.testenum"))
            c.embed_service_definitions = true
            @test c.embed_service_definitions
            @test occursin("\$robotraconteur-robdef", RR.encode_document(c, 5, "$NS.testenum"))

            # A definition added to the codec only, not the node
            RR.add_service_definition(c, "service experimental.json_jl_only\nstdver 0.10\n" *
                                         "struct s2\n    field double x\nend\n")
            s2 = RRStructure("experimental.json_jl_only.s2"; x = 2.5)
            @test RR.decode_value(c, RR.encode_value(c, s2, "experimental.json_jl_only.s2"),
                                  "experimental.json_jl_only.s2").x == 2.5
            @test_throws RRError RR.encode_value(codec, s2, "experimental.json_jl_only.s2")
            @test_throws RRError RR.add_service_definition(c, "service bad\nstruct x\nfield nosuch y\nend\n")

            el = RR.pack_value([1.0], RR.parse_type("double[]"), node.types)
            RR.setname!(el, "value")
            el2 = RR.decode_message_element(c, RR.encode_message_element(c, el))
            @test RR.elem_name(RR.header(el2)) == "value"
        end

        @testset "errors" begin
            @test_throws RRError RR.decode_value(codec, "[1,", "double[]")
            @test_throws RRError RR.decode_value(codec, "\"abc\"", "double[]")
            @test_throws RRError RR.encode_value(codec, 1, "experimental.not_registered.S")
        end
    end
finally
    RR.shutdown(node)
end

const PULLED_NS = "experimental.json_jl_pulled"
const PULLED_ROBDEF = """service $PULLED_NS
stdver 0.10

struct pulledstruct
    field string s
    field int32[] a
end

object pulledobj
    property double p
end
"""

mutable struct PulledObj
    p::Float64
end

@testset "JSON codec: types a client pulled" begin
    server = RR.Node(name = "json_jl_pulled_server")
    client = RR.Node(name = "json_jl_pulled_client")
    try
        RR.start_intra_server(server)
        RR.register_service_type(server, PULLED_ROBDEF)
        svc = RR.register_service(server, "service1", "$PULLED_NS.pulledobj", PulledObj(1.0))
        c = RR.connect_service(client, "rr+intra:///?nodename=json_jl_pulled_server&service=service1")
        typ = "$PULLED_NS.pulledstruct"
        s = RRStructure(typ; s = "abc", a = Int32[1, 2])

        @test_throws RRError RR.encode_value(RR.JsonCodec(client), s, typ)   # the node has not registered it

        codec = RR.JsonCodec(client; client = c)
        j = RR.encode_value(codec, s, typ)
        s2 = RR.decode_value(codec, j, typ)
        @test s2.s == "abc"
        @test s2.a == [1, 2]
        codec.embed_service_definitions = true
        doc = RR.encode_document(codec, s, typ)
        @test occursin(PULLED_NS, doc) && occursin("\$robotraconteur-robdef", doc)
        s3, t3 = RR.decode_document(codec, doc)
        @test t3 == typ
        @test s3.s == "abc"
        disconnect(c)
        close(svc)
    finally
        RR.shutdown(client)
        RR.shutdown(server)
    end
end
