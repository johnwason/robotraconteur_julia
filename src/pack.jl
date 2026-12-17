# Packing and unpacking (CLAUDE.md D8, D9): Julia values <-> MessageElement trees, driven by
# the robdef types (TypeDef) and a TypeContext. Wire formats follow the C++, Python and Ruby
# bindings (robotraconteur_ruby/lib/robotraconteur/pack.rb is the closest reference).

# ---- native element handles

"""A native MessageElement handle. Freed by `free!` or, failing that, its finalizer."""
mutable struct Elem
    ptr::Ptr{Cvoid}
    function Elem(p::Ptr{Cvoid})
        e = new(checkptr(p))
        finalizer(free!, e)
    end
end
Base.unsafe_convert(::Type{Ptr{Cvoid}}, e::Elem) = e.ptr

function free!(e::Elem)
    p = e.ptr
    p == C_NULL && return
    e.ptr = C_NULL
    @ccall librrjl.rrjl_elem_free(p::Ptr{Cvoid})::Cvoid
    return
end

struct ElemHeader
    datatype::Int32
    has_number::Int32
    number::Int32
    reserved::Int32
    count::UInt64
    name::Ptr{UInt8}
    name_len::Csize_t
    type_name::Ptr{UInt8}
    type_name_len::Csize_t
end

function header(e::Elem)
    h = Ref{ElemHeader}()
    check(@ccall librrjl.rrjl_elem_header(e.ptr::Ptr{Cvoid}, h::Ptr{ElemHeader})::Int32)
    h[]
end
elem_name(h::ElemHeader) = unsafe_string(h.name, h.name_len)
elem_type_name(h::ElemHeader) = h.type_name == C_NULL ? "" : unsafe_string(h.type_name, h.type_name_len)

datatype_error(msg) = RRError("RobotRaconteur.DataTypeError", msg)
mismatch_error(msg) = RRError("RobotRaconteur.DataTypeMismatchError", msg)
null_error(msg) = RRError("RobotRaconteur.NullValueError", msg)

function setname!(e::Elem, name::AbstractString)
    n = String(name)
    check(@ccall librrjl.rrjl_elem_set_name(e.ptr::Ptr{Cvoid}, n::Ptr{UInt8}, sizeof(n)::Csize_t)::Int32)
    e
end
setname!(e::Elem, number::Integer) =
    (check(@ccall librrjl.rrjl_elem_set_number(e.ptr::Ptr{Cvoid}, Int32(number)::Int32)::Int32); e)

null_elem() = Elem(@ccall librrjl.rrjl_elem_new_null()::Ptr{Cvoid})

function new_numeric(a::Array{T}) where {T}
    code = NUMERIC_CODES[T]
    Elem(GC.@preserve a @ccall librrjl.rrjl_elem_new_numeric(code::Int32, pointer(a)::Ptr{Cvoid},
                                                             length(a)::Csize_t)::Ptr{Cvoid})
end

new_string(s::String) =
    Elem(@ccall librrjl.rrjl_elem_new_string(s::Ptr{UInt8}, sizeof(s)::Csize_t)::Ptr{Cvoid})

"""A nested element of `children`, which are freed (the parent shares them)."""
function new_nested(dt::Int32, type_name::AbstractString, children::Vector{Elem})
    tn = String(type_name)
    ptrs = Ptr{Cvoid}[c.ptr for c in children]
    e = GC.@preserve children ptrs Elem(@ccall librrjl.rrjl_elem_new_nested(
        dt::Int32, tn::Ptr{UInt8}, sizeof(tn)::Csize_t, ptrs::Ptr{Ptr{Cvoid}}, length(ptrs)::Csize_t)::Ptr{Cvoid})
    foreach(free!, children)
    e
end

"""Call f(children::Vector{Elem}) and free the children afterwards."""
function with_children(f, e::Elem, n::Integer)
    ptrs = Vector{Ptr{Cvoid}}(undef, n)
    check(@ccall librrjl.rrjl_elem_children(e.ptr::Ptr{Cvoid}, ptrs::Ptr{Ptr{Cvoid}}, n::Csize_t)::Int32)
    cs = Elem[Elem(p) for p in ptrs]
    try
        f(cs)
    finally
        foreach(free!, cs)
    end
end

function read_data(e::Elem, ::Type{T}, n::Integer) where {T}
    if T === Bool
        b = read_data(e, UInt8, n)
        return Vector{Bool}(b .!= 0x00)
    end
    a = Vector{T}(undef, n)
    check(@ccall librrjl.rrjl_elem_copy_data(e.ptr::Ptr{Cvoid}, a::Ptr{Cvoid}, (n * sizeof(T))::Csize_t)::Int32)
    a
