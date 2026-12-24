# Use Dawn's own dependency graph, including Tint and the generated wire.
function(garden_service)
    set(root "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../../..")
    add_executable(garden_gpu "${root}/host/pi5/service.cc" "${root}/host/macos/gpuring.c")
    target_include_directories(garden_gpu PRIVATE "${root}")
    target_compile_options(garden_gpu PRIVATE -Wall -Wextra -Werror $<$<COMPILE_LANGUAGE:CXX>:-fno-rtti>)
    target_link_libraries(garden_gpu PRIVATE dawn_native dawn_wire dawn_proc dawncpp EGL GLESv2)
endfunction()
cmake_language(DEFER CALL garden_service)
