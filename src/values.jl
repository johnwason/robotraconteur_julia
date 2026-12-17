# Julia values of Robot Raconteur named types (CLAUDE.md D7). Types come from robdefs at run
# time, so structures, pods and namedarrays are generic values with property access, not
# Julia structs made at run time.
#
#   structure        RRStructure (fields by name), or nothing for null
#   pod              RRPod; pod[] is Vector{RRPod}; pod[*] is Array{RRPod,N}
#   namedarray       RRNamedArray{T} over its flat T data; namedarray[] is Vector, [*] is Array{.,N}
#   varvalue         VarValue(data, "type string") on unpack; packing infers common types

abstract type RRFieldValue end

"""A structure value: its qualified type name and fields."""
struct RRStructure <: RRFieldValue
    type::String
    fields::Dict{Symbol,Any}
end
"""A pod value: its qualified type name and fields."""
struct RRPod <: RRFieldValue
    type::String
    fields::Dict{Symbol,Any}
end

RRStructure(type::AbstractString; kw...) = RRStructure(String(type), Dict{Symbol,Any}(kw))
RRPod(type::AbstractString; kw...) = RRPod(String(type), Dict{Symbol,Any}(kw))

rrtype(v::RRFieldValue) = getfield(v, :type)
fields(v::RRFieldValue) = getfield(v, :fields)
function Base.getproperty(v::RRFieldValue, s::Symbol)
    f = fields(v)
    haskey(f, s) || throw(ArgumentError("$(rrtype(v)) has no field $s"))
    f[s]
end
function Base.setproperty!(v::RRFieldValue, s::Symbol, x)
    f = fields(v)
    haskey(f, s) || throw(ArgumentError("$(rrtype(v)) has no field $s"))
    f[s] = x
end
Base.propertynames(v::RRFieldValue) = collect(keys(fields(v)))
Base.:(==)(a::T, b::T) where {T<:RRFieldValue} = rrtype(a) == rrtype(b) && fields(a) == fields(b)
Base.isequal(a::T, b::T) where {T<:RRFieldValue} = rrtype(a) == rrtype(b) && isequal(fields(a), fields(b))
Base.hash(v::RRFieldValue, h::UInt) = hash(fields(v), hash(rrtype(v), h))
function Base.show(io::IO, v::RRFieldValue)
    print(io, nameof(typeof(v)), "(\"", rrtype(v), "\"")
    for (k, x) in sort!(collect(fields(v)); by = first)
        print(io, ", ", k, "=")
        show(io, x)
    end
    print(io, ")")
end

"""A namedarray value: its qualified type name and flat element data (column-major for array fields)."""
struct RRNamedArray{T} <: AbstractVector{T}
    type::String
    data::Vector{T}
end
rrtype(v::RRNamedArray) = getfield(v, :type)
Base.size(v::RRNamedArray) = size(getfield(v, :data))
Base.getindex(v::RRNamedArray, i::Int) = getfield(v, :data)[i]
Base.setindex!(v::RRNamedArray, x, i::Int) = (getfield(v, :data)[i] = x)
Base.:(==)(a::RRNamedArray, b::RRNamedArray) = rrtype(a) == rrtype(b) && getfield(a, :data) == getfield(b, :data)

# Field access needs the layout from the definition, attached once a value was packed or
# unpacked through a context (NAMEDARRAY_LAYOUTS, keyed by type name).
const NAMEDARRAY_LAYOUTS = Dict{String,Any}()
const NAMEDARRAY_LAYOUTS_LOCK = ReentrantLock()

struct NAField
    offset::Int                 # 0-based offset into the flat data
    count::Int                  # element count
    shape::Union{Nothing,Vector{Int}}   # nothing: a scalar; else array dims
    sub::Union{Nothing,String}  # namedarray type of a nested field
    sublen::Int                 # element count of one nested namedarray
end

function Base.getproperty(v::RRNamedArray, s::Symbol)
    layout = @lock NAMEDARRAY_LAYOUTS_LOCK get(NAMEDARRAY_LAYOUTS, rrtype(v), nothing)
    layout === nothing && throw(ArgumentError("no layout known for namedarray $(rrtype(v))"))
    f = get(layout, s, nothing)
    f === nothing && throw(ArgumentError("$(rrtype(v)) has no field $s"))
    d = getfield(v, :data)
    if f.sub !== nothing
        if f.shape === nothing
            return RRNamedArray(f.sub, d[f.offset+1:f.offset+f.count])
        end
        return [RRNamedArray(f.sub, d[f.offset+(i-1)*f.sublen+1:f.offset+i*f.sublen]) for i in 1:f.count÷f.sublen]
    end
    f.shape === nothing && return d[f.offset+1]
    reshape(d[f.offset+1:f.offset+f.count], f.shape...)
end
function Base.setproperty!(v::RRNamedArray, s::Symbol, x)
    layout = @lock NAMEDARRAY_LAYOUTS_LOCK get(NAMEDARRAY_LAYOUTS, rrtype(v), nothing)
    layout === nothing && throw(ArgumentError("no layout known for namedarray $(rrtype(v))"))
    f = get(layout, s, nothing)
    f === nothing && throw(ArgumentError("$(rrtype(v)) has no field $s"))
    d = getfield(v, :data)
    if f.sub !== nothing
        src = f.shape === nothing ? getfield(x, :data) : reduce(vcat, (getfield(y, :data) for y in x))
        length(src) == f.count || throw(DimensionMismatch("field $s needs $(f.count) elements"))
        d[f.offset+1:f.offset+f.count] .= src
    elseif f.shape === nothing
        d[f.offset+1] = x
    else
        length(x) == f.count || throw(DimensionMismatch("field $s needs $(f.count) elements"))
        d[f.offset+1:f.offset+f.count] .= vec(x)
    end
    x
end
function Base.propertynames(v::RRNamedArray)
    layout = @lock NAMEDARRAY_LAYOUTS_LOCK get(NAMEDARRAY_LAYOUTS, rrtype(v), nothing)
    layout === nothing ? Symbol[] : collect(keys(layout))
end
Base.show(io::IO, v::RRNamedArray) = print(io, "RRNamedArray(\"", rrtype(v), "\", ", getfield(v, :data), ")")
Base.show(io::IO, ::MIME"text/plain", v::RRNamedArray) = show(io, v)

"""A varvalue: data and its robdef type string (e.g. `"double[]"`, `"com.example.S{list}"`)."""
struct VarValue
    data::Any
    datatype::String
end
Base.:(==)(a::VarValue, b::VarValue) = a.datatype == b.datatype && isequal(a.data, b.data)
