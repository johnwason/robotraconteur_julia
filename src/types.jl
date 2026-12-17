# Robot Raconteur types in Julia: robdef type strings, service definitions dumped by
# librrjl (native/src/defs.cpp), and a TypeContext that loads them on demand.

const DATATYPE_CODES = Dict{String,Int32}(
    "void" => 0, "double" => 1, "single" => 2, "int8" => 3, "uint8" => 4, "int16" => 5, "uint16" => 6,
    "int32" => 7, "uint32" => 8, "int64" => 9, "uint64" => 10, "string" => 11, "cdouble" => 12,
    "csingle" => 13, "bool" => 14, "varvalue" => 105, "varobject" => 106)

const DT_VOID = Int32(0)
const DT_STRING = Int32(11)
const DT_BOOL = Int32(14)
const DT_STRUCTURE = Int32(101)
const DT_VECTOR = Int32(102)        # map with int32 keys
const DT_DICTIONARY = Int32(103)    # map with string keys
const DT_VARVALUE = Int32(105)
const DT_VAROBJECT = Int32(106)
const DT_LIST = Int32(108)
const DT_POD = Int32(109)
const DT_POD_ARRAY = Int32(110)
const DT_POD_MULTIDIMARRAY = Int32(111)
const DT_NAMEDTYPE = Int32(113)
const DT_NAMEDARRAY_ARRAY = Int32(115)
const DT_NAMEDARRAY_MULTIDIMARRAY = Int32(116)
const DT_MULTIDIMARRAY = Int32(117)

const ARRAY_NONE = Int8(0)
const ARRAY_ARRAY = Int8(1)
const ARRAY_MULTIDIM = Int8(2)

const CONTAINER_NONE = Int8(0)
const CONTAINER_LIST = Int8(1)
const CONTAINER_MAP_INT32 = Int8(2)
const CONTAINER_MAP_STRING = Int8(3)
const CONTAINER_GENERATOR = Int8(4)

"""Julia element type of a numeric RR data type code (1–10, 12–14)."""
const NUMERIC_TYPES = Dict{Int32,DataType}(
    1 => Float64, 2 => Float32, 3 => Int8, 4 => UInt8, 5 => Int16, 6 => UInt16, 7 => Int32, 8 => UInt32,
    9 => Int64, 10 => UInt64, 12 => ComplexF64, 13 => ComplexF32, 14 => Bool)
const NUMERIC_CODES = Dict{DataType,Int32}(v => k for (k, v) in NUMERIC_TYPES)
isnumeric_dt(dt::Integer) = haskey(NUMERIC_TYPES, Int32(dt))
datatype_name(dt::Integer) = (for (k, v) in DATATYPE_CODES; v == dt && return k; end; string(dt))

"""A robdef type, e.g. `double[3,3]`, `com.example.S{list}`, with an optional field or parameter name."""
struct TypeDef
    name::String
    base::String              # "double", "string", "varvalue", or a qualified named type
    datatype::Int32           # code from DATATYPE_CODES, or DT_NAMEDTYPE
    arraytype::Int8
    dims::Vector{Int}         # fixed or maximum lengths; empty if none
    varlength::Bool
    container::Int8
end

const TYPE_RE = r"^([A-Za-z_][A-Za-z0-9_.]*)(?:\[([^\]]*)\])?(?:\{([a-z0-9]+)\})?$"

"""Parse a robdef type string (named types should be qualified)."""
function parse_type(s::AbstractString, name::AbstractString = "")
    m = match(TYPE_RE, strip(s))
    m === nothing && throw(RRError("RobotRaconteur.ServiceDefinitionError", "invalid type string '$s'"))
    base = String(m[1])
    dt = get(DATATYPE_CODES, base, DT_NAMEDTYPE)
    arraytype = ARRAY_NONE; dims = Int[]; varlength = false
    if m[2] !== nothing
        a = String(m[2])
        if a == ""
            arraytype = ARRAY_ARRAY; varlength = true
        elseif a == "*"
            arraytype = ARRAY_MULTIDIM; varlength = true
        elseif occursin(',', a)
            arraytype = ARRAY_MULTIDIM; dims = parse.(Int, split(a, ','))
        elseif endswith(a, "-")
            arraytype = ARRAY_ARRAY; varlength = true; dims = [parse(Int, a[1:end-1])]
        else
            arraytype = ARRAY_ARRAY; dims = [parse(Int, a)]
        end
    end
    container = CONTAINER_NONE
    if m[3] !== nothing
        container = m[3] == "list" ? CONTAINER_LIST : m[3] == "int32" ? CONTAINER_MAP_INT32 :
                    m[3] == "string" ? CONTAINER_MAP_STRING : m[3] == "generator" ? CONTAINER_GENERATOR :
                    throw(RRError("RobotRaconteur.ServiceDefinitionError", "invalid container in '$s'"))
    end
    TypeDef(String(name), base, dt, arraytype, dims, varlength, container)
