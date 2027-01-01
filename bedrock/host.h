/* What the Bedrock core asks of its host. The guest shell and the host
 * test supply these at link time. See docs/bedrock_plan.md, Track A. */
#ifndef BEDROCK_HOST_H
#define BEDROCK_HOST_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

struct cell;
struct share;

void* memset(void* dst, int c, size_t n);
void* memcpy(void* restrict dst, const void* restrict src, size_t n);

#define BEDROCK_STDERR 2
void           print_str(int64_t fd, const char* s);
void           print_u64(int64_t fd, uint64_t v);
_Noreturn void host_exit_group(int64_t code);

/* Reserve zero-filled private address space, backed on touch. Return its
 * address or a negative errno. Discard returns whole pages to that state. */
int64_t host_reserve(uint64_t size);
int64_t host_discard(void* addr, uint64_t size);
/* Pool tables use an ordinary private mapping, without MAP_NORESERVE. */
uint8_t* host_map_zero(uint64_t size);
/* Only a device that permits initialization may be formatted when blank. */
void  host_store_close_sd(void);
void* host_store_open(const char* path, uint64_t hwcap, uint64_t* size, bool* format_empty);
/* The installation key found beside the store, once: false when the store
 * just opened has none, or it was taken. */
bool host_store_key(uint8_t key[32]);
/* The file at path, at most max bytes, in a new Memory object of Bedrock's own
 * of whole pages: its index, and its bytes at *size. UINT32_MAX for an
 * optional file that does not exist. Ends Bedrock with a message for a file it
 * cannot read, an empty one, one past max, or no room for the object. */
uint32_t host_file_load(const char* path, uint64_t* size, uint64_t max, bool optional);
/* Up to n bytes from the host's generator into buf: how many, or a
 * negative errno. */
int64_t host_random(void* buf, uint64_t n);
/* A thread for c's slot on the slot's stack, numbered 1 + c's index
 * (bedrock/bedrock.h, bedrock_thread): it takes the lock and calls cell_step(c) for good,
 * asleep on c's wake word wherever a step says so. Its id, or a negative
 * errno with nothing made. */
int64_t host_thread_start(struct cell* c);
/* Wait if word still equals value. Recheck after a wake or interruption.
 * Wake all sleepers on word. Unexpected host errors end Bedrock. */
void host_wait(volatile uint32_t* word, uint32_t value);
void host_wake(volatile uint32_t* word);

/* What the room was asked for: the counts of the report. */
enum room_use {
    ROOM_CELL,    /* a cell's start */
    ROOM_MEMORY,  /* a Memory object */
    ROOM_UNIT,    /* a unit of the block pool, for a block or a shadow */
    ROOM_SMALL,   /* a small unit once no other can go (bedrock/space.c, unit_take) */
    ROOM_RAM,     /* a unit of a cell's RAM at its first touch (bedrock/cell.c, ram_access) */
    ROOM_STACK,   /* mapping metadata for a stack alias (bedrock/cell.c, stack_mapping) */
    ROOM_TABLE,   /* a step of a cell's capability table (bedrock/cell.c, cell_cap_grow) */
    ROOM_STORE,   /* additional record metadata and flush space */
    ROOM_OBJECTS, /* a step of the object table, or a Channel's queues (bedrock/cap.c) */
    ROOM_USES,
};

/* On a restartable request, a shortage can be returned to the caller.
 * Only the caller knows when it is safe to give the lock up. */
int      room_try(uint64_t bytes, enum room_use use, uint64_t* retry);
int      room_has(uint64_t bytes, enum room_use use);
uint64_t room_shared_absent(const uint8_t* at, uint64_t size);
/* Whole blocks of a Memory object in its own vm_extent_alloc mapping.
 * The address is the backing file offset. Never pass a remapped view. */
uint64_t room_extent_absent(const uint8_t* at, uint64_t size);
uint64_t room_page(void);

int64_t vm_alloc_host(uint64_t size, uint8_t** host);
int64_t vm_extent_alloc(uint64_t size, uint8_t** host, uint8_t** mapping);
int64_t task_discard(uint8_t* host, uint64_t size);
/* Release the extent after the calling thread gives up the lock. */
void bedrock_unmap_later(uint8_t* mapping, uint64_t size);
int  bedrock_locked(void);

/* Observe individual slots even when a later slot would undo a grant. */
#ifdef BEDROCK_RING_TEST
void host_check_grants(void);
void host_clone_decision(uint32_t kind, uint32_t held, uint64_t requested, bool allowed);
#else
static inline void host_check_grants(void) {}
#endif

/* Whether bytes more fit share, at limit, and each share above it
 * (bedrock/cap.h, share_chain_fits). Under the lock, reclaim inactive stack
 * mappings of share's own cells if that makes room for both; the other
 * shares on the chain keep theirs. */
bool cell_share_fits(const struct share* share, uint64_t limit, uint64_t bytes);
/* A share's limit in blocks: what its start gave (struct share, limit). */
uint32_t cell_ram_limit(const struct share* share);

#endif /* BEDROCK_HOST_H */
