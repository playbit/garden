/* The sequential host of Bedrock's tests on the Mac. The room
 * reports memory resident and admits it unless a test has a call refused
 * (bedrock/test/host.h). Extents can go back immediately while there is only
 * this thread. A message through host_exit_group is a failed check of the
 * core's: the test ends there. */
#define _DEFAULT_SOURCE  1
#define _DARWIN_C_SOURCE 1
#include "bedrock/cap.h"
#include "bedrock/host.h"
#include "bedrock/bedrock.h"
#include "bedrock/test/host.h"

#include <assert.h>
#include <errno.h>
#include <inttypes.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

bool     host_quiet;
uint32_t host_refuse;
bool     host_pressure;
void (*host_store_short)(void);
void (*host_between)(void);
void (*host_unlocked)(void);
void (*host_extent)(uint8_t*, uint64_t, bool);
void (*host_failed)(void);
void (*host_printed)(const char*);

/* The line the core is printing, kept while quiet. */
static char   said[512];
static size_t said_len;

static void say(const char* s) {
    if (!host_quiet) {
        fputs(s, stderr);
        return;
    }
    size_t n = strlen(s);
    if (n > sizeof said - 1)
        n = sizeof said - 1;
    if ((said_len != 0 && said[said_len - 1] == '\n') || n > sizeof said - 1 - said_len)
        said_len = 0; /* a new line, or a piece that would not fit: start anew with it */
    memcpy(said + said_len, s, n);
    said_len += n;
    said[said_len] = 0;
}

bool host_refused(void) {
    return host_refuse != 0 && --host_refuse == 0;
}

void print_str(int64_t fd, const char* s) {
    assert(fd == BEDROCK_STDERR);
    if (host_printed != NULL)
        host_printed(s);
    say(s);
}

void print_u64(int64_t fd, uint64_t v) {
    assert(fd == BEDROCK_STDERR);
    char digits[24];
    snprintf(digits, sizeof digits, "%" PRIu64, v);
    say(digits);
}

_Noreturn void host_exit_group(int64_t code) {
    (void)code;
    if (host_quiet)
        fputs(said, stderr);
    if (host_failed)
        host_failed();
    abort();
}

int64_t host_reserve(uint64_t size) {
    void* p = mmap(
        NULL, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
    return p == MAP_FAILED ? -errno : (int64_t)(uintptr_t)p;
}

int64_t host_discard(void* at, uint64_t size) {
    void* p = mmap(
        at,
        size,
        PROT_READ | PROT_WRITE,
        MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE | MAP_FIXED,
        -1,
        0);
    return p == MAP_FAILED ? -errno : 0;
}

uint64_t room_absent(const uint8_t* at, uint64_t size) {
    return room_shared_absent(at, size);
}

uint64_t room_page(void) {
    long page = sysconf(_SC_PAGESIZE);
    assert(page > 0);
    return (uint64_t)page;
}

uint64_t room_shared_absent(const uint8_t* at, uint64_t size) {
    (void)at;
    (void)size;
    return 0;
}

uint64_t room_extent_absent(const uint8_t* at, uint64_t size) {
    return room_shared_absent(at, size);
}

/* Bedrock's room counts again where its sums say no, whatever it answers then
 * (bedrock/room.c, room_has). Here every ask counts again first, so that a
 * count, and what it gives back to the host, comes wherever an op asks. */
int room_try(uint64_t bytes, enum room_use use, uint64_t* retry) {
    if (host_pressure && retry && !*retry && bytes) {
        host_pressure = false;
        *retry = bytes;
        return 0;
    }
    return room_has(bytes, use);
}

int room_has(uint64_t bytes, enum room_use use) {
    (void)bytes;
    if (use == ROOM_STORE && host_store_short) {
        void (*reclaim)(void) = host_store_short;
        host_store_short = NULL;
        reclaim();
    }
    (void)memory_recount();
    return !host_refused();
}

int64_t vm_alloc_host(uint64_t size, uint8_t** host) {
    if (host_refused())
        return -ENOMEM;
    int64_t p = host_reserve(size + SYS_BLOCK_SIZE);
    if (p < 0)
        return p;
    uintptr_t base = (uintptr_t)p;
    uintptr_t at = (base + SYS_BLOCK_SIZE - 1) & ~(SYS_BLOCK_SIZE - 1);
    if (at != base && munmap((void*)base, at - base) < 0)
        abort();
    if (munmap((void*)(at + size), SYS_BLOCK_SIZE - (at - base)) < 0)
        abort();
    *host = (uint8_t*)at;
    return 0;
}

int64_t vm_extent_alloc(uint64_t size, uint8_t** host, uint8_t** mapping) {
    int64_t err = vm_alloc_host(size, host);
    if (err == 0) {
        *mapping = *host;
        if (host_extent)
            host_extent(*mapping, size, true);
    }
    return err;
}

void bedrock_unmap_later(uint8_t* mapping, uint64_t size) {
    if (host_extent)
        host_extent(mapping, size, false);
    if (munmap(mapping, size) < 0)
        abort();
}

int64_t task_discard(uint8_t* at, uint64_t size) {
    return host_discard(at, size);
}

/* One thread: the lock is a flag, held but where the core lets go of it. */
static int locked = 1;

void bedrock_lock(void) {
    assert(!locked);
    locked = 1;
}

void bedrock_unlock(void) {
    assert(locked);
    locked = 0;
    if (host_unlocked)
        host_unlocked();
}

void bedrock_batch_break(void) {
    bedrock_unlock();
    bedrock_lock();
}

int bedrock_locked(void) {
    if (host_between)
        host_between();
    return locked;
}
