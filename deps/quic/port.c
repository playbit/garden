/* Guest-only allocation and time for ngtcp2 and wolfSSL. The cell owns
 * one heap and one thread. Each extent starts with a 16-byte header.
 * Adjacent free extents are joined on release. No address escapes the cell. */
#include "cell/cell.h"
#include "deps/quic/port.h"
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <wolfssl/wolfcrypt/types.h>

/* 50 MiB of stream data in 1 KiB packets used 17.1 MiB of ngtcp2
 * retransmission records. TLS, receive state and recovery share this pool. */
#define POOL_BYTES (24u * 1024u * 1024u)
struct extent {
    size_t size; /* including the header, low bit set when allocated */
    size_t previous;
};
_Static_assert(sizeof(struct extent) == 16, "allocations aligned to 16 bytes");
static _Alignas(16) uint8_t pool[POOL_BYTES];

static size_t used;
static size_t peak;

size_t quic_heap_used(void) {
    return used;
}

size_t quic_heap_peak(void) {
    return peak;
}

_Noreturn void quic_abort(void) {
    static const char message[] = "quic: library invariant failed\n";
    cell_write(message, sizeof message - 1);
    __builtin_trap();
}

static struct extent* at(size_t offset) {
    return (struct extent*)(void*)(pool + offset);
}

static void set_previous(size_t offset, size_t size) {
    if (offset < POOL_BYTES) {
        at(offset)->previous = size;
    }
}

void* malloc(size_t size) {
    const size_t align = sizeof(struct extent);
    if (size == 0 || size > POOL_BYTES - align) {
        return NULL;
    }
    const size_t wanted = align + (size + align - 1) / align * align;
    if (at(0)->size == 0) {
        at(0)->size = POOL_BYTES;
    }
    for (size_t i = 0; i < POOL_BYTES;) {
        struct extent* e = at(i);
        size_t         span = e->size & ~(size_t)1;
        if (e->size == span && span >= wanted) {
            size_t left = span - wanted;
            if (left >= 2 * align) {
                struct extent* next = at(i + wanted);
                next->size = left;
                next->previous = wanted;
                set_previous(i + span, left);
                span = wanted;
            }
            e->size = span | 1;
            used += span;
            if (used > peak) {
                peak = used;
            }
            return e + 1;
        }
        i += span;
    }
    return NULL;
}

void free(void* p) {
    if (p == NULL) {
        return;
    }
    struct extent* e = (struct extent*)p - 1;
    size_t         i = (size_t)((uint8_t*)e - pool);
    cell_assert(i < POOL_BYTES && (e->size & 1) != 0);
    size_t span = e->size - 1;
    cell_assert(used >= span);
    used -= span;
    size_t end = i + span;
    if (end < POOL_BYTES && (at(end)->size & 1) == 0) {
        span += at(end)->size;
    }
    if (i != 0 && (at(i - e->previous)->size & 1) == 0) {
        span += e->previous;
        i -= e->previous;
    }
    at(i)->size = span;
    set_previous(i + span, span);
}

void* calloc(size_t count, size_t size) {
    if (size == 0 || count > POOL_BYTES / size) {
        return NULL;
    }
    size_t total = count * size;
    void*  p = malloc(total);
    if (p != NULL) {
        memset(p, 0, total);
    }
    return p;
}

void* realloc(void* p, size_t size) {
    if (size == 0) {
        free(p);
        return NULL;
    }
    if (p == NULL) {
        return malloc(size);
    }
    const struct extent* e = (struct extent*)p - 1;
    size_t               old = e->size - 1 - sizeof *e;
    if (size <= old) {
        return p;
    }
    void* moved = malloc(size);
    if (moved != NULL) {
        memcpy(moved, p, old);
        free(p);
    }
    return moved;
}

char* strncpy(char* dst, const char* src, size_t size) {
    size_t i = 0;
    while (i < size && src[i] != 0) {
        dst[i] = src[i];
        i++;
    }
    memset(dst + i, 0, size - i);
    return dst;
}

long quic_time(long* out) {
    long seconds = (long)(cell_time() / 1000000000);
    if (out != NULL) {
        *out = seconds;
    }
    return seconds;
}

word32 LowResTimer(void) {
    return (word32)quic_time(NULL);
}

sword64 TimeNowInMilliseconds(void) {
    return (sword64)(cell_time() / 1000000);
}
