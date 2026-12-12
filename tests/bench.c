/* tests/bench: the M2 numbers (docs/m2.md 7, acceptance 9), each printed
 * as the cell measures it with CNTVCT_EL0. A flush alone; COMMIT of 1 and
 * of 32 blocks, without SYNC (the event then says when the flush came)
 * and with; the first store to each of 32 blocks after a commit, which
 * opens their windows again (docs/m2.md 3); filling 64 MiB through a
 * space against the same fill of a Memory object; SPACE_MAP of 32 and of
 * 256 blocks with revisions, and a first load from each block, which
 * reads and hashes it (docs/project.md 10). Every run leaves two spaces of
 * 288 blocks in the store: deleting _build/store.img wipes them. */
#include "cell/cell.h"

#define SAY(s)      cell_write(s, sizeof s - 1)
#define BLOCK_WORDS (SYS_BLOCK_SIZE / 8)
#define SMALL       32  /* blocks: 64 MiB */
#define LARGE       256 /* blocks: 512 MiB */
/* The Memory object the small space is compared with: its size. Not the
 * whole pool, which no cell can have: its own binary is in it (bedrock/cell.c,
 * cell_binary_load). */
#define MEMORY_SIZE (SMALL * SYS_BLOCK_SIZE)

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

/* ticks as microseconds */
static void put_us(uint64_t ticks) {
    put_u64(ticks * 1000000 / cell_ticks_per_second());
    SAY(" us\n");
}

static void fail(const char* what) {
    SAY("bench: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* Every word of words words written: the ticks it took. */
static uint64_t fill(uint64_t* p, uint64_t words, uint64_t salt) {
    uint64_t t0 = cell_ticks();
    for (uint64_t i = 0; i < words; i++) {
        p[i] = i ^ salt;
    }
    return cell_ticks() - t0;
}

/* COMMIT of the space: the ticks the doorbell took, and without SYNC the
 * ticks until the event. */
static void commit_timed(int64_t handle, uint32_t flags, const char* what) {
    uint64_t t0 = cell_ticks();
    int64_t  tx = cell_commit(&handle, 1, flags);
    uint64_t t1 = cell_ticks();
    if (tx <= 0) {
        fail("COMMIT");
    }
    SAY("bench: COMMIT of ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    if (flags == SYS_COMMIT_SYNC) {
        SAY(" with SYNC: ");
    } else {
        SAY(" without SYNC: ");
    }
    put_us(t1 - t0);
    if (flags == 0) {
        const struct sys_event* e = cell_event_wait();
        uint64_t                t2 = cell_ticks();
        if (e->kind != SYS_EVENT_COMMITTED || *(const uint64_t*)e->payload < (uint64_t)tx) {
            fail("the COMMITTED event");
        }
        cell_event_done();
        SAY("bench:   its event, the flush: ");
        put_us(t2 - t1);
    }
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    uint64_t id_small[2];
    uint64_t id_large[2];
    int64_t  small = cell_space_create(cell_store_handle(), SMALL, 0, id_small);
    int64_t  large = cell_space_create(cell_store_handle(), LARGE, 0, id_large);
    if (small <= 0 || large <= 0) {
        fail("SPACE_CREATE");
    }
    /* A flush alone: the table changed, nothing is dirty. */
    uint64_t t0 = cell_ticks();
    if (cell_commit(&small, 1, SYS_COMMIT_SYNC) <= 0) {
        fail("COMMIT with nothing dirty");
    }
    SAY("bench: a flush alone, the table changed: ");
    put_us(cell_ticks() - t0);

    /* 64 MiB through a Memory object, then through a space whose windows
     * have no unit yet: the same loop, plus one exit per block, which
     * loads the block (docs/project.md 10). */
    int64_t   mem = cell_mem_create(MEMORY_SIZE);
    uint64_t* m = cell_mem_map(mem, NULL);
    if (mem <= 0 || m == NULL) {
        fail("a Memory object of 64 MiB");
    }
    SAY("bench: fill 64 MiB, a Memory object: ");
    put_us(fill(m, MEMORY_SIZE / 8, 1));
    t0 = cell_ticks();
    uint64_t* s = cell_space_map(small, 0, SMALL);
    if (s == NULL) {
        fail("SPACE_MAP of 32 blocks");
    }
    SAY("bench: SPACE_MAP of 32 blocks without revisions: ");
    put_us(cell_ticks() - t0);
    SAY("bench: fill 64 MiB, a space: ");
    put_us(fill(s, SMALL * BLOCK_WORDS, 1));

    /* COMMIT of 32 blocks, then of 1. The commit closed the windows: the
     * first store to each block after it is the exit that opens it. */
    commit_timed(small, 0, "32 blocks");
    t0 = cell_ticks();
    for (uint64_t i = 0; i < SMALL; i++) {
        s[i * BLOCK_WORDS] ^= 1;
    }
    SAY("bench: first store to each of 32 blocks after a commit: ");
    put_us(cell_ticks() - t0);
    (void)fill(s, SMALL * BLOCK_WORDS, 2);
    commit_timed(small, SYS_COMMIT_SYNC, "32 blocks");
    s[0] ^= 1;
    commit_timed(small, 0, "1 block");
    s[0] ^= 1;
    commit_timed(small, SYS_COMMIT_SYNC, "1 block");

    /* 512 MiB written and committed, then both spaces mapped again from
     * the store, and a word loaded from each block: read and hashed. */
    uint64_t* l = cell_space_map(large, 0, LARGE);
    if (l == NULL) {
        fail("SPACE_MAP of 256 blocks");
    }
    SAY("bench: fill 512 MiB, a space: ");
    put_us(fill(l, LARGE * BLOCK_WORDS, 3));
    commit_timed(large, SYS_COMMIT_SYNC, "256 blocks");
    if (cell_space_close(small) != 0 || cell_space_close(large) != 0) {
        fail("SPACE_CLOSE");
    }
    small = cell_space_open(cell_store_handle(), id_small);
    large = cell_space_open(cell_store_handle(), id_large);
    t0 = cell_ticks();
    s = cell_space_map(small, 0, SMALL);
    uint64_t t1 = cell_ticks();
    l = cell_space_map(large, 0, LARGE);
    uint64_t t2 = cell_ticks();
    if (s == NULL || l == NULL) {
        fail("the spaces map again");
    }
    uint64_t t3 = cell_ticks();
    for (uint64_t i = 0; i < SMALL; i++) {
        uint64_t w = i * BLOCK_WORDS + 1; /* what fill wrote there */
        if (((volatile uint64_t*)s)[w] != (w ^ 2)) {
            fail("the small space reads back");
        }
    }
    uint64_t t4 = cell_ticks();
    for (uint64_t i = 0; i < LARGE; i++) {
        uint64_t w = i * BLOCK_WORDS + 1;
        if (((volatile uint64_t*)l)[w] != (w ^ 3)) {
            fail("the large space reads back");
        }
    }
    uint64_t t5 = cell_ticks();
    SAY("bench: SPACE_MAP of 32 blocks with revisions: ");
    put_us(t1 - t0);
    SAY("bench:   a first load from each, read and hashed: ");
    put_us(t4 - t3);
    SAY("bench: SPACE_MAP of 256 blocks with revisions: ");
    put_us(t2 - t1);
    SAY("bench:   a first load from each, read and hashed: ");
    put_us(t5 - t4);
    SAY("bench: ok\n");
}
