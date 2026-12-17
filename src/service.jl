# Services (CLAUDE.md D4): requests are queued, run in Julia tasks, and answered afterwards.
#
# Protocol: the service object `impl` is any Julia value. A property get reads
# `getproperty(impl, name)`, a set calls `setproperty!(impl, name, value)`, and a function call
# calls `getproperty(impl, name)(args...)`. A mutable struct whose function members are
# fields holding functions works directly.
#
# Objrefs come from a native registry (D5): `set_objref` serves a child object under a parent.
# Events, wires, pipes and callbacks to clients are sent through the ServiceObject.

"""A host object served by a node: the root of a service or an objref child."""
mutable struct ServiceObject
    ptr::Ptr{Cvoid}
    node::Node
    id::Int64
    impl::Any
    objtype::EntryDef
    children::Dict{Tuple{String,String},ServiceObject}
    streams::Dict{String,Any}     # wire and pipe members, by name
end

mutable struct Service
    ptr::Ptr{Cvoid}
    node::Node
    name::String
    root::ServiceObject
end

function Base.getproperty(s::Service, f::Symbol)
    f === :impl && return getfield(s, :root).impl
    f === :objtype && return getfield(s, :root).objtype
    getfield(s, f)
end

const REQ_GET = Int32(1)
const REQ_SET = Int32(2)
const REQ_FUNCTION = Int32(3)
const REQ_CALLBACK = Int32(4)

"""
    ServiceObject(node, objtype, impl)

A host object of `objtype` (qualified) that is not yet served. Serve it with `register_service`
or under a parent with `set_objref`. With `monitor_lockable`, clients may monitor-lock it
(`monitor_enter`); the lock is native.
"""
function ServiceObject(node::Node, objtype::AbstractString, impl; monitor_lockable::Bool = false)
    d = node.d
    t = String(objtype)
    def = resolve(node.types, t)
    def.kind == :object || throw(ArgumentError("$t is not an object type"))
    id = new_id(d)
    p = checkptr(@ccall librrjl.rrjl_object_new(alive(node)::Ptr{Cvoid}, d.q::Ptr{Cvoid}, t::Cstring,
                                                 sizeof(t)::Csize_t, id::Int64,
                                                 Int32(monitor_lockable)::Int32)::Ptr{Cvoid})
    o = ServiceObject(p, node, id, impl, def, Dict{Tuple{String,String},ServiceObject}(), Dict{String,Any}())
    @lock d.lock d.services[id] = o
    finalizer(o) do x
        x.ptr == C_NULL || @ccall librrjl.rrjl_object_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
end

function live(o::ServiceObject)
    o.ptr == C_NULL && throw(RRError("RobotRaconteur.InvalidOperation", "the service object was released"))
    alive(o.node)
    o.ptr
end

function smember(o::ServiceObject, name::String, kind::Symbol)
    m = get(o.objtype.members, name, nothing)
    m === nothing && throw(RRError("RobotRaconteur.MemberNotFound", "member '$name' not found in $(o.objtype.name)"))
    m.kind == kind || throw(RRError("RobotRaconteur.MemberNotFound", "member '$name' of $(o.objtype.name) is not a $kind"))
    m
end

"""
    SecurityPolicy(passwords; policies=Dict("requirevaliduser" => "true"))

Authentication for a service: `passwords` is the text of a password file in the core's
`PasswordFileUserAuthenticator` format (`user md5hash role,role` per line).
"""
mutable struct SecurityPolicy
    ptr::Ptr{Cvoid}
    function SecurityPolicy(passwords::AbstractString;
                            policies = Dict("requirevaliduser" => "true", "allowobjectlock" => "true"))
        pw = String(passwords)
        ks = String[String(k) for k in keys(policies)]
        vs = String[String(policies[k]) for k in keys(policies)]
        kp = Ptr{UInt8}[pointer(k) for k in ks]; kl = Csize_t[sizeof(k) for k in ks]
        vp = Ptr{UInt8}[pointer(v) for v in vs]; vl = Csize_t[sizeof(v) for v in vs]
        p = GC.@preserve ks vs kp vp @ccall librrjl.rrjl_security_new(
            pw::Cstring, sizeof(pw)::Csize_t, kp::Ptr{Ptr{UInt8}}, kl::Ptr{Csize_t}, vp::Ptr{Ptr{UInt8}},
            vl::Ptr{Csize_t}, Int32(length(ks))::Int32)::Ptr{Cvoid}
        s = new(checkptr(p))
        finalizer(x -> @ccall(librrjl.rrjl_security_free(x.ptr::Ptr{Cvoid})::Cvoid), s)
    end
end