end

read_string(e::Elem, h::ElemHeader) = String(read_data(e, UInt8, h.count))

function children_by_name(cs::Vector{Elem})
    d = Dict{String,Elem}()
    for c in cs
        d[elem_name(header(c))] = c
    end
    d
end
child(d::Dict{String,Elem}, name) =
    get(() -> throw(RRError("RobotRaconteur.MessageElementNotFoundError", "element $name not found")), d, name)

# ---- generic

"""Pack `v` as an element named `name` (a String, or an Integer for a numbered element)."""
pack_elem(name, v, t::TypeDef, ctx::TypeContext) = setname!(pack_value(v, t, ctx), name)

function pack_value(v, t::TypeDef, ctx::TypeContext)
    if t.container != CONTAINER_NONE
        pack_container(v, t, ctx)
    elseif t.datatype == DT_VOID
        null_elem()
    elseif t.datatype == DT_VARVALUE
        pack_varvalue(v, ctx)
    elseif isnumeric_dt(t.datatype)
        pack_numeric(v, t)
    elseif t.datatype == DT_STRING
        v === nothing && throw(null_error("string must not be nothing"))
        (v isa AbstractString || v isa Symbol) || throw(datatype_error("expected a string, got $(typeof(v))"))
        new_string(String(v))
    elseif t.datatype == DT_NAMEDTYPE
        pack_named(v, t, ctx)
    else
        throw(datatype_error("cannot pack type $(type_string(t))"))
    end
end

"""Unpack element `e` (or `nothing`, for a missing one) as a value of type `t`."""
function unpack(e, t::TypeDef, ctx::TypeContext)
    t.datatype == DT_VOID && t.container == CONTAINER_NONE && return nothing
    e === nothing && throw(RRError("RobotRaconteur.MessageElementNotFoundError", "missing value for $(t.name)"))
    h = header(e)
    if t.container != CONTAINER_NONE
        unpack_container(e, h, t, ctx)
    elseif t.datatype == DT_VARVALUE
        unpack_varvalue(e, h, ctx)
    elseif isnumeric_dt(t.datatype)
        unpack_numeric(e, h, t)
    elseif t.datatype == DT_STRING
        h.datatype == DT_VOID && throw(null_error("null string"))
        h.datatype == DT_STRING || throw(mismatch_error("expected a string, got $(datatype_name(h.datatype))"))
        read_string(e, h)
    elseif t.datatype == DT_NAMEDTYPE
        unpack_named(e, h, t, ctx)
    else
        throw(datatype_error("cannot unpack type $(type_string(t))"))
    end
end

# ---- numbers

function check_length(n::Integer, t::TypeDef)
    isempty(t.dims) && return
    c = t.dims[1]
    c == 0 && return
    if t.varlength
        n > c && throw(datatype_error("array $(t.name) too long ($n > $c)"))
    else
        n == c || throw(datatype_error("array $(t.name) must have length $c (got $n)"))
    end
end

function check_dims(dims, t::TypeDef)
    (t.varlength || isempty(t.dims)) && return
    collect(Int, dims) == t.dims ||
        throw(datatype_error("multidimarray $(t.name) must have dimensions $(t.dims) (got $(collect(dims)))"))
end

"""`v` as an Array{T} (exact conversion; scalars become 1-element vectors)."""
function as_array(::Type{T}, v) where {T}
    v === nothing && throw(null_error("numeric value must not be nothing"))
    v isa Array{T} && return v
    v isa AbstractArray && return convert(Array{T}, v)
    v isa Tuple && return T[convert(T, x) for x in v]
    T[convert(T, v)]
end

function pack_numeric(v, t::TypeDef)
    T = NUMERIC_TYPES[t.datatype]
    if t.arraytype == ARRAY_NONE
        v === nothing && throw(null_error("$(t.base) value must not be nothing"))
        if v isa AbstractArray
            length(v) == 1 || throw(datatype_error("expected a scalar $(t.base)"))
            v = first(v)
        end
        return new_numeric(T[convert(T, v)])
    elseif t.arraytype == ARRAY_ARRAY
        a = as_array(T, v)
        check_length(length(a), t)
        return new_numeric(vec(a))
    end
    pack_multidim(as_array(T, v), t)
end

