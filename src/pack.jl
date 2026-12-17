# Packing and unpacking (CLAUDE.md D8, D9). Spike scope: numeric scalars and arrays, strings.

"""A native MessageElement handle, freed by its finalizer."""
mutable struct Elem
    ptr::Ptr{Cvoid}
    function Elem(p::Ptr{Cvoid})
        e = new(checkptr(p))
        finalizer(e) do x
            @ccall librrjl.rrjl_elem_free(x.ptr::Ptr{Cvoid})::Cvoid
        end
    end
end
Base.unsafe_convert(::Type{Ptr{Cvoid}}, e::Elem) = e.ptr

"""The type of a value from the service definition (`rrjl_typeinfo`)."""
struct TypeInfo
    datatype::Int32
    arraytype::Int32
    container::Int32
    varlength::Int32
    length::Int32
end
TypeInfo() = TypeInfo(0, 0, 0, 0, 0)

const DT_VOID = Int32(0)
const DT_STRING = Int32(11)
const NUMERIC_TYPES = (Float64, Float32, Int8, UInt8, Int16, UInt16, Int32, UInt32, Int64, UInt64)
numeric_type(dt::Integer) = 1 <= dt <= 10 ? NUMERIC_TYPES[dt] : nothing
datatype_code(::Type{T}) where {T} = Int32(findfirst(==(T), NUMERIC_TYPES))

function unsupported(t::TypeInfo)
    throw(RRError("RobotRaconteur.DataTypeError",
                  "type not supported by the spike: datatype $(t.datatype), arraytype $(t.arraytype), container $(t.container)"))
end

new_numeric(::Type{T}, v::Vector{T}) where {T} = Elem(GC.@preserve v @ccall librrjl.rrjl_elem_new_numeric(
    datatype_code(T)::Int32, pointer(v)::Ptr{Cvoid}, length(v)::Csize_t)::Ptr{Cvoid})

"""Pack `v` as a value of type `t`. Conversions are exact (`convert` throws InexactError)."""
function pack(v, t::TypeInfo)
    (t.container != 0 || t.arraytype == 2) && unsupported(t)
    if t.datatype == DT_STRING
        s = String(v)
        return Elem(@ccall librrjl.rrjl_elem_new_string(s::Ptr{UInt8}, sizeof(s)::Csize_t)::Ptr{Cvoid})
    end
    T = numeric_type(t.datatype)
    T === nothing && unsupported(t)
    if t.arraytype == 0
        return new_numeric(T, T[convert(T, v)])
    end
    a = v isa Vector{T} ? v : convert(Vector{T}, collect(v))
    if t.length > 0
        if t.varlength == 0 && length(a) != t.length
            throw(ArgumentError("expected $(t.length) elements, got $(length(a))"))
        elseif length(a) > t.length
            throw(ArgumentError("expected at most $(t.length) elements, got $(length(a))"))
        end
    end
    return new_numeric(T, a)
end

"""Unpack element `e` (or `nothing`) as a value of type `t`."""
function unpack(e, t::TypeInfo)
    t.datatype == DT_VOID && return nothing
    e === nothing && throw(RRError("RobotRaconteur.DataTypeError", "missing value"))
    (t.container != 0 || t.arraytype == 2) && unsupported(t)
    dt = Ref{Int32}(); n = Ref{Csize_t}()
    check(@ccall librrjl.rrjl_elem_info(e::Ptr{Cvoid}, dt::Ptr{Int32}, n::Ptr{Csize_t})::Int32)
    if t.datatype == DT_STRING
        dt[] == DT_STRING || throw(RRError("RobotRaconteur.DataTypeError", "expected a string"))
        buf = Vector{UInt8}(undef, n[])
        check(@ccall librrjl.rrjl_elem_copy_data(e::Ptr{Cvoid}, buf::Ptr{Cvoid}, n[]::Csize_t)::Int32)
        return String(buf)
    end
    T = numeric_type(dt[])
    (T === nothing || dt[] != t.datatype) &&
        throw(RRError("RobotRaconteur.DataTypeError", "expected datatype $(t.datatype), got $(dt[])"))
    a = Vector{T}(undef, n[])
    # One memcpy (D8).
    check(@ccall librrjl.rrjl_elem_copy_data(e::Ptr{Cvoid}, a::Ptr{Cvoid}, (n[] * sizeof(T))::Csize_t)::Int32)
    if t.arraytype == 0
        length(a) == 1 || throw(RRError("RobotRaconteur.DataTypeError", "expected a scalar, got $(length(a)) elements"))
        return a[1]
    end
    return a
end