"""
    register_service(node, name, objtype, impl; security=nothing)
    register_service(node, name, root::ServiceObject; security=nothing)

Serve `impl` (or a ServiceObject) as service `name`, with root object type `objtype`.
`security` is a `SecurityPolicy`.
"""
function register_service(node::Node, name::AbstractString, objtype::AbstractString, impl; security = nothing)
    register_service(node, name, ServiceObject(node, objtype, impl); security = security)
end

function register_service(node::Node, name::AbstractString, root::ServiceObject;
                          security::Union{Nothing,SecurityPolicy} = nothing)
    n = String(name)
    sp = security === nothing ? C_NULL : security.ptr
    p = GC.@preserve security @ccall librrjl.rrjl_node_register_service_secure(
        alive(node)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t, live(root)::Ptr{Cvoid}, sp::Ptr{Cvoid})::Ptr{Cvoid}
    p == C_NULL && throw(last_error())
    s = Service(p, node, n, root)
    finalizer(s) do x
        x.ptr == C_NULL || @ccall librrjl.rrjl_service_free(x.ptr::Ptr{Cvoid})::Cvoid
    end
end

function forget(o::ServiceObject)
    @lock o.node.d.lock delete!(o.node.d.services, o.id)
    for c in values(o.children)
        forget(c)
    end
end

function Base.close(s::Service)
    s.ptr == C_NULL && return
    s.node.shut || check(@ccall librrjl.rrjl_service_close(s.ptr::Ptr{Cvoid})::Int32)
    forget(s.root)
    @ccall librrjl.rrjl_service_free(s.ptr::Ptr{Cvoid})::Cvoid
    s.ptr = C_NULL
    return
end

"""
    set_objref(parent, name, child; index=nothing) -> ServiceObject

Serve `child` (an impl or a ServiceObject) as objref `name` (with `index`, for an indexed
objref) of `parent`. The child's type is the objref's declared type unless `child` is a
ServiceObject (a `varobject` objref takes any). `child === nothing` removes it.
"""
function set_objref(parent::Union{Service,ServiceObject}, name::AbstractString, child; index = nothing)
    parent isa Service && (parent = parent.root)
    n = String(name)
    m = smember(parent, n, :objref)
    ix = index === nothing ? "" : string(index)
    obj = if child === nothing || child isa ServiceObject
        child
    else
        t = objref_type(m)
        t == "varobject" && throw(ArgumentError("objref $n is a varobject: pass a ServiceObject"))
        ServiceObject(parent.node, t, child)
    end
    cp = obj === nothing ? C_NULL : live(obj)
    check(@ccall librrjl.rrjl_object_set_child(live(parent)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t,
                                               ix::Cstring, sizeof(ix)::Csize_t, cp::Ptr{Cvoid})::Int32)
    old = get(parent.children, (n, ix), nothing)
    old === nothing || old === obj || forget(old)
    if obj === nothing
        delete!(parent.children, (n, ix))
    else
        parent.children[(n, ix)] = obj
    end
    return obj
end

"""The object type of an objref member, without its index suffix."""
objref_type(m::MemberDef) = replace(m.objtype, r"(\[\]|\{[a-z0-9]+\})$" => "")

root_object(o::Union{Service,ServiceObject}) = o isa Service ? o.root : o

function pack_args(name, params::Vector{TypeDef}, args, ctx)
    np = length(params)
    length(args) == np || throw(ArgumentError("$name takes $np arguments, got $(length(args))"))
    Elem[pack_value(args[i], params[i], ctx) for i in 1:np]
end

"""Send event `name` with `args` to every client of the object."""
function send_event(o::Union{Service,ServiceObject}, name::AbstractString, args...)
    o = root_object(o)
    n = String(name)
    m = smember(o, n, :event)
    elems = pack_args(n, m.params, args, o.node.types)
    ptrs = Ptr{Cvoid}[e.ptr for e in elems]
    GC.@preserve elems ptrs check(@ccall librrjl.rrjl_object_send_event(
        live(o)::Ptr{Cvoid}, n::Cstring, sizeof(n)::Csize_t, ptrs::Ptr{Ptr{Cvoid}}, Int32(length(ptrs))::Int32)::Int32)
    return
end

"""
The client endpoint of the request being handled by the current task (0 outside a request).
Pass it to `call_callback` to call back the client that made the request.
"""
current_endpoint() = get(task_local_storage(), :rrjl_endpoint, UInt32(0))::UInt32

"""The authenticated user of the request being handled by the current task, or `""`."""
current_user() = get(task_local_storage(), :rrjl_user, "")::String

