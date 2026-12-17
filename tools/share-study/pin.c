/* Test adapter. The G cache reader takes a digest, but there is no
 * G lookup for an init pin. Resolve the starter's first read through
 * that pin. Leave every content check with the real reader. */
#include "cell/cell.h"
#include "cell/kv_internal.h"

int64_t __real_cell_cached_program(const uint8_t hash[32], int64_t* size);

int64_t __wrap_cell_cached_program(const uint8_t hash[32], int64_t* size) {
    static int first = 1;
    if (!first)
        return __real_cell_cached_program(hash, size);
    first = 0;
    static const uint8_t music[] = "pmusic", candidate[] = "pcandidate";
    uint8_t              digest[32];
    cell_assert(hash[0] <= 1);
    const uint8_t* pin = hash[0] ? candidate : music;
    uint32_t       len = hash[0] ? sizeof candidate - 1 : sizeof music - 1;
    int64_t r = cell_kv_get_inline_snapshot(cell_store_handle(), pin, len, digest, sizeof digest);
    return r < 0 ? r : __real_cell_cached_program(digest, size);
}
