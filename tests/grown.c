/* tests/grown: a cell's RAM grown past its first GiB (cell/sys.h,
 * SYS_CELL_RAM_SIZE). Entry 0 spawns entry 1, waits for its end, and
 * spawns it again into the slot it left. Entry 1 has four data stacks. It
 * fills stack 0 to its whole 2 GiB, a word a page, then stack 1 to its
 * 2 GiB and stack 2 to 1 GiB: 5 GiB of RAM, every page of it from the
 * pool, which walks up RAM over the boot state's block at the first GiB's
 * end, past 2 GiB, where the unit Bedrock commits becomes 4 MiB, and past
 * 4 GiB, where it becomes 8, into three extents of Bedrock's memory beyond the
 * slot's own. It says where the pool's next page is after each stack and
 * reads every word back. Then it trims stack 1, which gives 2 GiB of pages
 * back to the pool, fills stack 3 with 1 GiB of them, which takes no RAM
 * the cell did not have, reads stacks 0, 2 and 3 back, and exits 0. The
 * second of it is charged to the same share as the first, entry 0's, and
 * a share holds the 5 GiB once: it runs because the first one's end gave
 * its units back, and its extents, which Bedrock maps anew.
 *
 * Give the cell a share that holds 5 GiB of backing, its directories and
 * 650 MiB for what maps the stacks. In separate terminals, run:
 *   ./run.sh incognito=1 agent=1 gateway=0 mem=14336 _build/apps/gateway.g.bin
 *   _build/garden load -w 180 _build/tests/grown.bin ram=6144
 * Bedrock's last lines then say how far a cell's RAM went: 1,664 units at
 * first touches, where blocks of 2 MiB would be 2,566, in 3 extents. On
 * the usual 2,048 MiB guest init's half runs out on stack 0,
 * entry 1 prints its fault record and entry 0 exits 1. */
#include "cell/cell.h"

#define PAGE SYS_PAGE_SIZE
#define GIB  (SYS_U64(1) << 30)

const uint32_t cell_stack_count = 4;

static uint64_t freq;

