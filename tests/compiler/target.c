// The test driver passes these constants alongside the same checked bodies
// for each target. No dependency on the test input in the installed SDK.
#include "cell/sys.h"

const struct __attribute__((packed)) {
    uint32_t isa, base, page, header;
    char     tag[sizeof SYS_RUNTIME_TAG];
} target __attribute__((section(".target"))) = {
    CELL_ISA, SYS_RUNTIME_IPA, SYS_PAGE_SIZE, SYS_RUNTIME_HEADER, SYS_RUNTIME_TAG
};