function pack_multidim(a::Array{T}, t::TypeDef) where {T}
    dims = collect(UInt32, size(a))
    isempty(dims) && (dims = UInt32[1])
    check_dims(dims, t)
    new_nested(DT_MULTIDIMARRAY, "", Elem[setname!(new_numeric(dims), "dims"), setname!(new_numeric(vec(a)), "array")])
end

function unpack_numeric(e::Elem, h::ElemHeader, t::TypeDef)
    T = NUMERIC_TYPES[t.datatype]
    t.arraytype == ARRAY_MULTIDIM && return unpack_multidim(e, h, T, t)
    h.datatype == DT_VOID && throw(null_error("null $(t.base) value"))
    h.datatype == t.datatype ||
        throw(mismatch_error("expected $(t.base) for $(t.name), got $(datatype_name(h.datatype))"))
    a = read_data(e, T, h.count)
    if t.arraytype == ARRAY_NONE
        length(a) == 1 || throw(datatype_error("expected a scalar, got $(length(a)) elements"))
        return a[1]
    end
    check_length(length(a), t)
    a
end

function unpack_multidim(e::Elem, h::ElemHeader, T, t::Union{Nothing,TypeDef})
    h.datatype == DT_VOID && throw(null_error("null multidimarray"))
    h.datatype == DT_MULTIDIMARRAY || throw(mismatch_error("expected a multidimarray, got $(datatype_name(h.datatype))"))
    with_children(e, h.count) do cs
        d = children_by_name(cs)
        de = child(d, "dims"); ae = child(d, "array")
        dh = header(de); ah = header(ae)
        dh.datatype == 8 || throw(datatype_error("invalid multidimarray dims"))
        dims = Int.(read_data(de, UInt32, dh.count))
        T === nothing && (T = get(NUMERIC_TYPES, ah.datatype, nothing))
        (T === nothing || NUMERIC_CODES[T] != ah.datatype) && throw(mismatch_error("multidimarray type mismatch"))
        prod(dims; init = 1) == ah.count || throw(datatype_error("multidimarray dims do not match array length"))
        t === nothing || check_dims(dims, t)
        a = read_data(ae, T, ah.count)
        length(dims) == 1 ? a : reshape(a, dims...)
    end
end

# ---- containers

function pack_container(v, t::TypeDef, ctx)
    v === nothing && return null_elem()
    inner = remove_container(t)
    if t.container == CONTAINER_LIST
        (v isa AbstractVector || v isa Tuple) || throw(datatype_error("expected a vector for list $(t.name)"))
        return new_nested(DT_LIST, "", Elem[pack_elem(i - 1, x, inner, ctx) for (i, x) in enumerate(v)])
    elseif t.container == CONTAINER_MAP_INT32
        v isa AbstractDict || throw(datatype_error("expected a Dict for map $(t.name)"))
        return new_nested(DT_VECTOR, "", Elem[pack_elem(Int32(k), x, inner, ctx) for (k, x) in v])
    elseif t.container == CONTAINER_MAP_STRING
        v isa AbstractDict || throw(datatype_error("expected a Dict for map $(t.name)"))
        return new_nested(DT_DICTIONARY, "", Elem[pack_elem(String(k), x, inner, ctx) for (k, x) in v])
    end
    throw(datatype_error("invalid container type in $(type_string(t))"))
end

function unpack_container(e::Elem, h::ElemHeader, t::TypeDef, ctx)
    h.datatype == DT_VOID && return nothing
    inner = remove_container(t)
    if t.container == CONTAINER_LIST
        h.datatype == DT_LIST || throw(mismatch_error("expected a list for $(t.name)"))
        return with_children(e, h.count) do cs
            out = Vector{Any}(undef, length(cs))
            for (i, c) in enumerate(cs)
                ch = header(c)
                (ch.has_number == 1 && ch.number == i - 1) || throw(datatype_error("invalid list format"))
                out[i] = unpack(c, inner, ctx)
            end
            out
        end
    elseif t.container == CONTAINER_MAP_INT32
        h.datatype == DT_VECTOR || throw(mismatch_error("expected a map{int32} for $(t.name)"))
        return with_children(e, h.count) do cs
            out = Dict{Int32,Any}()
            for c in cs
                ch = header(c)
                ch.has_number == 1 || throw(datatype_error("invalid map{int32} key"))
                out[ch.number] = unpack(c, inner, ctx)
            end
            out
        end
    elseif t.container == CONTAINER_MAP_STRING
        h.datatype == DT_DICTIONARY || throw(mismatch_error("expected a map{string} for $(t.name)"))
        return with_children(e, h.count) do cs
            out = Dict{String,Any}()
            for c in cs
                out[elem_name(header(c))] = unpack(c, inner, ctx)
            end
            out
        end
    end
    throw(datatype_error("invalid container type in $(type_string(t))"))
