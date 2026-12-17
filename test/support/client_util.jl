# Helpers shared by the ported client tests (the role of client_assert.rb and multidim_util.rb).
module ClientUtil

using RobotRaconteur
using ..TestVectors

export tv, tv_md, close_to, take_timeout, fetch_timeout, receive_wait

"""Test vector `name` as a Vector{T}."""
tv(::Type{T}, name::AbstractString) where {T} = TestVectors.vector(T, name)

"""Test vector `name` reshaped by its `name.dims` vector (column-major, as RR and Julia)."""
tv_md(::Type{T}, name::AbstractString) where {T} = reshape(tv(T, name), Int.(tv(UInt32, "$name.dims"))...)

"""numpy.testing.assert_allclose: same shape, elementwise within rtol (NaN equals NaN)."""
function close_to(a, b; rtol = 1e-7, atol = 0.0)
    a isa Number && b isa Number && return isapprox(a, b; rtol, atol) || (isnan(a) && isnan(b))
    (a isa AbstractArray && b isa AbstractArray) || return false
    same = ndims(a) > 1 || ndims(b) > 1 ? size(a) == size(b) : length(a) == length(b)
    same || return false
    all(close_to(x, y; rtol, atol) for (x, y) in zip(a, b))
end

"""take! from ch, or `nothing` after `secs` seconds."""
function take_timeout(ch::Channel, secs)
    t0 = time()
    while !isready(ch)
        time() - t0 > secs && return nothing
        sleep(0.01)
    end
    take!(ch)
end

"""fetch(t), or an error after `secs` seconds."""
function fetch_timeout(t::Task, secs)
    t0 = time()
    while !istaskdone(t)
        time() - t0 > secs && error("task timed out after $secs s")
        sleep(0.01)
    end
    fetch(t)
end

"""The next packet of a pipe endpoint, waiting up to `secs` seconds."""
function receive_wait(p, secs)
    t0 = time()
    while true
        r = try_receive_packet(p)
        r === nothing || return something(r)
        time() - t0 > secs && error("no packet after $secs s")
        sleep(0.01)
    end
end

end
