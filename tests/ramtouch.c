/* tests/ramtouch: a cell's RAM past the blocks its start committed is
 * committed a block at the cell's first touch of it (cell/sys.h,
 * SYS_CELL_RAM_SIZE). Entry 0 stores into four blocks far past its image
 * and .bss and loads from a fifth before it stores there, and reads all
 * five back; then it touches five more by forms the host does not decode
 * or that write their address register, a pair stored with a pre-index, a
 * pair loaded, a load into its own base and a word stored across two
 * blocks, and reads those back. It asks sv to WRITE from a block it never
 * touched and from a range that runs into one, each SYS_E_BOUNDS, then
 * from a block it touched, which is written. Then it spawns four children,
 * each of which does one thing no cell may: entry 1 stores into the guard
 * below its native stack, which sv refuses and hands back as an external
 * abort, and entry 2 jumps into a block of RAM it never touched, a fetch
 * the host turns into an external abort itself; entries 3 and 4 grow data
 * stack 0 a page at a time until sv refuses a block of the pool past the
 * slot's share, entry 3 so that a fresh block's first page is a level-3
 * table the page-in zeroes, which sv refuses while the page-in runs, and
 * entry 4 so that it is a page of the stack the program's store touches.
 * Each child's vectors take the abort to its fault record, entries 3 and
 * 4 after the line that names the stack and the byte, and the child ends,
 * which entry 0 hears as the close of the Channel whose SEND end the child
 * was given; the run goes on, and entry 0 says ok and exits 0.
 *   ./run.sh incognito=1 _build/tests/ramtouch.bin */
#include "cell/cell.h"

#define SAY(s)  cell_write(s, sizeof s - 1)
#define RAM_MIB (SYS_U64(1) << 20)

const uint32_t cell_stack_count = 1;