end

# ---- named types

function field_value(v, name::String)
    s = Symbol(name)
    if v isa RRFieldValue
        f = fields(v)
        haskey(f, s) || throw(datatype_error("$(rrtype(v)) value has no field $name"))
        return f[s]
    elseif v isa AbstractDict
        haskey(v, s) && return v[s]
        haskey(v, name) && return v[name]
        throw(datatype_error("missing field $name"))
    end
    getproperty(v, s)
end

function check_rrtype(v, e::EntryDef)
    if (v isa RRFieldValue || v isa RRNamedArray) && rrtype(v) != e.name
        throw(mismatch_error("expected $(e.name), got $(rrtype(v))"))
    end
end

function pack_named(v, t::TypeDef, ctx)
    e = resolve(ctx, t)
    if e.kind == :struct
        t.arraytype == ARRAY_NONE || throw(datatype_error("structure $(e.name) cannot be an array"))
        return pack_structure(v, e, ctx)
    elseif e.kind == :enum
        t.arraytype == ARRAY_NONE || throw(datatype_error("enum $(e.name) cannot be an array"))
        return pack_enum(v, e)
    elseif e.kind == :pod
        return pack_pod_value(v, t, e, ctx)
    elseif e.kind == :namedarray
        return pack_namedarray_value(v, t, e, ctx)
    end
    throw(datatype_error("cannot pack $(e.name) ($(e.kind))"))
end

function unpack_named(el::Elem, h::ElemHeader, t::TypeDef, ctx)
    e = resolve(ctx, t)
    e.kind == :struct && return unpack_structure(el, h, e, ctx)
    e.kind == :enum && return unpack_enum(el, h)
    e.kind == :pod && return unpack_pod_value(el, h, t, e, ctx)
    e.kind == :namedarray && return unpack_namedarray_value(el, h, t, e, ctx)
    throw(datatype_error("cannot unpack $(e.name) ($(e.kind))"))
end

function pack_enum(v, e::EntryDef)
    v === nothing && throw(null_error("enum value must not be nothing"))
    x = if v isa Symbol || v isa AbstractString
        i = findfirst(p -> p.first == String(v), e.enum_values)
        i === nothing && throw(RRError("RobotRaconteur.InvalidArgument", "unknown $(e.name) value $v"))
        e.enum_values[i].second
    else
        convert(Int32, v)
    end
    new_numeric(Int32[x])
end

function unpack_enum(el::Elem, h::ElemHeader)
    h.datatype == DT_VOID && throw(null_error("null enum value"))
    h.datatype == 7 || throw(mismatch_error("expected an enum (int32) value"))
    a = read_data(el, Int32, h.count)
    length(a) == 1 || throw(datatype_error("expected a scalar enum"))
    a[1]
end

# -- structures

function pack_structure(v, e::EntryDef, ctx)
    v === nothing && return null_elem()
    check_rrtype(v, e)
    new_nested(DT_STRUCTURE, e.name, Elem[pack_elem(f.name, field_value(v, f.name), f, ctx) for f in e.fields])
end

function unpack_structure(el::Elem, h::ElemHeader, e::EntryDef, ctx)
    h.datatype == DT_VOID && return nothing
    h.datatype == DT_STRUCTURE || throw(mismatch_error("expected structure $(e.name), got $(datatype_name(h.datatype))"))
    elem_type_name(h) == e.name || throw(mismatch_error("expected $(e.name), got $(elem_type_name(h))"))
    with_children(el, h.count) do cs
        d = children_by_name(cs)
        RRStructure(e.name, Dict{Symbol,Any}(Symbol(f.name) => unpack(child(d, f.name), f, ctx) for f in e.fields))
    end
end

# -- pods

function pack_pod_value(v, t::TypeDef, e::EntryDef, ctx)
    v === nothing && throw(null_error("pod value must not be nothing"))
    if t.arraytype == ARRAY_NONE
        return new_nested(DT_POD_ARRAY, e.name, Elem[pack_pod(0, v, e, ctx)])
    elseif t.arraytype == ARRAY_ARRAY
        a = v isa AbstractVector ? v : [v]
        check_length(length(a), t)
        return pack_pod_array(a, e, ctx)
    end
    v isa AbstractArray || throw(datatype_error("expected an array of $(e.name)"))
    dims = collect(UInt32, size(v))
    check_dims(dims, t)
    new_nested(DT_POD_MULTIDIMARRAY, e.name,
               Elem[setname!(new_numeric(dims), "dims"), setname!(pack_pod_array(vec(v), e, ctx), "array")])
