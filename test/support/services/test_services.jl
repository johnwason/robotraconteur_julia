# Registration of the Julia test services, as test_server.rb of the Ruby port and
# TestServerNodeConfig of the Python and C++ tests. Include after test_vectors.jl,
# client_util.jl and service_test2_values.jl.
module TestServices

using RobotRaconteur
const RR = RobotRaconteur

include(joinpath(@__DIR__, "impl.jl"))
include(joinpath(@__DIR__, "service_test.jl"))
include(joinpath(@__DIR__, "service_test2.jl"))
include(joinpath(@__DIR__, "service_test3.jl"))

const TEST_SERVICE_TYPES = ["com.robotraconteur.testing.TestService$i" for i in (2, 1, 3, 4, 5)]

# Password file of RobotRaconteurTestService_auth
const TEST_AUTH_DATA = "testuser1 0b91dec4fe98266a03b136b59219d0d6 objectlock\n" *
                       "testuser2 841c4221c2e7e0cefbc0392a35222512 objectlock\n" *
                       "testsuperuser 503ed776c50169f681ad7bbc14198b68 objectlock,objectlockoverride"

robdef_dir() = joinpath(get(ENV, "RR_SOURCE_DIR", joinpath(@__DIR__, "..", "..", "..", "..", "robotraconteur")),
                        "test", "robdef")

"""Register the test robdefs (TestService1..5) with node."""
function register_test_service_types(node::Node)
    for t in TEST_SERVICE_TYPES
        RR.register_service_type(node, read(joinpath(robdef_dir(), "$t.robdef"), String))
    end
end

"""
Register the test services on node: RobotRaconteurTestService (with attributes),
RobotRaconteurTestService_auth, RobotRaconteurTestService2 (nolock_test locked by user
"server") and RobotRaconteurTestService3. Returns the objects to close at shutdown.
"""
function register_test_services(node::Node)
    register_test_service_types(node)
    t1, s1 = ServiceTest1.serve(node, "RobotRaconteurTestService")
    set_service_attributes(s1, Dict("test" => "This is a test attribute", "test2" => Int32(42)))
    t2, _ = ServiceTest1.serve(node, "RobotRaconteurTestService_auth";
                               security = RR.SecurityPolicy(TEST_AUTH_DATA))
    t3, _ = ServiceTest2.serve(node, "RobotRaconteurTestService2")
    ServiceTest3.serve(node, "RobotRaconteurTestService3")
    Any[t1, t2, t3]
end

end
