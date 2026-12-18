cmake_minimum_required(VERSION 3.16)
project(rrjl VERSION 0.0.1 LANGUAGES C CXX)

# librrjl: the C API (include/rrjl.h) over a static RobotRaconteurCore (find_package, from
# scripts/build.sh's build/install). Only rrjl_* symbols are exported.

set(CMAKE_CXX_STANDARD 14)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_CXX_VISIBILITY_PRESET hidden)
set(CMAKE_VISIBILITY_INLINES_HIDDEN ON)

find_package(RobotRaconteur REQUIRED)

add_library(rrjl SHARED src/core.cpp src/client.cpp src/server.cpp src/values.cpp src/defs.cpp src/streams.cpp src/memory.cpp src/generators.cpp src/json.cpp src/nodeext.cpp src/subscription.cpp)
target_include_directories(rrjl PRIVATE include)
target_link_libraries(rrjl PRIVATE RobotRaconteurCore)
if(CMAKE_SYSTEM_NAME STREQUAL "Linux")
    # Keep the static core and Boost private: the host process may load other copies.
    target_link_options(rrjl PRIVATE "-Wl,--exclude-libs,ALL" "-Wl,--no-undefined"
                        "-Wl,--version-script=${CMAKE_CURRENT_SOURCE_DIR}/rrjl.map")
    set_target_properties(rrjl PROPERTIES LINK_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/rrjl.map")
elseif(MINGW)
    # Link libstdc++, libgcc and winpthread statically. Julia ships its own, older MinGW runtime
    # DLLs of the same names, and Windows would bind ours to those already loaded.
    target_link_options(rrjl PRIVATE "-static" "-Wl,--exclude-libs,ALL" "-Wl,--no-undefined")
endif()