end

pack_pod_array(a, e::EntryDef, ctx) =
    new_nested(DT_POD_ARRAY, e.name, Elem[pack_pod(i - 1, x, e, ctx) for (i, x) in enumerate(a)])

function pack_pod(index::Integer, v, e::EntryDef, ctx)
    check_rrtype(v, e)
    setname!(new_nested(DT_POD, "", Elem[pack_pod_field(f, field_value(v, f.name), ctx) for f in e.fields]), index)
end

# Element count check of an array field of a pod (fixed multidim fields are flat arrays).
function check_pod_field_count(n::Integer, f::TypeDef)
    f.arraytype == ARRAY_MULTIDIM || return check_length(n, f)
    n == element_count(f) || throw(datatype_error("pod field $(f.name) must have $(element_count(f)) elements (got $n)"))
end

function pack_pod_field(f::TypeDef, v, ctx)
    if isnumeric_dt(f.datatype)
        if f.arraytype == ARRAY_MULTIDIM
            a = as_array(NUMERIC_TYPES[f.datatype], v)
            collect(Int, size(a)) == f.dims || throw(datatype_error("pod field $(f.name) must have dimensions $(f.dims)"))
            return setname!(new_numeric(vec(a)), f.name)
        end
        return pack_elem(f.name, v, f, ctx)
    end
    f.datatype == DT_NAMEDTYPE || throw(datatype_error("invalid pod field type $(type_string(f))"))
    e = resolve(ctx, f)
    if e.kind == :pod
        v === nothing && throw(null_error("pod field $(f.name) must not be nothing"))
        a = f.arraytype == ARRAY_NONE ? [v] : vec(v)
        f.arraytype == ARRAY_NONE || check_pod_field_count(length(a), f)
        return setname!(pack_pod_array(a, e, ctx), f.name)
    elseif e.kind == :namedarray
        f.arraytype == ARRAY_MULTIDIM || return setname!(pack_namedarray_value(v, f, e, ctx), f.name)
        v === nothing && throw(null_error("pod field $(f.name) must not be nothing"))
        data = namedarray_data(vec(v), e, ctx)
        check_pod_field_count(length(data) ÷ e.na_count, f)
        return setname!(namedarray_array_elem(data, e), f.name)
    elseif e.kind == :enum
        return setname!(pack_enum(v, e), f.name)
    end
    throw(datatype_error("invalid pod field type $(type_string(f))"))
end

function unpack_pod_value(el::Elem, h::ElemHeader, t::TypeDef, e::EntryDef, ctx)
    if t.arraytype == ARRAY_NONE
        a = unpack_pod_array(el, h, e, ctx)
        length(a) == 1 || throw(datatype_error("pod scalar must have length one"))
        return a[1]
    elseif t.arraytype == ARRAY_ARRAY
        a = unpack_pod_array(el, h, e, ctx)
        check_length(length(a), t)
        return a
    end
    r = unpack_pod_multidim(el, h, e, ctx)
    check_dims(size(r), t)
    r
end

function unpack_pod_array(el::Elem, h::ElemHeader, e::EntryDef, ctx)
    h.datatype == DT_VOID && throw(null_error("null pod array"))
    h.datatype == DT_POD_ARRAY || throw(mismatch_error("expected a pod array of $(e.name), got $(datatype_name(h.datatype))"))
    elem_type_name(h) == e.name || throw(mismatch_error("expected $(e.name), got $(elem_type_name(h))"))
    with_children(el, h.count) do cs
        out = Vector{RRPod}(undef, length(cs))
        for (i, c) in enumerate(cs)
            ch = header(c)
            (ch.has_number == 1 && ch.number == i - 1) || throw(datatype_error("invalid pod array format"))
            ch.datatype == DT_POD || throw(datatype_error("invalid pod array element"))
            out[i] = with_children(c, ch.count) do fs
                d = children_by_name(fs)
                RRPod(e.name, Dict{Symbol,Any}(Symbol(f.name) => unpack_pod_field(f, child(d, f.name), ctx)
                                               for f in e.fields))
            end
        end
        out
    end
end

