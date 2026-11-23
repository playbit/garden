# The upstream driver is a release-builder tool. Garden ships this executable.
set(LLVM_LINK_COMPONENTS AArch64CodeGen AArch64AsmParser Support)
separate_arguments(cell_flags UNIX_COMMAND "${GARDEN_CELL_FLAGS}")
add_custom_command(OUTPUT cc1.inc
  COMMAND "${Python3_EXECUTABLE}" "${CMAKE_CURRENT_SOURCE_DIR}/cc1.py"
          "$<TARGET_FILE:llvm-driver>" "${LLVM_VERSION_MAJOR}" ${cell_flags}
  DEPENDS llvm-driver cc1.py
  VERBATIM)
add_llvm_executable(garden-llvm garden-llvm.cpp cc1.inc)
target_include_directories(garden-llvm PRIVATE
  "${CMAKE_CURRENT_BINARY_DIR}"
  "${LLVM_MAIN_SRC_DIR}/../clang/include" "${LLVM_BINARY_DIR}/tools/clang/include"
  "${LLVM_MAIN_SRC_DIR}/../lld/include")
target_link_libraries(garden-llvm PRIVATE clangCodeGen clangFrontend lldELF)
target_link_options(garden-llvm PRIVATE LINKER:-dead_strip LINKER:-exported_symbol,_main)
target_compile_options(garden-llvm PRIVATE -Werror)