static void put_str(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static uint64_t ticks(void) {
    uint64_t v;
    __asm__ volatile("isb\n\tmrs %0, cntvct_el0" : "=r"(v));
    return v;
}

/* ticks in milliseconds, without overflowing 64 bits. */
static uint64_t ms(uint64_t t) {
    return (t / freq) * 1000u + ((t % freq) * 1000u) / freq;
}

static void fail(const char* what) {
    put_str("grown: FAILED: ");
    put_str(what);
    put_str("\n");
    cell_exit(1);
}

static uint64_t pattern(uint32_t k, uint64_t page) {
    return ((page + 1) * 0x9E3779B97F4A7C15ull) ^ ((uint64_t)(k + 1) << 56); /* never zero */
}

/* The offset in RAM of the page the pool hands out next: its pages go
 * from the lowest up to RAM's end over the boot state's block, which is
 * none of them, and the pages given back are counted with those left
 * (cell/stack.c), so this is right while none is given back. */
static uint64_t pool_at(void) {
    const uint64_t boot_end = SYS_BOOT_END - SYS_CELL_RAM_IPA;
    uint64_t       at = SYS_CELL_RAM_SIZE - cell_pool_free() * PAGE;
    return at <= boot_end ? at - SYS_BLOCK_SIZE : at;
}

static void say_pool(void) {
    uint64_t at = pool_at();
    put_str("; the pool's next page is ");
    put_u64(at >> 20);
    put_str(" MiB into RAM, in a unit of ");
    put_u64(sys_ram_unit_size(sys_ram_unit_of(at)) >> 20);
    put_str(" MiB\n");
}

/* A word in every page of the first size bytes of stack k. */
static void fill(uint32_t k, uint64_t size) {
    volatile uint64_t* s = cell_stack_base(k);
    uint64_t           t0 = ticks();
    for (uint64_t page = 0; page < size / PAGE; page++) {
        s[page * (PAGE / 8)] = pattern(k, page);
    }
    uint64_t t1 = ticks();
    put_str("grown: stack ");
    put_u64(k);
    put_str(" filled to ");
    put_u64(size >> 20);
    put_str(" MiB, a word a page, in ");
    put_u64(ms(t1 - t0));
    put_str(" ms");
}

static void check(uint32_t k, uint64_t size) {
    volatile uint64_t* s = cell_stack_base(k);
    for (uint64_t page = 0; page < size / PAGE; page++) {
        if (s[page * (PAGE / 8)] != pattern(k, page)) {
            fail("a page of a stack does not read back");
        }
    }
}

/* Entry 1: the growth, then a byte to entry 0 on the Channel whose SEND
 * end came with the first message. */
static void grow(void) {
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->ncaps != 1) {
        fail("entry 1's first message");
    }
    int64_t out = (int64_t)e->caps[0];
    cell_event_done();
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(freq));
    if (freq == 0) {
        fail("CNTFRQ_EL0 is zero");
    }
    put_str("grown: the pool has ");
    put_u64(cell_pool_free() * PAGE >> 30);
    put_str(" GiB");
    say_pool();

    fill(0, SYS_DATA_STACK_SIZE);
    say_pool();
    check(0, SYS_DATA_STACK_SIZE);
    fill(1, SYS_DATA_STACK_SIZE);
    say_pool();
    fill(2, GIB);
    say_pool();
    check(1, SYS_DATA_STACK_SIZE);
    check(2, GIB);
    put_str("grown: 5 GiB on three stacks, every page read back\n");

    /* Return stack 1's pages and its directories, one per 2 MiB, to the
     * pool. Stack 3 takes 1 GiB of those pages and half the directories. */
    const uint64_t stack_pages = SYS_DATA_STACK_SIZE / PAGE + SYS_DATA_STACK_SIZE / SYS_BLOCK_SIZE;
    uint64_t       free0 = cell_pool_free();
    uint64_t       t0 = ticks();
    cell_stack_trim(1, 0);
    uint64_t t1 = ticks();
    if (cell_pool_free() != free0 + stack_pages) {
        fail("the trim of a whole stack gave back the wrong number of pages");
    }
    put_str("grown: stack 1 trimmed, 2 GiB of pages and 1,024 directories back in the pool, in ");
    put_u64(ms(t1 - t0));
    put_str(" ms\n");
    fill(3, GIB);
    put_str("\n");
    if (cell_pool_free() != free0 + stack_pages / 2) {
        fail("a stack filled from pages given back took pages the pool had not handed out");
    }
    check(0, SYS_DATA_STACK_SIZE);
    check(2, GIB);
    check(3, GIB);
    put_str("grown: stack 3 filled from the pages given back, no page of RAM the cell had not\n");
    if (cell_msg_send(out, "", 1, NULL, 0, 0) < 0) {
        fail("entry 1's byte to entry 0");
    }
    cell_exit(0);
}

/* A cell of entry 1 with the SEND end of a fresh Channel, to its end:
 * whether it sent its byte before the Channel closed with it. */
static int spawn_grow(void) {
    int64_t s;
    int64_t r = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &s);
    if (r <= 0 || s <= 0) {
        fail("a Channel for entry 1");
    }
    int64_t cell = cell_fork(1, NULL, 0, &s, 1);
    if (cell <= 0) {
        fail("entry 1's spawn");
    }
    cell_msg_recv(r, 2);
    int done = 0;
    for (;;) { /* its byte, then CLOSED when its SEND end went with it */
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
            cell_event_done(); /* on its Cell handle, let go */
            continue;
        }
        int closed = e->kind == SYS_EVENT_CLOSED;
        if (e->endpoint != (uint64_t)r || (!closed && e->kind != SYS_EVENT_MESSAGE)) {
            fail("an event from entry 1");
        }
        done |= !closed;
        cell_event_done();
        if (closed) {
            break;
        }
    }
    if (cell_cap_drop(cell) != 0 || cell_cap_drop(r) != 0) {
        fail("entry 1's handles dropped");
    }
    return done;
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry != 0) {
        grow();
    }
    if (!spawn_grow()) {
        fail("entry 1 ended before it had grown");
    }
    put_str("grown: once; again, in the slot and the share the first one left\n");
    if (!spawn_grow()) {
        fail("the second entry 1 ended before it had grown");
    }
    put_str("grown: ok\n");
    cell_exit(0);
}
