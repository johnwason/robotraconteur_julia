# Reader for the core's test vector blob (robotraconteur/test/data/test_vectors.bin), following
# the "Reader requirements" of test/data/TEST_VECTORS_FORMAT.md.
module TestVectors

const TYPES = Dict{UInt32,DataType}(1 => Float64, 2 => Float32, 3 => Int8, 4 => UInt8, 5 => Int16, 6 => UInt16,
                                    7 => Int32, 8 => UInt32, 9 => Int64, 10 => UInt64)

const BLOB = Ref{Vector{UInt8}}()

function blob()
    if !isassigned(BLOB)
        path = joinpath(get(ENV, "RR_SOURCE_DIR", joinpath(@__DIR__, "..", "..", "..", "robotraconteur")),
                        "test", "data", "test_vectors.bin")
        BLOB[] = read(path)
    end
    BLOB[]
end

u32(b, off) = ltoh(reinterpret(UInt32, b[off+1:off+4])[1])

"""The vector `name` as a `Vector{T}`; fails if it is missing or has another type."""
function vector(::Type{T}, name::AbstractString) where {T}
    b = blob()
    length(b) >= 24 || error("test vectors: file too short")
    String(b[1:8]) == "RRTVECTS" || error("test vectors: bad magic")
    u32(b, 8) == 1 || error("test vectors: unsupported version")
    u32(b, 12) == 64 || error("test vectors: unsupported entry size")
    count = u32(b, 16)
    u32(b, 20) == length(b) || error("test vectors: file size mismatch")
    24 + UInt64(count) * 64 <= length(b) || error("test vectors: index does not fit")
    for i in 0:count-1
        e = 24 + i * 64
        raw = b[e+1:e+48]
        z = findfirst(==(0x00), raw)
        ename = String(raw[1:(z === nothing ? 48 : z - 1)])
        ename == name || continue
        code = u32(b, e + 48)
        haskey(TYPES, code) && TYPES[code] === T ||
            error("test vector $name: type code $code is not $T")
        n = UInt64(u32(b, e + 52))
        off = UInt64(u32(b, e + 56))
        off + n * sizeof(T) <= length(b) || error("test vector $name: data does not fit")
        out = Vector{T}(undef, n)
        copyto!(out, reinterpret(T, b[off+1:off+n*sizeof(T)]))
        return ltoh.(out)
    end
    error("test vector $name: not found")
end

end
