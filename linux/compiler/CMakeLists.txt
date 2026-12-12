# Included as an LLVM external project. cc1.inc comes from the pinned Mac tool.
set(LLVM_LINK_COMPONENTS AArch64CodeGen AArch64AsmParser Support)
add_llvm_executable(garden-llvm-linux PARTIAL_SOURCES_INTENDED "${GARDEN_ROOT}/deps/llvm/garden-llvm.cpp")
target_include_directories(garden-llvm-linux PRIVATE
  "${GARDEN_CC1_DIR}"
  "${LLVM_MAIN_SRC_DIR}/../clang/include" "${LLVM_BINARY_DIR}/tools/clang/include"
  "${LLVM_MAIN_SRC_DIR}/../lld/include")
target_link_libraries(garden-llvm-linux PRIVATE clangCodeGen clangFrontend lldELF)
target_link_options(garden-llvm-linux PRIVATE -static LINKER:--gc-sections LINKER:--icf=safe)

add_executable(garden-cc-service service.c confine.c "${GARDEN_ROOT}/lib/sha256.c")
target_include_directories(garden-cc-service PRIVATE "${GARDEN_ROOT}")
target_compile_options(garden-cc-service PRIVATE -Wall -Wextra -Werror -Wno-write-strings -march=armv8-a+crypto)
if(GARDEN_EPHEMERAL_CC)
  target_compile_definitions(garden-cc-service PRIVATE GARDEN_EPHEMERAL_CC)
endif()
target_link_options(garden-cc-service PRIVATE -static)
