/* The child and then its parent abandon more than a pool of writes.
 * Tidy commits while the parent still holds all its edits. */
#include "cell/cell.h"

#define BLOCKS 640
#define SAY(s) cell_write(s, sizeof s - 1)

static void fail(const char* what) {
    SAY("hoard: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

static volatile uint8_t* dirty(void) {
    uint64_t          id[2];
    int64_t           h = cell_space_create(cell_store_handle(), BLOCKS + 1, 0, id);
    volatile uint8_t* p = cell_space_map(h, 1, BLOCKS);
    cell_assert(h > 0 && p);
    for (uint64_t b = 0; b < BLOCKS; b++)
        p[b * SYS_BLOCK_SIZE] = (uint8_t)(b % 255 + 1);
    return p;
}

static void litter_ended(void) {
    int64_t child = cell_fork(1, NULL, 0, NULL, 0);
    cell_assert(child > 0);
    const struct sys_event* e = cell_event_wait();
    cell_assert(e->kind == SYS_EVENT_READY && e->endpoint == (uint64_t)child);
    cell_event_done();
    e = cell_event_wait();
    struct sys_ended end;
    cell_assert(e->kind == SYS_EVENT_ENDED && e->endpoint == (uint64_t)child);
    cell_assert(e->size == sizeof end);
    memcpy(&end, e->payload, sizeof end);
    cell_event_done();
    cell_assert(!end.code && end.flags == SYS_ENDED_READY);
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        (void)dirty();
        cell_exit(0);
    }
    if (boot->boot_cap == 0) {
        fail("no tidy beside it");
    }
    litter_ended();
    volatile uint8_t* p = dirty();
    int64_t           boot_cap = (int64_t)boot->boot_cap;
    cell_msg_recv(boot_cap, 1);
    if (cell_msg_send(boot_cap, "go", 2, NULL, 0, 0) != 0) {
        fail("a knock on the boot Channel");
    }
    const struct sys_event* e = cell_event_wait();
    int served = e->kind == SYS_EVENT_MESSAGE && e->size == 1 && e->payload[0] == 'y';
    cell_event_done();
    if (!served) {
        fail("tidy loaded, stored and committed beside it");
    }
    for (uint64_t b = 0; b < BLOCKS; b++)
        cell_assert(p[b * SYS_BLOCK_SIZE] == b % 255 + 1);
    SAY("hoard: 640 live edits survived sibling commits, exiting without publication\n");
}
