/* Execute a generated G WRITE run against the submission-ring contract. */
#include "cell/cell.h"

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { WRITES = 4, DOORBELLS = 2 };

struct queued_write {
    const uint8_t* bytes;
    uint64_t       length;
};

static struct {
    uint32_t            head;
    uint32_t            tail;
    uint32_t            doorbells;
    uint32_t            doorbell_after[DOORBELLS];
    uint32_t            flushes;
    uint32_t            writes;
    struct queued_write write[WRITES];
    bool                ready;
} test;

static _Noreturn void fail(const char* check, int line) {
    fprintf(stderr, "write_batch_test:%d: %s\n", line, check);
    abort();
}

#define CHECK(x) ((x) ? (void)0 : fail(#x, __LINE__))

static uint32_t ring_next(uint32_t pos) {
    return pos + 1 == SYS_RING_SLOT_COUNT ? 0 : pos + 1;
}

static void doorbell(void) {
    CHECK(test.head != test.tail);
    CHECK(test.doorbells < DOORBELLS);
    test.doorbell_after[test.doorbells++] = test.writes;
    test.tail = test.head;
}

void hcall_push(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    CHECK(test.ready);
    CHECK(op == SYS_OP_WRITE && b <= SYS_WRITE_MAX);
    CHECK((c | d | e | f) == 0);
    if (ring_next(test.head) == test.tail) {
        doorbell();
    }
    CHECK(test.writes < WRITES);
    test.write[test.writes++] = (struct queued_write){ (const uint8_t*)(uintptr_t)a, b };
    test.head = ring_next(test.head);
}

int64_t hcall(uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    (void)op;
    (void)a;
    (void)b;
    (void)c;
    (void)d;
    (void)e;
    (void)f;
    fail("a batched WRITE used synchronous hcall", __LINE__);
}

int64_t hcall_flags(
    uint32_t op,
    uint32_t flags,
    uint64_t a,
    uint64_t b,
    uint64_t c,
    uint64_t d,
    uint64_t e,
    uint64_t f) {
    (void)flags;
    return hcall(op, a, b, c, d, e, f);
}

void hcall_flush(void) {
    test.flushes++;
    if (test.head != test.tail) {
        doorbell();
    }
}

void cell_ready(void) {
    CHECK(!test.ready && test.head < SYS_RING_SLOT_COUNT && test.tail < SYS_RING_SLOT_COUNT);
    test.ready = true;
}

/* The generated entry allocates a coroutine frame before the WRITE batch.
 * This program has no messages, waits or idle stacks. */
void* cell_pool_run(uint32_t pages) {
    return aligned_alloc(SYS_PAGE_SIZE, (size_t)pages * SYS_PAGE_SIZE);
}

const struct sys_event* cell_event_next(void) {
    return NULL;
}

const struct sys_event* cell_event_peek(uint32_t k) {
    (void)k;
    return NULL;
}

void cell_event_done(void) {
    fail("unexpected event completion", __LINE__);
}

void cell_event_remove(uint32_t k) {
    (void)k;
    fail("unexpected event removal", __LINE__);
}

uint32_t cell_event_head(void) {
    return 0;
}

int64_t cell_wait_after(uint32_t head, uint64_t deadline) {
    (void)head;
    (void)deadline;
    fail("unexpected wait", __LINE__);
}

int64_t cell_wait_clock(uint64_t deadline) {
    (void)deadline;
    fail("unexpected timed wait", __LINE__);
}

int64_t cell_cap_drop(int64_t handle) {
    (void)handle;
    fail("unexpected capability drop", __LINE__);
}

void cell_msg_recv(int64_t endpoint, uint64_t credits) {
    (void)endpoint;
    (void)credits;
    fail("unexpected receive", __LINE__);
}

uint64_t cell_stack_used;
uint64_t cell_stack_stale;

void* cell_stack_activate(uint32_t k, uint64_t size) {
    (void)k;
    (void)size;
    fail("unexpected use of a stale stack", __LINE__);
}

void cell_stack_offer_free(void) {
    fail("unexpected offer of free stacks", __LINE__);
}

static void check_payload(void) {
    static const uint8_t rune[] = { 0xf0, 0x90, 0x90, 0x80 };
    CHECK(test.writes == WRITES);
    CHECK(test.write[0].length == 6 && memcmp(test.write[0].bytes, "batch:", 6) == 0);
    CHECK(test.write[1].length == SYS_WRITE_MAX);
    CHECK(test.write[2].length == sizeof rune);
    CHECK(test.write[2].bytes == test.write[1].bytes + SYS_WRITE_MAX);
    for (uint64_t i = 0; i < test.write[1].length; i += sizeof rune) {
        CHECK(memcmp(test.write[1].bytes + i, rune, sizeof rune) == 0);
    }
    CHECK(memcmp(test.write[2].bytes, rune, sizeof rune) == 0);
    CHECK(test.write[3].length == 6 && memcmp(test.write[3].bytes, ":done\n", 6) == 0);
}

static void run_case(uint32_t pending, uint32_t doorbells, uint32_t first_after) {
    memset(&test, 0, sizeof test);
    CHECK(pending < SYS_RING_SLOT_COUNT);
    test.head = pending;
    struct sys_boot_info boot = { 0 };
    cell_main(&boot);
    check_payload();
    CHECK(test.flushes == 1 && test.doorbells == doorbells);
    CHECK(test.doorbell_after[0] == first_after);
    CHECK(test.doorbell_after[doorbells - 1] == WRITES);
}

int main(void) {
    run_case(0, 1, WRITES); /* Capacity permits the whole run and its final flush. */
    run_case(SYS_RING_SLOT_COUNT - 3, 2, 2); /* A full ring keeps its ordinary flush. */
    return 0;
}
