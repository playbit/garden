/* The existing flat binary index in plain root 0 (docs/store.md). */
#ifndef CELL_BINARY_CACHE_H
#define CELL_BINARY_CACHE_H
#include "cell/cell.h"
#include "cell/init.h"

struct binary_entry {
    uint32_t version;  /* ENTRY_VERSION */
    uint32_t flags;    /* 0 */
    uint64_t size;     /* the binary's bytes, 1 to INIT_BINARY_MAX */
    uint64_t space[2]; /* the id of the Space they are in, from its byte 0 */
};
#define ENTRY_VERSION 3
#define BINARY_KEY    (1 + SHA256_SIZE)
_Static_assert(sizeof(struct binary_entry) == 32, "an entry is 32 bytes");

/* The first byte of a key and the hash after it. Every init since entry
 * version 3 collects BINARY_ENTRY keys and passes over the other two. */
enum { BINARY_ENTRY = 'i', SAVED_ENTRY = 'j', SAVED_RECORD = 'k' };

static inline void cache_key(uint8_t key[BINARY_KEY], uint8_t kind, const uint8_t hash[32]) {
    key[0] = kind;
    memcpy(key + 1, hash, 32);
}
static inline void binary_key(uint8_t key[BINARY_KEY], const uint8_t hash[SHA256_SIZE]) {
    cache_key(key, BINARY_ENTRY, hash);
}

/* An entry's value into *e: its binary's size, or KV_E_CORRUPT when the
 * value is not an entry of this version. */
static inline int64_t entry_read(const uint8_t* value, int64_t len, struct binary_entry* e) {
    if (len != (int64_t)sizeof *e) {
        return KV_E_CORRUPT;
    }
    memcpy(e, value, sizeof *e);
    if (e->version != ENTRY_VERSION || e->flags != 0 || e->size == 0 || e->size > INIT_BINARY_MAX
        || (e->space[0] | e->space[1]) == 0)
    {
        return KV_E_CORRUPT;
    }
    return (int64_t)e->size;
}

/* Read a validated entry from the default store's private Space. */
int64_t cell_binary_read(
    const struct binary_entry* e, const uint8_t hash[SHA256_SIZE], int64_t mem, uint8_t* dst);

#endif
