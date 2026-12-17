# The JSON codec: the core's JsonCodec (Robot Raconteur JSON Encoding Standard), with values
# packed and unpacked by this binding (D9). Named types come from definitions added to the
# codec, the node's registered types, and the types a client pulled.

const JSON_USE_BASE64 = Int32(1)
const JSON_B64_THRESHOLD = Int32(2)
const JSON_INDENT = Int32(3)
const JSON_EMBED = Int32(4)

mutable struct JsonCodec
    ptr::Ptr{Cvoid}
    node::Node
    client::Union{Nothing,Client}
    types::TypeContext
end

"""
    JsonCodec(node; client=nothing)

A JSON codec for the node's service types, and those `client` pulled if given.
Options are properties: `use_base64`, `base64_array_length_threshold`, `indent`,
`embed_service_definitions`.
"""
function JsonCodec(node::Node; client::Union{Nothing,Client} = nothing)
    cp = client === nothing ? C_NULL : live(client)
    p = checkptr(@ccall librrjl.rrjl_json_new(alive(node)::Ptr{Cvoid}, cp::Ptr{Cvoid})::Ptr{Cvoid})
    j = JsonCodec(p, node, client, TypeContext(_ -> ""))
    setfield!(j, :types, TypeContext(name -> out_string((o, l) -> @ccall librrjl.rrjl_json_service_def(
        jlive(j)::Ptr{Cvoid}, name::Ptr{UInt8}, sizeof(name)::Csize_t, o::Ptr{Ptr{UInt8}}, l::Ptr{Csize_t})::Int32)))
    finalizer(j) do x
        x.ptr == C_NULL || @ccall librrjl.rrjl_json_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
end

function jlive(j::JsonCodec)
    p = getfield(j, :ptr)
    p == C_NULL && throw(RRError("RobotRaconteur.InvalidOperation", "the JSON codec was closed"))
    p
end

const JSON_OPTIONS = (use_base64 = JSON_USE_BASE64, base64_array_length_threshold = JSON_B64_THRESHOLD,
                      indent = JSON_INDENT, embed_service_definitions = JSON_EMBED)

function Base.getproperty(j::JsonCodec, f::Symbol)
    if haskey(JSON_OPTIONS, f)
        v = Ref{Int32}(0)
        check(@ccall librrjl.rrjl_json_get_option(jlive(j)::Ptr{Cvoid}, JSON_OPTIONS[f]::Int32, v::Ptr{Int32})::Int32)
        return f in (:use_base64, :embed_service_definitions) ? v[] != 0 : Int(v[])
    end
    getfield(j, f)
end

function Base.setproperty!(j::JsonCodec, f::Symbol, v)
    haskey(JSON_OPTIONS, f) || return setfield!(j, f, v)
    check(@ccall librrjl.rrjl_json_set_option(jlive(j)::Ptr{Cvoid}, JSON_OPTIONS[f]::Int32, Int32(v)::Int32)::Int32)
    v
end

Base.propertynames(j::JsonCodec) = (fieldnames(JsonCodec)..., keys(JSON_OPTIONS)...)

"""Add a service definition (robdef text) to the codec only (not to the node)."""
function add_service_definition(j::JsonCodec, robdef::AbstractString)
    s = String(robdef)
    check(@ccall librrjl.rrjl_json_add_service_def(jlive(j)::Ptr{Cvoid}, s::Cstring, sizeof(s)::Csize_t)::Int32)
    @lock j.types.lock empty!(j.types.services)
    return
end

json_type(type::AbstractString) = parse_type(String(type), "value")

function encode(j::JsonCodec, document::Bool, value, type::AbstractString)
    t = String(type)
    e = pack_value(value, json_type(t), j.types)
    out_string((o, l) -> GC.@preserve e @ccall librrjl.rrjl_json_encode(
        jlive(j)::Ptr{Cvoid}, Int32(document)::Int32, e.ptr::Ptr{Cvoid}, t::Cstring, sizeof(t)::Csize_t,
        o::Ptr{Ptr{UInt8}}, l::Ptr{Csize_t})::Int32)
end

"""Encode `value` of RR type `type` (e.g. `"double[]"`, `"example.Pose"`) as a JSON value."""
encode_value(j::JsonCodec, value, type::AbstractString) = encode(j, false, value, type)

"""Encode `value` of RR type `type` as a JSON document (with `\$type`)."""
encode_document(j::JsonCodec, value, type::AbstractString) = encode(j, true, value, type)

"""Decode a JSON value of the RR type `type`."""
function decode_value(j::JsonCodec, json::AbstractString, type::AbstractString)
    s = String(json); t = String(type); nm = "value"
    p = checkptr(@ccall librrjl.rrjl_json_decode_value(jlive(j)::Ptr{Cvoid}, s::Cstring, sizeof(s)::Csize_t,
                                                        t::Cstring, sizeof(t)::Csize_t, nm::Cstring,
                                                        sizeof(nm)::Csize_t)::Ptr{Cvoid})
    unpack(Elem(p), json_type(t), j.types)
end

"""Decode a JSON document: returns `(value, type)`."""
function decode_document(j::JsonCodec, json::AbstractString)
    s = String(json)
    tp = Ref{Ptr{UInt8}}(); tl = Ref{Csize_t}()
    p = checkptr(@ccall librrjl.rrjl_json_decode_document(jlive(j)::Ptr{Cvoid}, s::Cstring, sizeof(s)::Csize_t,
                                                           tp::Ptr{Ptr{UInt8}}, tl::Ptr{Csize_t})::Ptr{Cvoid})
    t = unsafe_string(tp[], tl[])
    (unpack(Elem(p), json_type(t), j.types), t)
end

# Low level: a packed element as JSON (with its name and type information), and back.
function encode_message_element(j::JsonCodec, e::Elem)
    out_string((o, l) -> GC.@preserve e @ccall librrjl.rrjl_json_encode_message_element(
        jlive(j)::Ptr{Cvoid}, e.ptr::Ptr{Cvoid}, o::Ptr{Ptr{UInt8}}, l::Ptr{Csize_t})::Int32)
end

function decode_message_element(j::JsonCodec, json::AbstractString)
    s = String(json)
    Elem(checkptr(@ccall librrjl.rrjl_json_decode_message_element(jlive(j)::Ptr{Cvoid}, s::Cstring,
                                                                   sizeof(s)::Csize_t)::Ptr{Cvoid}))
end

function Base.close(j::JsonCodec)
    p = getfield(j, :ptr)
    p == C_NULL && return
    @ccall librrjl.rrjl_json_free(p::Ptr{Cvoid})::Cvoid
    setfield!(j, :ptr, C_NULL)
    return
end