function unpack_pod_multidim(el::Elem, h::ElemHeader, e::EntryDef, ctx)
    h.datatype == DT_VOID && throw(null_error("null pod multidimarray"))
    h.datatype == DT_POD_MULTIDIMARRAY || throw(mismatch_error("expected a pod multidimarray of $(e.name)"))
    elem_type_name(h) == e.name || throw(mismatch_error("expected $(e.name), got $(elem_type_name(h))"))
    with_children(el, h.count) do cs
        d = children_by_name(cs)
        de = child(d, "dims")
        dims = Int.(read_data(de, UInt32, header(de).count))
        ae = child(d, "array")
        a = unpack_pod_array(ae, header(ae), e, ctx)
        prod(dims; init = 1) == length(a) || throw(datatype_error("pod multidimarray dims do not match array length"))
        reshape(a, dims...)
    end
end

function unpack_pod_field(f::TypeDef, el::Elem, ctx)
    h = header(el)
    if isnumeric_dt(f.datatype)
        if f.arraytype == ARRAY_MULTIDIM
            h.datatype == f.datatype || throw(mismatch_error("pod field $(f.name) type mismatch"))
            h.count == element_count(f) || throw(datatype_error("pod field $(f.name) has the wrong size"))
            return reshape(read_data(el, NUMERIC_TYPES[f.datatype], h.count), f.dims...)
        end
        return unpack_numeric(el, h, f)
    end
    e = resolve(ctx, f)
    if e.kind == :pod
        a = unpack_pod_array(el, h, e, ctx)
        if f.arraytype == ARRAY_NONE
            length(a) == 1 || throw(datatype_error("pod field $(f.name) must have length one"))
            return a[1]
        end
        check_pod_field_count(length(a), f)
        return f.arraytype == ARRAY_MULTIDIM ? reshape(a, f.dims...) : a
    elseif e.kind == :namedarray
        f.arraytype == ARRAY_MULTIDIM || return unpack_namedarray_value(el, h, f, e, ctx)
        a = namedarray_split(unpack_namedarray_data(el, h, e, ctx), e)
        check_pod_field_count(length(a), f)
        return reshape(a, f.dims...)
    elseif e.kind == :enum
        return unpack_enum(el, h)
    end
    throw(datatype_error("invalid pod field type $(type_string(f))"))
end

# -- namedarrays

"""The field layout of namedarray `e` (registered for RRNamedArray property access)."""
function namedarray_layout(e::EntryDef, ctx)
    e.layout === nothing || return e.layout
    layout = Dict{Symbol,NAField}()
    off = 0
    for f in e.fields
        if isnumeric_dt(f.datatype)
            n = f.arraytype == ARRAY_NONE ? 1 : element_count(f)
            shape = f.arraytype == ARRAY_NONE ? nothing : copy(f.dims)
            layout[Symbol(f.name)] = NAField(off, n, shape, nothing, 1)
        else
            sub = resolve(ctx, f)
            sub.kind == :namedarray || throw(datatype_error("invalid namedarray field $(f.name)"))
            namedarray_layout(sub, ctx)
            k = f.arraytype == ARRAY_NONE ? 1 : element_count(f)
            n = k * sub.na_count
            layout[Symbol(f.name)] = NAField(off, n, f.arraytype == ARRAY_NONE ? nothing : copy(f.dims), sub.name,
                                             sub.na_count)
        end
        off += layout[Symbol(f.name)].count
    end
    off == e.na_count || throw(datatype_error("namedarray $(e.name) layout has $off elements, expected $(e.na_count)"))
    e.layout = layout
    @lock NAMEDARRAY_LAYOUTS_LOCK NAMEDARRAY_LAYOUTS[e.name] = layout
    layout
end

"""The flat data of one namedarray value `v` (RRNamedArray, numeric vector, or fields by name)."""
function namedarray_value_data(v, e::EntryDef, ctx)
    T = NUMERIC_TYPES[e.na_type]
    v === nothing && throw(null_error("namedarray value must not be nothing"))
    if v isa RRNamedArray
        check_rrtype(v, e)
        d = getfield(v, :data)
    elseif v isa AbstractVector{<:Number}
        d = v
    elseif v isa NamedTuple || v isa AbstractDict
        namedarray_layout(e, ctx)
        x = RRNamedArray(e.name, zeros(T, e.na_count))
        for (k, val) in pairs(v)
            setproperty!(x, Symbol(k), val)
        end
        d = getfield(x, :data)
    else
        throw(datatype_error("expected a $(e.name) namedarray, got $(typeof(v))"))
    end
    length(d) == e.na_count || throw(datatype_error("namedarray $(e.name) needs $(e.na_count) elements, got $(length(d))"))
    convert(Vector{T}, d)
end

namedarray_data(vs::AbstractVector, e::EntryDef, ctx) =
    reduce(vcat, (namedarray_value_data(v, e, ctx) for v in vs); init = NUMERIC_TYPES[e.na_type][])