"""
    call_callback(obj, name, args...; endpoint=current_endpoint())

Call callback `name` on the client at `endpoint`; returns its result.
"""
function call_callback(o::Union{Service,ServiceObject}, name::AbstractString, args...; endpoint = current_endpoint())
    o = root_object(o)
    endpoint == 0 && throw(ArgumentError("no client endpoint: call inside a request, or pass endpoint"))
    n = String(name)
    m = smember(o, n, :callback)
    ctx = o.node.types
    elems = pack_args(n, m.params, args, ctx)
    ptrs = Ptr{Cvoid}[e.ptr for e in elems]
    res = run_op(o.node) do id
        GC.@preserve elems ptrs @ccall librrjl.rrjl_object_callback_call_async(
            live(o)::Ptr{Cvoid}, o.node.d.q::Ptr{Cvoid}, UInt32(endpoint)::UInt32, n::Cstring, sizeof(n)::Csize_t,
            ptrs::Ptr{Ptr{Cvoid}}, Int32(length(ptrs))::Int32, id::Int64)::Int32
    end
    unpack(isempty(res.elems) ? nothing : res.elems[1], m.type, ctx)
end

function reply_error(req::Ptr{Cvoid}, e)
    name, msg = e isa RRError ? (e.name, e.message) : ("RobotRaconteur.ServiceError", sprint(showerror, e))
    sub = e isa RRError ? e.sub_name : ""
    param = e isa RRError && e.param !== nothing ? pack_error_param(e.param) : nothing
    GC.@preserve param @ccall librrjl.rrjl_request_reply_error_detail(
        req::Ptr{Cvoid}, name::Cstring, sizeof(name)::Csize_t, msg::Cstring, sizeof(msg)::Csize_t, sub::Cstring,
        sizeof(sub)::Csize_t, (param === nothing ? C_NULL : param.ptr)::Ptr{Cvoid})::Int32
end

function reply(req::Ptr{Cvoid}, value::Union{Nothing,Elem})
    GC.@preserve value begin
        vp = value === nothing ? C_NULL : value.ptr
        check(@ccall librrjl.rrjl_request_reply(req::Ptr{Cvoid}, vp::Ptr{Cvoid})::Int32)
    end
end

# Runs in its own task (see handle_event). Always answers and frees req.
function handle_request(o::ServiceObject, req::Ptr{Cvoid}, member::String, args::Vector{Any})
    try
        kind = @ccall librrjl.rrjl_request_kind(req::Ptr{Cvoid})::Int32
        task_local_storage(:rrjl_endpoint, @ccall librrjl.rrjl_request_endpoint(req::Ptr{Cvoid})::UInt32)
        task_local_storage(:rrjl_user, out_string((o, l) -> (@ccall librrjl.rrjl_request_username(
            req::Ptr{Cvoid}, o::Ptr{Ptr{UInt8}}, l::Ptr{Csize_t})::Cvoid; 0)))
        sym = Symbol(member)
        m = o.objtype.members[member]
        ctx = o.node.types
        value = nothing
        if kind == REQ_GET
            value = pack_value(getproperty(o.impl, sym), m.type, ctx)
        elseif kind == REQ_SET
            setproperty!(o.impl, sym, unpack(args[1], m.type, ctx))
        else
            jargs = Any[unpack(args[i], m.params[i], ctx) for i in eachindex(args)]
            r = getproperty(o.impl, sym)(jargs...)
            if is_generator(m)
                reply_generator(o, req, m, r)
                return
            end
            value = m.type.datatype == DT_VOID ? nothing : pack_value(r, m.type, ctx)
        end
        reply(req, value)
    catch e
        reply_error(req, e)
    finally
        @ccall librrjl.rrjl_request_free(req::Ptr{Cvoid})::Cvoid
    end
    return
end

"""
Set the service's discovery attributes, a `Dict{String}` of plain values (no named types).
Clients read them with `service_attributes`.
"""
function set_service_attributes(s::Service, attrs::AbstractDict)
    e = pack_value(Dict{String,Any}(String(k) => v for (k, v) in attrs), parse_type("varvalue{string}"), PLAIN_TYPES)
    GC.@preserve e check(@ccall librrjl.rrjl_service_set_attributes(s.ptr::Ptr{Cvoid}, e.ptr::Ptr{Cvoid})::Int32)
    return
end

"""Lock the object at `path` (with its children) for `username`, as if that user had locked it."""
function request_object_lock(s::Service, path::AbstractString, username::AbstractString)
    p = String(path); u = String(username)
    check(@ccall librrjl.rrjl_service_request_object_lock(s.ptr::Ptr{Cvoid}, p::Cstring, sizeof(p)::Csize_t,
                                                          u::Cstring, sizeof(u)::Csize_t)::Int32)
end

"""Release the lock on `path` held by `username` (`override`: whoever holds it)."""
function release_object_lock(s::Service, path::AbstractString, username::AbstractString; override::Bool = false)
    p = String(path); u = String(username)
    check(@ccall librrjl.rrjl_service_release_object_lock(s.ptr::Ptr{Cvoid}, p::Cstring, sizeof(p)::Csize_t,
                                                          u::Cstring, sizeof(u)::Csize_t, Int32(override)::Int32)::Int32)
end