static void fail(const char* what) {
    SAY("ramtouch: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* The pool's next page, as an offset in its block in pages: the pool
 * hands out its pages from the lowest up to SYS_BOOT_BLOCK_IPA, and has
 * been given none back (cell/stack.c). */
static uint64_t pool_next_in_block(void) {
    uint64_t next = SYS_BOOT_BLOCK_IPA - cell_pool_free() * SYS_PAGE_SIZE;
    return next % SYS_BLOCK_SIZE / SYS_PAGE_SIZE;
}

/* Entries 3 and 4: stack 0 grown a page at a time, until sv refuses. A
 * page of a 2 MiB region of the stack whose level-3 table exists takes one
 * page of the pool; the region's first takes two, its table first. Entry
 * 3 opens a region exactly where the pool's next page begins a block, so
 * that every fresh block's first page is a table; entry 4 never there, so
 * that it is a page of the stack. */
static void grow(uint64_t entry) {
    volatile uint8_t* base = cell_stack_base(0);
    uint64_t          region = 0;
    uint64_t          used = 1;
    base[0] = 1;
    for (;;) {
        uint64_t off = pool_next_in_block();
        if (entry == 3 ? off == 0 : used >= 256 && off != 0) {
            region++;
            used = 0;
        }
        base[(region * 512 + used) * SYS_PAGE_SIZE] = 1;
        used++;
    }
}

/* Entries 1 to 4: the one thing, then a byte to the parent if the cell
 * is still running, which it must not be. */
static void child(uint64_t entry) {
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->ncaps != 1) {
        fail("a child's first message");
    }
    int64_t out = (int64_t)e->caps[0];
    cell_event_done();
    if (entry == 1) {
        SAY("ramtouch: entry 1 stores below its native stack\n");
        *(volatile uint8_t*)(uintptr_t)(SYS_STACK_BOTTOM - 16) = 1;
    } else if (entry == 2) {
        SAY("ramtouch: entry 2 jumps into RAM it never touched\n");
        void (*f)(void) = (void (*)(void))(uintptr_t)(SYS_CELL_RAM_IPA + 512 * RAM_MIB);
        f();
    } else if (entry == 3) {
        SAY("ramtouch: entry 3 grows a stack, each fresh block first a table's\n");
        grow(entry);
    } else {
        SAY("ramtouch: entry 4 grows a stack, each fresh block first the stack's\n");
        grow(entry);
    }
    (void)cell_msg_send(out, "", 1, NULL, 0, 0);
    fail("a child went on");
}

/* Blocks 300, 350, 400, 499 and 500, each first touched by an access the
 * host does not decode or one that writes its address register, then read
 * back: a pair stored with a pre-index, a pair loaded, a load into its own
 * base, and a word stored across two blocks. */
static void forms(void) {
    uint64_t a = SYS_CELL_RAM_IPA + 600 * RAM_MIB + 16;
    uint64_t one = 1;
    uint64_t two = 2;
    __asm__ volatile("stp %1, %2, [%0, #-16]!" : "+r"(a) : "r"(one), "r"(two) : "memory");
    volatile uint64_t* pair = (volatile uint64_t*)(uintptr_t)(SYS_CELL_RAM_IPA + 600 * RAM_MIB);
    if (a != (uint64_t)(uintptr_t)pair || pair[0] != 1 || pair[1] != 2) {
        fail("a pair stored with a pre-index");
    }
    uint64_t x = 1;
    uint64_t y = 1;
    uint64_t b = SYS_CELL_RAM_IPA + 700 * RAM_MIB;
    __asm__ volatile("ldp %0, %1, [%2]" : "=&r"(x), "=&r"(y) : "r"(b) : "memory");
    uint64_t c = SYS_CELL_RAM_IPA + 800 * RAM_MIB;
    __asm__ volatile("ldr %0, [%0]" : "+r"(c) : : "memory");
    if (x != 0 || y != 0 || c != 0) {
        fail("a pair loaded, or a load into its base, did not read zero");
    }
    uint64_t across = SYS_CELL_RAM_IPA + 1000 * RAM_MIB - 4;
    uint64_t word = 0x0807060504030201;
    __asm__ volatile("str %1, [%0]" : : "r"(across), "r"(word) : "memory");
    volatile uint8_t* bytes = (volatile uint8_t*)(uintptr_t)across;
    for (uint64_t i = 0; i < 8; i++) {
        if (bytes[i] != i + 1) {
            fail("a word stored across two blocks did not read back");
        }
    }
    SAY("ramtouch: five blocks committed by a stp, an ldp, a load into its base and a "
        "store across two\n");
}

/* A child of that entry, its SEND end of a fresh Channel with its first
 * message: whether it sent a byte before the Channel closed with it. */
static int spawn(uint64_t entry) {
    int64_t s;
    int64_t r = cell_channel_create(SYS_CHANNEL_DEPTH, SYS_RIGHT_RECV, SYS_RIGHT_SEND, &s);
    if (r <= 0 || s <= 0) {
        fail("a Channel for a child");
    }
    int64_t cell = cell_spawn(entry, NULL, 0, &s, 1);
    if (cell <= 0) {
        fail("a child's spawn");
    }
    cell_msg_recv(r, 2);
    int ran = 0;
    for (;;) { /* a byte if the child went on, then CLOSED when its SEND end went with it */
        const struct sys_event* e = cell_event_wait();
        /* The child's STARTED and ENDED, on its Cell handle, let go. */
        if (e->kind == SYS_EVENT_STARTED || e->kind == SYS_EVENT_ENDED) {
            cell_event_done();
            continue;
        }
        int closed = e->kind == SYS_EVENT_CLOSED;
        if (e->endpoint != (uint64_t)r || (!closed && e->kind != SYS_EVENT_MESSAGE)) {
            fail("an event from a child");
        }
        ran |= !closed;
        cell_event_done();
        if (closed) {
            break;
        }
    }
    if (cell_cap_drop(cell) != 0 || cell_cap_drop(r) != 0) {
        fail("a child's handles dropped");
    }
    return ran;
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry != 0) {
        child(boot->entry);
    }
    /* Blocks 32, 33, 100 and 450 by a store, 200 by a load first. */
    static const uint64_t stored[4] = {
        64 * RAM_MIB, 66 * RAM_MIB + 4096, 200 * RAM_MIB + 12345, 900 * RAM_MIB
    };
    for (uint64_t i = 0; i < 4; i++) {
        *(volatile uint8_t*)(uintptr_t)(SYS_CELL_RAM_IPA + stored[i]) = (uint8_t)(i + 1);
    }
    volatile uint8_t* loaded = (volatile uint8_t*)(uintptr_t)(SYS_CELL_RAM_IPA + 400 * RAM_MIB);
    if (*loaded != 0) {
        fail("a block's first load did not read zero");
    }
    *loaded = 9;
    for (uint64_t i = 0; i < 4; i++) {
        if (*(volatile uint8_t*)(uintptr_t)(SYS_CELL_RAM_IPA + stored[i]) != i + 1) {
            fail("a stored byte did not read back");
        }
    }
    if (*loaded != 9) {
        fail("the byte stored after a load did not read back");
    }
    SAY("ramtouch: five blocks past the start's committed at their first touch\n");
    forms();

    if (hcall(SYS_OP_WRITE, SYS_CELL_RAM_IPA + 300 * RAM_MIB, 4, 0, 0, 0, 0) != SYS_E_BOUNDS) {
        fail("a WRITE from a block never touched was not SYS_E_BOUNDS");
    }
    if (hcall(SYS_OP_WRITE, SYS_CELL_RAM_IPA + 902 * RAM_MIB - 2, 4, 0, 0, 0, 0) != SYS_E_BOUNDS) {
        fail("a WRITE into a block never touched was not SYS_E_BOUNDS");
    }
    static const char line[] = "ramtouch: a WRITE from a block a first touch committed\n";
    char*             at = (char*)(uintptr_t)(SYS_CELL_RAM_IPA + 200 * RAM_MIB);
    for (uint64_t i = 0; i < sizeof line - 1; i++) {
        at[i] = line[i];
    }
    if (hcall(SYS_OP_WRITE, (uint64_t)(uintptr_t)at, sizeof line - 1, 0, 0, 0, 0)
        != (int64_t)(sizeof line - 1))
    {
        fail("a WRITE from a block a first touch committed");
    }

    if (spawn(1)) {
        fail("entry 1 went on past the guard");
    }
    if (spawn(2)) {
        fail("entry 2 went on past its jump");
    }
    if (spawn(3) || spawn(4)) {
        fail("a stack grew past its slot's share");
    }
    SAY("ramtouch: ok\n");
    cell_exit(0);
}
