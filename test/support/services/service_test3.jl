# Port of the test service com.robotraconteur.testing.TestService5 (asynctestroot), from
# robotraconteur_ruby/test/support/services/service_test3.rb. The Ruby and Python services
# answer through async handlers; every Julia request is already answered asynchronously
# (CLAUDE.md D4), so plain functions do the same.
module ServiceTest3

using RobotRaconteur
using ..ServiceImpl

const TS5 = "com.robotraconteur.testing.TestService5"

invalid_argument(msg = "") = throw(RRError("RobotRaconteur.InvalidArgument", msg))
invalid_operation(msg = "") = throw(RRError("RobotRaconteur.InvalidOperation", msg))

"""Serve an asynctestroot as service `name` on node; returns the Service."""
function serve(node::Node, name::AbstractString)
    impl = Impl(
        get = Dict(:d1 => () -> 8.5515, :err => () -> invalid_argument("Test message 1")),
        set = Dict(:d1 => v -> (v == 3.0819 || invalid_argument(); nothing), :err => v -> invalid_operation()),
        fns = Dict(:f1 => () -> nothing,
                   :f2 => a -> (a == 247 || invalid_argument(); nothing),
                   :f3 => (a, b) -> Int32(trunc(a + b)),
                   :err_func => () -> invalid_operation(),
                   :err_func2 => () -> throw(RRError("$TS5.asynctestexp", ""))))
    register_service(node, name, "$TS5.asynctestroot", impl)
end

end
