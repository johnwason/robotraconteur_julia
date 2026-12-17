# Port of the Robot Raconteur test LFSR sequence generator (the core's
# test/python/RobotRaconteurTest/lfsr.py; Ruby: robotraconteur_ruby/test/support/lfsr.rb).
# The C++, Python, Ruby and Julia test programs generate the same values from the same seed and key.
module LFSR

export LFSRSeqGen, next_len, next_dist, next_string, next_string_var_len, next_scalar, next_array,
       next_array_var_len, next_char, next32, next64

const CHARS = " !\"#\$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~"

next_state(l::UInt32) = (l >> 1) | ((((l >> 0) ⊻ (l >> 1) ⊻ (l >> 21) ⊻ (l >> 31)) & 0x1) << 31)

function init_key(seed::UInt32, key::AbstractString)
    for _ in 1:128
        seed = next_state(seed)
    end
    h = next_state(seed)
    for b in codeunits(key)
        h += b
        h += h << 10
        h ⊻= h >> 6
    end
    h += h << 3
    h ⊻= h >> 11
    h += h << 15
    for _ in 1:128
        h = next_state(h)
    end
    next_state(h)
end

mutable struct LFSRSeqGen
    lfsr::UInt32
end
LFSRSeqGen(seed::Integer, key::AbstractString) = LFSRSeqGen(init_key(UInt32(seed), key))

next32(g::LFSRSeqGen) = (g.lfsr = next_state(g.lfsr))
function next64(g::LFSRSeqGen)
    a = UInt64(next32(g))
    b = UInt64(next32(g))
    (a << 32) | b
end

# The low bytes of a 32- or 64-bit draw, as the little-endian pack/unpack of lfsr.py does.
next_scalar(g::LFSRSeqGen, ::Type{T}) where {T<:Union{Int8,UInt8,Int16,UInt16,Int32,UInt32}} =
    reinterpret(T, next32(g) % unsigned(T))
next_scalar(g::LFSRSeqGen, ::Type{T}) where {T<:Union{Int64,UInt64}} = reinterpret(T, next64(g))
next_scalar(g::LFSRSeqGen, ::Type{Float32}) = reinterpret(Float32, next32(g))
next_scalar(g::LFSRSeqGen, ::Type{Float64}) = reinterpret(Float64, next64(g))
next_scalar(g::LFSRSeqGen, ::Type{Bool}) = (next32(g) & 0x1) != 0
function next_scalar(g::LFSRSeqGen, ::Type{Complex{T}}) where {T}
    re = next_scalar(g, T)
    Complex(re, next_scalar(g, T))
end
next_char(g::LFSRSeqGen) = CHARS[Int(next32(g) % length(CHARS)) + 1]

function next_len(g::LFSRSeqGen, max_len::Integer)
    l = next32(g)
    Int(max_len < 32 ? l % max_len : 8 + (l % (max_len - 8)))
end

function next_dist(g::LFSRSeqGen, min::Integer, max::Integer)
    max > min || throw(ArgumentError("max must be > min"))
    Int(next32(g) % ((max - min) + 1)) + min
end

next_string(g::LFSRSeqGen, len::Integer) = String([next_char(g) for _ in 1:len])
next_string_var_len(g::LFSRSeqGen, max_len::Integer) = next_string(g, next_len(g, max_len))

next_array(g::LFSRSeqGen, ::Type{T}, len::Integer) where {T} = T[next_scalar(g, T) for _ in 1:len]
next_array_var_len(g::LFSRSeqGen, ::Type{T}, max_len::Integer) where {T} = next_array(g, T, next_len(g, max_len))

end
