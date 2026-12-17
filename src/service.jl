# Services (CLAUDE.md D4): requests are queued, run in Julia tasks, and answered afterwards.
#
# Spike protocol: the service object `impl` is any Julia value. A property get reads
# `getproperty(impl, name)`, a set calls `setproperty!(impl, name, value)`, and a function call
# calls `getproperty(impl, name)(args...)`. A mutable struct whose function members are
# fields holding functions works directly.

mutable struct Service
    ptr::Ptr{Cvoid}
    node::Node
    id::Int64
    impl::Any
end

const REQ_GET = Int32(1)
const REQ_SET = Int32(2)
const REQ_FUNCTION = Int32(3)

"""Serve `impl` as service `name` of object type `objtype` (qualified, e.g. `example.svc.Obj`)."""
function register_service(node::Node, name::AbstractString, objtype::AbstractString, impl)
    d = node.d
    id = new_id(d)
    n = String(name); t = String(objtype)
    s = Service(C_NULL, node, id, impl)
    @lock d.lock d.services[id] = s
    p = @ccall librrjl.rrjl_node_register_service(alive(node)::Ptr{Cvoid}, d.q::Ptr{Cvoid}, n::Cstring,
                                                   sizeof(n)::Csize_t, t::Cstring, sizeof(t)::Csize_t,
                                                   id::Int64)::Ptr{Cvoid}
    if p == C_NULL
        @lock d.lock delete!(d.services, id)
        throw(last_error())
    end
    s.ptr = p
    finalizer(s) do x
        x.ptr == C_NULL || @ccall librrjl.rrjl_service_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
end

function Base.close(s::Service)
    s.ptr == C_NULL && return
    s.node.shut || check(@ccall librrjl.rrjl_service_close(s.ptr::Ptr{Cvoid})::Int32)
    @lock s.node.d.lock delete!(s.node.d.services, s.id)
    @ccall librrjl.rrjl_service_free(s.ptr::Ptr{Cvoid})::Cvoid
    s.ptr = C_NULL
    return
end

function request_type(req::Ptr{Cvoid}, which::Integer)
    t = Ref{TypeInfo}(TypeInfo())
    check(@ccall librrjl.rrjl_request_type(req::Ptr{Cvoid}, Int32(which)::Int32, t::Ptr{TypeInfo})::Int32)
    t[]
end

function reply_error(req::Ptr{Cvoid}, e)
    name, msg = e isa RRError ? (e.name, e.message) : ("RobotRaconteur.ServiceError", sprint(showerror, e))
    @ccall librrjl.rrjl_request_reply_error(req::Ptr{Cvoid}, name::Cstring, sizeof(name)::Csize_t,
                                            msg::Cstring, sizeof(msg)::Csize_t)::Int32
end

# Runs in its own task (see handle_event). Always answers and frees req.
function handle_request(s::Service, req::Ptr{Cvoid}, member::String, args::Vector{Any})
    try
        kind = @ccall librrjl.rrjl_request_kind(req::Ptr{Cvoid})::Int32
        sym = Symbol(member)
        value = nothing
        if kind == REQ_GET
            value = pack(getproperty(s.impl, sym), request_type(req, -1))
        elseif kind == REQ_SET
            setproperty!(s.impl, sym, unpack(args[1], request_type(req, -1)))
        else
            jargs = Any[unpack(args[i], request_type(req, i - 1)) for i in eachindex(args)]
            r = getproperty(s.impl, sym)(jargs...)
            rt = request_type(req, -1)
            value = rt.datatype == DT_VOID ? nothing : pack(r, rt)
        end
        GC.@preserve value begin
            vp = value === nothing ? C_NULL : value.ptr
            check(@ccall librrjl.rrjl_request_reply(req::Ptr{Cvoid}, vp::Ptr{Cvoid})::Int32)
        end
    catch e
        reply_error(req, e)
    finally
        @ccall librrjl.rrjl_request_free(req::Ptr{Cvoid})::Cvoid
    end
    return
end
