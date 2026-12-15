/* Only the known-digest test links this wrapper. Substitute the real
 * entry for "short" under the wrong digest. Never edit a stored byte. */
#include "cell/binary_cache.h"
#include "cell/kv_internal.h"

int64_t __real_cell_kv_get_inline_snapshot(
    int64_t owner, const uint8_t* key, uint32_t n, void* out, uint32_t size);

int64_t __wrap_cell_kv_get_inline_snapshot(
    int64_t owner, const uint8_t* key, uint32_t n, void* out, uint32_t size) {
    uint8_t digest[32], other[BINARY_KEY];
    sha256("mismatch", 8, digest);
    if (n == BINARY_KEY && key[0] == 'i' && !memcmp(key + 1, digest, sizeof digest)) {
        sha256("short", 5, digest);
        binary_key(other, digest);
        key = other;
    }
    return __real_cell_kv_get_inline_snapshot(owner, key, n, out, size);
}
