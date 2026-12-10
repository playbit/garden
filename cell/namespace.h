/* Namespace requirements of a flat executable entry, checked before a start. */
#ifndef CELL_NAMESPACE_H
#define CELL_NAMESPACE_H
#include <stdbool.h>
#include "cell/sys.h"

static inline bool cell_namespace_access(
    const uint8_t*               binary,
    uint64_t                     size,
    uint64_t                     entry,
    struct sys_namespace_access* access,
    const char**                 names) {
    uint32_t declaration;
    if (size < SYS_BINARY_FLAGS + sizeof declaration)
        return false;
    __builtin_memcpy(&declaration, binary + SYS_BINARY_FLAGS, sizeof declaration);
    declaration &= ~(uint32_t)SYS_BINARY_ASSETS;
    *access = (struct sys_namespace_access){ 0 };
    if (declaration <= SYS_BINARY_ONE_WRITER) {
        access->reads = access->writes = declaration;
        return true;
    }
    uint64_t ipa = declaration;
    if (ipa < SYS_CELL_RAM_IPA || ipa % 4 != 0)
        return false;
    uint64_t                    off = ipa - SYS_CELL_RAM_IPA;
    struct sys_namespace_header header;
    if (off > size || sizeof header > size - off)
        return false;
    __builtin_memcpy(&header, binary + off, sizeof header);
    off += sizeof header;
    if (header.count < 2 || header.count > SYS_NAMESPACE_SLOTS || entry >= header.entries) {
        return false;
    }
    uint64_t rows = (uint64_t)header.entries * sizeof *access;
    uint64_t name_bytes = (header.count - 1) * SYS_NAMESPACE_NAME;
    if (rows + name_bytes > size - off)
        return false;
    if (names)
        *names = (const char*)(binary + off + rows);
    __builtin_memcpy(access, binary + off + entry * sizeof *access, sizeof *access);
    uint32_t allowed = UINT32_MAX >> (SYS_NAMESPACE_SLOTS - header.count);
    return !(access->reads & ~allowed) && !(access->writes & ~access->reads);
}
#endif