namedarray_array_elem(data::Vector, e::EntryDef) =
    new_nested(DT_NAMEDARRAY_ARRAY, e.name, Elem[setname!(new_numeric(data), "array")])

function pack_namedarray_value(v, t::TypeDef, e::EntryDef, ctx)
    v === nothing && throw(null_error("namedarray value must not be nothing"))
    if t.arraytype == ARRAY_NONE
        return namedarray_array_elem(namedarray_value_data(v, e, ctx), e)
    elseif t.arraytype == ARRAY_ARRAY
        a = v isa RRNamedArray ? [v] : v
        check_length(length(a), t)
        return namedarray_array_elem(namedarray_data(a, e, ctx), e)
    end
    v isa AbstractArray || throw(datatype_error("expected an array of $(e.name)"))
    dims = collect(UInt32, size(v))
    check_dims(dims, t)
    new_nested(DT_NAMEDARRAY_MULTIDIMARRAY, e.name,
               Elem[setname!(new_numeric(dims), "dims"),
                    setname!(namedarray_array_elem(namedarray_data(vec(v), e, ctx), e), "array")])
end

function unpack_namedarray_data(el::Elem, h::ElemHeader, e::EntryDef, ctx)
    namedarray_layout(e, ctx)
    h.datatype == DT_VOID && throw(null_error("null namedarray array"))
    h.datatype == DT_NAMEDARRAY_ARRAY || throw(mismatch_error("expected a namedarray array of $(e.name), got $(datatype_name(h.datatype))"))
    elem_type_name(h) == e.name || throw(mismatch_error("expected $(e.name), got $(elem_type_name(h))"))
    with_children(el, h.count) do cs
        ae = child(children_by_name(cs), "array")
        ah = header(ae)
        ah.datatype == e.na_type || throw(mismatch_error("namedarray element type mismatch"))
        ah.count % e.na_count == 0 || throw(datatype_error("invalid namedarray length"))
        read_data(ae, NUMERIC_TYPES[e.na_type], ah.count)
    end
end

namedarray_split(data::Vector{T}, e::EntryDef) where {T} =
    RRNamedArray{T}[RRNamedArray(e.name, data[(i-1)*e.na_count+1:i*e.na_count]) for i in 1:length(data)÷e.na_count]

function unpack_namedarray_value(el::Elem, h::ElemHeader, t::TypeDef, e::EntryDef, ctx)
    if t.arraytype == ARRAY_NONE
        data = unpack_namedarray_data(el, h, e, ctx)
        length(data) == e.na_count || throw(datatype_error("namedarray scalar must have length one"))
        return RRNamedArray(e.name, data)
    elseif t.arraytype == ARRAY_ARRAY
        a = namedarray_split(unpack_namedarray_data(el, h, e, ctx), e)
        check_length(length(a), t)
        return a
    end
    r = unpack_namedarray_multidim(el, h, e, ctx)
    check_dims(size(r), t)
    r
end

function unpack_namedarray_multidim(el::Elem, h::ElemHeader, e::EntryDef, ctx)
    h.datatype == DT_VOID && throw(null_error("null namedarray multidimarray"))
    h.datatype == DT_NAMEDARRAY_MULTIDIMARRAY || throw(mismatch_error("expected a namedarray multidimarray of $(e.name)"))
    elem_type_name(h) == e.name || throw(mismatch_error("expected $(e.name), got $(elem_type_name(h))"))
    with_children(el, h.count) do cs
        d = children_by_name(cs)
        de = child(d, "dims")
        dims = Int.(read_data(de, UInt32, header(de).count))
        ae = child(d, "array")
        a = namedarray_split(unpack_namedarray_data(ae, header(ae), e, ctx), e)
        prod(dims; init = 1) == length(a) || throw(datatype_error("namedarray multidimarray dims do not match array length"))
        reshape(a, dims...)
    end
end

# ---- varvalue

function pack_varvalue(v, ctx)
    v === nothing && return null_elem()
    if v isa VarValue
        v.data === nothing && return null_elem()
        return pack_value(v.data, parse_type(v.datatype), ctx)
    end
    pack_value(v, parse_type(infer_varvalue_type(v)), ctx)
end

numeric_name(::Type{T}) where {T} = datatype_name(NUMERIC_CODES[T])