end

function type_string(t::TypeDef)
    s = t.base
    if t.arraytype == ARRAY_ARRAY
        s *= isempty(t.dims) ? "[]" : t.varlength ? "[$(t.dims[1])-]" : "[$(t.dims[1])]"
    elseif t.arraytype == ARRAY_MULTIDIM
        s *= t.varlength || isempty(t.dims) ? "[*]" : "[" * join(t.dims, ",") * "]"
    end
    t.container == CONTAINER_LIST && (s *= "{list}")
    t.container == CONTAINER_MAP_INT32 && (s *= "{int32}")
    t.container == CONTAINER_MAP_STRING && (s *= "{string}")
    t.container == CONTAINER_GENERATOR && (s *= "{generator}")
    s
end
Base.show(io::IO, t::TypeDef) = print(io, "TypeDef(\"", type_string(t), "\")")

remove_container(t::TypeDef) = TypeDef(t.name, t.base, t.datatype, t.arraytype, t.dims, t.varlength, CONTAINER_NONE)
remove_array(t::TypeDef) = TypeDef(t.name, t.base, t.datatype, ARRAY_NONE, Int[], false, t.container)
element_count(t::TypeDef) = isempty(t.dims) ? 0 : prod(t.dims)

"""A member of an object type."""
struct MemberDef
    kind::Symbol                # :property, :function, :event, :objref, :pipe, :callback, :wire, :memory
    name::String
    type::Union{Nothing,TypeDef}  # property/pipe/wire/memory type, function/callback return type
    objtype::String             # objref: the object type (qualified) plus index suffix
    direction::Int8             # 0 both, 1 readonly, 2 writeonly
    params::Vector{TypeDef}
    modifiers::Vector{String}
end

"""A named type: struct, pod, namedarray, object or enum."""
mutable struct EntryDef
    kind::Symbol
    name::String                # qualified
    fields::Vector{TypeDef}
    members::Dict{String,MemberDef}
    na_type::Int32              # namedarray element type
    na_count::Int               # namedarray element count
    enum_values::Vector{Pair{String,Int32}}
    constants::Vector{Tuple{String,TypeDef,String}}   # (name, type, value)
    layout::Any                 # namedarray field layout, computed on first use
end
EntryDef(kind, name) = EntryDef(kind, name, TypeDef[], Dict{String,MemberDef}(), 0, 0, Pair{String,Int32}[],
                                Tuple{String,TypeDef,String}[], nothing)

struct ServiceDef
    name::String
    imports::Vector{String}
    entries::Dict{String,EntryDef}
    constants::Vector{Tuple{String,TypeDef,String}}
end

function parse_params(s::AbstractString)
    isempty(s) && return TypeDef[]
    map(split(s, ';')) do p
        n, t = split(p, ':'; limit = 2)
        parse_type(t, n)
    end
end

"""Parse the dump of librrjl's rrjl_*_service_def."""
function parse_service_def(text::AbstractString)
    name = ""; imports = String[]; entries = Dict{String,EntryDef}(); constants = Tuple{String,TypeDef,String}[]
    cur = nothing
    for line in split(text, '\n'; keepempty = false)
        f = split(line, '\t')
        tag = f[1]
        if tag == "service"
            name = String(f[2])
        elseif tag == "import"
            push!(imports, String(f[2]))
        elseif tag == "entry"
            cur = EntryDef(Symbol(f[2]), String(f[3]))
            cur.na_type = parse(Int32, f[4]); cur.na_count = parse(Int, f[5])
            entries[cur.name] = cur
        elseif tag == "field"
            push!(cur.fields, parse_type(f[3], f[2]))
        elseif tag == "member"
            kind = Symbol(f[2])
            t = nothing; objtype = ""
            if kind == :objref
                objtype = String(f[4])
            elseif !isempty(f[4])
                t = parse_type(f[4], f[3])
            end
            mods = isempty(f[7]) ? String[] : String.(split(f[7], ','))
            cur.members[String(f[3])] = MemberDef(kind, String(f[3]), t, objtype, parse(Int8, f[5]),
                                                  parse_params(f[6]), mods)
        elseif tag == "enum"
            cur = EntryDef(:enum, String(f[2]))
            entries[cur.name] = cur
        elseif tag == "enumvalue"
            push!(cur.enum_values, String(f[2]) => parse(Int32, f[3]))
        elseif tag == "constant"
            c = (String(f[3]), parse_type(f[4], f[3]), String(f[5]))
            if isempty(f[2])
                push!(constants, c)
            else
                push!(entries[name*"."*f[2]].constants, c)
            end
        end
    end
    ServiceDef(name, imports, entries, constants)
