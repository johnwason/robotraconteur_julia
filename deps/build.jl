# Pkg.build("RobotRaconteur"): build librrjl (the core linked in statically) into deps/usr/lib,
# with scripts/build_native.sh. Set RRJL_LIB to use a library built elsewhere instead (then this
# step does nothing). Needs the native toolchain and libraries listed in README.md.
if haskey(ENV, "RRJL_LIB")
    @info "RRJL_LIB is set; not building librrjl" ENV["RRJL_LIB"]
else
    root = normpath(joinpath(@__DIR__, ".."))
    withenv("BUILD_DIR" => get(ENV, "BUILD_DIR", joinpath(@__DIR__, "build"))) do
        run(`bash $(joinpath(root, "scripts", "build_native.sh")) $(joinpath(@__DIR__, "usr"))`)
    end
end
