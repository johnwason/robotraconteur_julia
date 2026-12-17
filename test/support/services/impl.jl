# A table-driven service impl for the test services: the service reads members with
# getproperty and writes them with setproperty!, so an Impl answers from its tables.
# - fns:   function members (getproperty returns the callable)
# - get:   property getters, called with no argument
# - set:   property setters, called with the value
# - store: plain properties, read and written as stored values
module ServiceImpl

using RobotRaconteur
const RR = RobotRaconteur

export Impl, check, check_close, check_equal

struct Impl
    fns::Dict{Symbol,Any}
    get::Dict{Symbol,Any}
    set::Dict{Symbol,Any}
    store::Dict{Symbol,Any}
end

Impl(; fns = Dict{Symbol,Any}(), get = Dict{Symbol,Any}(), set = Dict{Symbol,Any}(), store = Dict{Symbol,Any}()) =
    Impl(Dict{Symbol,Any}(fns), Dict{Symbol,Any}(get), Dict{Symbol,Any}(set), Dict{Symbol,Any}(store))

function Base.getproperty(i::Impl, s::Symbol)
    f = getfield(i, :fns)
    haskey(f, s) && return f[s]
    g = getfield(i, :get)
    haskey(g, s) && return g[s]()
    st = getfield(i, :store)
    haskey(st, s) && return st[s]
    throw(RRError("RobotRaconteur.MemberNotFound", "member $s not found"))
end

function Base.setproperty!(i::Impl, s::Symbol, v)
    st = getfield(i, :set)
    if haskey(st, s)
        st[s](v)
    elseif haskey(getfield(i, :store), s)
        getfield(i, :store)[s] = v
    else
        throw(RRError("RobotRaconteur.MemberNotFound", "member $s not writable"))
    end
    v
end

"""Fail the request (a service-side check, as ServiceCheck of the Ruby port)."""
check(cond::Bool, msg = "service check failed") = cond || throw(RRError("RobotRaconteur.ServiceError", msg))

"""numpy.testing.assert_allclose, as a service check (NaN equals NaN, same shape)."""
function check_close(a, b; rtol = 1e-7)
    ok = if a isa Number && b isa Number
        isapprox(a, b; rtol) || (isnan(a) && isnan(b))
    elseif a isa AbstractArray && b isa AbstractArray
        same = ndims(a) > 1 || ndims(b) > 1 ? size(a) == size(b) : length(a) == length(b)
        same && all(isapprox(x, y; rtol) || (isnan(x) && isnan(y)) for (x, y) in zip(a, b))
    else
        false
    end
    check(ok, "values differ")
end

"""Exact equality of arrays (shape and elements), as a service check."""
check_equal(a, b) = check(a isa AbstractArray && b isa AbstractArray && length(a) == length(b) && all(vec(a) .== vec(b)) ||
                          (!(a isa AbstractArray) && a == b), "values differ")

end
