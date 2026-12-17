# Port of the core's test/python/RobotRaconteurTest/ServiceTestClient3.py: client tests of
# com.robotraconteur.testing.TestService5 (asynctestroot).
module ServiceTestClient3

using Test
using RobotRaconteur

function run_full_test(node, url)
    r = connect_service(node, url)
    try
        test_properties(r)
        test_functions(r)
    finally
        disconnect(r)
    end
end

err_of(f) = try f(); nothing catch e; e isa RRError || rethrow(); e end

function test_properties(r)
    get_property(r, "d1")
    set_property(r, "d1", 3.0819)
    e = err_of(() -> get_property(r, "err"))
    @test e !== nothing && e.name == "RobotRaconteur.InvalidArgument" && e.message == "Test message 1"
    e = err_of(() -> set_property(r, "err", 100.0))
    @test e !== nothing && e.name == "RobotRaconteur.InvalidOperation"
end

function test_functions(r)
    call_function(r, "f1")
    call_function(r, "f2", Int32(247))
    @test call_function(r, "f3", 1.0, 2.0) == 3
    e = err_of(() -> call_function(r, "err_func"))
    @test e !== nothing && e.name == "RobotRaconteur.InvalidOperation"
    e = err_of(() -> call_function(r, "err_func2"))
    @test e !== nothing && e.name == "com.robotraconteur.testing.TestService5.asynctestexp"
end

end
