/* Target constants shared by the installed compiler and its tests. */
#include "cell/sys.h"

const struct __attribute__((packed)) {
    uint32_t isa, base, page, header;
    char     tag[sizeof SYS_RUNTIME_TAG];
} target __attribute__((section(".target"))) = {
    CELL_ISA, SYS_RUNTIME_IPA, SYS_PAGE_SIZE, SYS_RUNTIME_HEADER, SYS_RUNTIME_TAG
};