"""The robdef type string of a Julia value packed as varvalue (use VarValue to choose another)."""
function infer_varvalue_type(v)
    v isa AbstractString && return "string"
    v isa Symbol && return "string"
    if v isa Number
        haskey(NUMERIC_CODES, typeof(v)) || throw(datatype_error("cannot pack $(typeof(v)) as varvalue"))
        return numeric_name(typeof(v)) * "[]"
    end
    v isa RRStructure && return rrtype(v)
    v isa RRPod && return rrtype(v) * "[]"
    v isa RRNamedArray && return rrtype(v) * "[]"
    if v isa AbstractArray
        T = eltype(v)
        md = ndims(v) > 1
        if haskey(NUMERIC_CODES, T)
            return numeric_name(T) * (md ? "[*]" : "[]")
        elseif !isempty(v) && all(x -> x isa RRPod, v)
            return rrtype(first(v)) * (md ? "[*]" : "[]")
        elseif !isempty(v) && all(x -> x isa RRNamedArray, v)
            return rrtype(first(v)) * (md ? "[*]" : "[]")
        elseif v isa AbstractVector
            return "varvalue{list}"
        end
    end
    v isa Tuple && return "varvalue{list}"
    if v isa AbstractDict
        return (!isempty(v) && all(k -> k isa Integer, keys(v))) ? "varvalue{int32}" : "varvalue{string}"
    end
    throw(datatype_error("cannot pack $(typeof(v)) as varvalue; wrap it in VarValue(data, type)"))
end

const VARVALUE_LIST = parse_type("varvalue{list}")
const VARVALUE_MAP_INT32 = parse_type("varvalue{int32}")
const VARVALUE_MAP_STRING = parse_type("varvalue{string}")

"""Unpack a varvalue element as a VarValue (nothing for a null element)."""
function unpack_varvalue(e::Elem, h::ElemHeader, ctx)
    dt = h.datatype
    dt == DT_VOID && return nothing
    if isnumeric_dt(dt)
        T = NUMERIC_TYPES[dt]
        return VarValue(read_data(e, T, h.count), numeric_name(T) * "[]")
    elseif dt == DT_STRING
        return VarValue(read_string(e, h), "string")
    elseif dt == DT_MULTIDIMARRAY
        a = unpack_multidim(e, h, nothing, nothing)
        return VarValue(a, numeric_name(eltype(a)) * "[*]")
    elseif dt == DT_STRUCTURE
        en = resolve(ctx, elem_type_name(h))
        return VarValue(unpack_structure(e, h, en, ctx), en.name)
    elseif dt == DT_POD_ARRAY
        en = resolve(ctx, elem_type_name(h))
        return VarValue(unpack_pod_array(e, h, en, ctx), en.name * "[]")
    elseif dt == DT_POD_MULTIDIMARRAY
        en = resolve(ctx, elem_type_name(h))
        return VarValue(unpack_pod_multidim(e, h, en, ctx), en.name * "[*]")
    elseif dt == DT_NAMEDARRAY_ARRAY
        en = resolve(ctx, elem_type_name(h))
        return VarValue(namedarray_split(unpack_namedarray_data(e, h, en, ctx), en), en.name * "[]")
    elseif dt == DT_NAMEDARRAY_MULTIDIMARRAY
        en = resolve(ctx, elem_type_name(h))
        return VarValue(unpack_namedarray_multidim(e, h, en, ctx), en.name * "[*]")
    elseif dt == DT_LIST
        return VarValue(unpack_container(e, h, VARVALUE_LIST, ctx), "varvalue{list}")
    elseif dt == DT_VECTOR
        return VarValue(unpack_container(e, h, VARVALUE_MAP_INT32, ctx), "varvalue{int32}")
    elseif dt == DT_DICTIONARY
        return VarValue(unpack_container(e, h, VARVALUE_MAP_STRING, ctx), "varvalue{string}")
    end
    throw(datatype_error("invalid varvalue data type $(datatype_name(dt))"))
end

# Error parameters are plain varvalues (no named types), packed and unpacked without a node.
const PLAIN_TYPES = TypeContext(name -> throw(RRError("RobotRaconteur.ServiceNotFound",
                                                       "error parameters cannot use named types ($name)")))
const VARVALUE_TYPE = Ref{Any}(nothing)
function varvalue_type()
    t = VARVALUE_TYPE[]
    t === nothing || return t
    VARVALUE_TYPE[] = parse_type("varvalue")
end

function error_param(p::Ptr{Cvoid})
    e = Elem(p)
    try
        unpack(e, varvalue_type(), PLAIN_TYPES)
    catch
        nothing
    end
end
pack_error_param(v) = pack_value(v, varvalue_type(), PLAIN_TYPES)
