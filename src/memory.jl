# Memories: numeric element types (with complex and Bool), pods and namedarrays. A client
# memory reads and writes through the service on each access; a service memory is a native
# buffer the core serves without Julia. Positions are 1-based, as Julia's; reads and writes copy.
# A pod or namedarray memory is a Memory{Any}: reads return a Vector (or Array) of RRPod or
# RRNamedArray, packed and unpacked with the memory's type.

mutable struct Memory{T}
    ptr::Ptr{Cvoid}
    node::Node
    multidim::Bool
    vtype::Any   # pod and namedarray memories: the memory's T[] or T[*] type and its TypeContext
end

function Memory(p::Ptr{Cvoid}, node::Node, vtype = nothing)
    dt = Ref{Int32}(0); md = Ref{Int32}(0)
    @ccall librrjl.rrjl_memory_info(p::Ptr{Cvoid}, dt::Ptr{Int32}, md::Ptr{Int32})::Cvoid
    T = get(NUMERIC_TYPES, dt[], Any)
    m = Memory{T}(p, node, md[] != 0, T === Any ? vtype : nothing)
    finalizer(m) do x
        x.ptr == C_NULL || @ccall librrjl.rrjl_memory_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
end

Base.eltype(::Memory{T}) where {T} = T

function live(m::Memory)
    m.ptr == C_NULL && throw(RRError("RobotRaconteur.InvalidOperation", "the memory was released"))
    alive(m.node)
    m.ptr
end

"""The client of memory `name`. Each access is one request to the service."""
function get_memory(c::Client, name::AbstractString)
    n = String(name)
    mm = member(c, n, :memory)
    Memory(checkptr(@ccall librrjl.rrjl_client_memory(live(c)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t)::Ptr{Cvoid}),
           c.node, (mm.type, c.types))
end

"""
    set_memory(obj, name, initial::AbstractArray) -> Memory

Serve memory `name` of a service object, holding a copy of `initial` (a vector for an array
memory, an array of any rank for a multidimarray memory). The core serves it without Julia.
"""
function set_memory(o::Union{Service,ServiceObject}, name::AbstractString, initial::AbstractArray)
    o = root_object(o)
    n = String(name)
    m = smember(o, n, :memory)
    T = get(NUMERIC_TYPES, m.type.datatype, Any)
    multidim = m.type.arraytype == ARRAY_MULTIDIM
    !multidim && ndims(initial) != 1 && throw(ArgumentError("memory '$n' is an array memory: pass a vector"))
    if T === Any
        # a pod or namedarray memory: initial is a Vector (or Array) of its values
        e = pack_value(initial, m.type, o.node.types)
        dims = UInt64[size(initial)...]
    else
        data = Array{T}(initial)
        e = new_numeric(vec(data))
        dims = UInt64[size(data)...]
    end
    p = GC.@preserve e dims @ccall librrjl.rrjl_object_memory(
        alive(o.node)::Ptr{Cvoid}, live(o)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t, e.ptr::Ptr{Cvoid},
        dims::Ptr{UInt64}, Int32(length(dims))::Int32)::Ptr{Cvoid}
    Memory(checkptr(p), o.node, (m.type, o.node.types))
end

"""The memory's dimensions (`(length,)` for an array memory)."""
function Base.size(m::Memory)
    res = run_op(m.node) do id
        @ccall librrjl.rrjl_memory_dims_async(live(m)::Ptr{Cvoid}, m.node.d.q::Ptr{Cvoid}, id::Int64)::Int32
    end
    e = res.elems[1]
    Tuple(Int.(read_data(e, UInt64, header(e).count)))
end

Base.length(m::Memory) = prod(size(m))
Base.ndims(m::Memory) = length(size(m))

"""
    read_memory(m, start, count) -> Array

Read `count` elements from 1-based `start`. For a multidimarray memory, `start` and `count`
have one entry per dimension, and the result has shape `count`.
"""
function read_memory(m::Memory{T}, start, count) where {T}
    s = Int[start...]; c = Int[count...]
    length(s) == length(c) || throw(ArgumentError("start and count differ in rank"))
    any(<(1), s) && throw(ArgumentError("positions are 1-based"))
    any(<(0), c) && throw(ArgumentError("counts must be >= 0"))
    pos = UInt64.(s .- 1); cnt = UInt64.(c)
    res = run_op(m.node) do id
        GC.@preserve pos cnt @ccall librrjl.rrjl_memory_read_async(
            live(m)::Ptr{Cvoid}, m.node.d.q::Ptr{Cvoid}, pos::Ptr{UInt64}, cnt::Ptr{UInt64}, Int32(length(pos))::Int32,
            id::Int64)::Int32
    end
    T === Any && return unpack(res.elems[1], m.vtype[1], m.vtype[2])
    data = read_data(res.elems[1], T, prod(c))
    m.multidim ? reshape(data, c...) : data
end

"""
    write_memory(m, start, data)

Write `data` at 1-based `start` (one entry per dimension for a multidimarray memory, where
`data`'s shape gives the counts).
"""
function write_memory(m::Memory{T}, start, data::AbstractArray) where {T}
    s = Int[start...]
    c = m.multidim ? collect(Int, size(data)) : [length(data)]
    length(s) == length(c) || throw(ArgumentError("start and data differ in rank"))
    any(<(1), s) && throw(ArgumentError("positions are 1-based"))
    e = T === Any ? pack_value(data, m.vtype[1], m.vtype[2]) : new_numeric(vec(Array{T}(data)))
    pos = UInt64.(s .- 1); cnt = UInt64.(c)
    run_op(m.node) do id
        GC.@preserve e pos cnt @ccall librrjl.rrjl_memory_write_async(
            live(m)::Ptr{Cvoid}, m.node.d.q::Ptr{Cvoid}, pos::Ptr{UInt64}, e.ptr::Ptr{Cvoid}, cnt::Ptr{UInt64},
            Int32(length(pos))::Int32, id::Int64)::Int32
    end
    return
end

# Ranges as sugar: m[2:4], m[1:2, 3:3] = data.
ranges(ix) = map(i -> i isa Integer ? (i:i) : i, ix)

function Base.getindex(m::Memory, ix::Union{Integer,AbstractUnitRange}...)
    rs = ranges(ix)
    r = read_memory(m, first.(rs), length.(rs))
    all(i -> i isa Integer, ix) ? r[1] : r
end

function Base.setindex!(m::Memory, v, ix::Union{Integer,AbstractUnitRange}...)
    rs = ranges(ix)
    data = v isa AbstractArray ? v : fill(v, length.(rs)...)
    m.multidim || (data = vec(data))
    write_memory(m, first.(rs), data)
    v
end

function Base.close(m::Memory)
    m.ptr == C_NULL && return
    @ccall librrjl.rrjl_memory_free(m.ptr::Ptr{Cvoid})::Cvoid
    m.ptr = C_NULL
    return
end