end

"""
Where definitions come from: `loader(service_name) -> dump text`. Definitions are parsed once,
on first use, and cached.
"""
mutable struct TypeContext
    loader::Function
    services::Dict{String,ServiceDef}
    lock::ReentrantLock
end
TypeContext(loader::Function) = TypeContext(loader, Dict{String,ServiceDef}(), ReentrantLock())

function service_def(ctx::TypeContext, name::AbstractString)
    @lock ctx.lock begin
        d = get(ctx.services, name, nothing)
        d === nothing || return d
        d = parse_service_def(ctx.loader(String(name)))
        ctx.services[String(name)] = d
        return d
    end
end

function split_qualified(name::AbstractString)
    i = findlast('.', name)
    i === nothing && throw(RRError("RobotRaconteur.ServiceDefinitionError", "'$name' is not a qualified name"))
    name[1:i-1], name[i+1:end]
end

"""The named type `name` (qualified)."""
function resolve(ctx::TypeContext, name::AbstractString)
    svc, _ = split_qualified(name)
    e = get(service_def(ctx, svc).entries, name, nothing)
    e === nothing && throw(RRError("RobotRaconteur.ServiceDefinitionError", "type $name not found"))
    e
end
resolve(ctx::TypeContext, t::TypeDef) = resolve(ctx, t.base)

# ---- constants and enums

# A robdef string constant: JSON-style escapes, including UTF-16 surrogate pairs.
function parse_string_constant(s::AbstractString)
    s = strip(s)
    (startswith(s, '"') && endswith(s, '"')) || return String(s)
    cu = collect(s[2:prevind(s, lastindex(s))])
    out = IOBuffer(); i = 1
    while i <= length(cu)
        c = cu[i]
        if c != '\\' || i == length(cu)
            write(out, c); i += 1; continue
        end
        e = cu[i+1]; i += 2
        if e == 'u'
            u = parse(UInt16, String(cu[i:i+3]); base = 16); i += 4
            if 0xd800 <= u <= 0xdbff && i + 5 <= length(cu) + 1 && cu[i] == '\\' && cu[i+1] == 'u'
                lo = parse(UInt16, String(cu[i+2:i+5]); base = 16); i += 6
                write(out, Char(0x10000 + ((UInt32(u) - 0xd800) << 10) + (UInt32(lo) - 0xdc00)))
            else
                write(out, Char(u))
            end
        else
            write(out, get(Dict('n' => '\n', 't' => '\t', 'r' => '\r', 'b' => '\b', 'f' => '\f'), e, e))
        end
    end
    String(take!(out))
end

function parse_number_constant(T::DataType, s::AbstractString)
    s = replace(strip(s), "+" => "")
    neg = startswith(s, "-")
    body = neg ? s[2:end] : s
    if T <: Integer && startswith(lowercase(body), "0x")
        v = parse(BigInt, body[3:end]; base = 16)
        return T(neg ? -v : v)
    end
    T <: Integer ? parse(T, s) : parse(T, s)
end

function parse_constant(t::TypeDef, s::AbstractString)
    t.datatype == DT_STRING && return parse_string_constant(s)
    T = get(NUMERIC_TYPES, t.datatype, nothing)
    T === nothing && return String(s)    # struct constants stay as their robdef text
    if t.arraytype == ARRAY_ARRAY
        inner = strip(strip(s), ['{', '}', ' '])
        isempty(inner) && return T[]
        return T[parse_number_constant(T, x) for x in split(inner, ',')]
    end
    parse_number_constant(T, s)
end

"""
    get_constants(c::Client, service) -> Dict{String,Any}
    get_constants(node::Node, service) -> Dict{String,Any}

The constants and enums of service definition `service` (e.g. `"com.example.myservice"`):
constant name => value (numbers, numeric vectors and strings; struct constants as their robdef
text), and enum name => Dict(value name => Int32). Object constants are under the object's name.
"""
function constants_of(ctx::TypeContext, service::AbstractString)
    sd = service_def(ctx, String(service))
    out = Dict{String,Any}()
    for (n, t, v) in sd.constants
        out[n] = parse_constant(t, v)
    end
    for (qn, e) in sd.entries
        short = String(last(split(qn, '.')))
        if e.kind == :enum
            out[short] = Dict{String,Int32}(e.enum_values)
        elseif !isempty(e.constants)
            out[short] = Dict{String,Any}(n => parse_constant(t, v) for (n, t, v) in e.constants)
        end
    end
    out
end
