/* tests/ramtouch: a cell's RAM past the blocks its start committed is
 * committed a unit at the cell's first touch of it, and only the unit after
 * the last one committed (cell/sys.h, SYS_CELL_RAM_SIZE). Entry 0 touches
 * the blocks after its start's one after another: two by a store, a third
 * by a load before it stores there, and reads all three back; then three
 * more by forms the host does not decode or that write their address
 * register, a pair stored with a pre-index, a pair loaded and a load into
 * its own base, and a seventh by a word stored across its boundary from
 * the block before, and reads those back. It asks Bedrock to WRITE from a block
 * it never touched and from a range that runs into one, each SYS_E_BOUNDS,
 * then from a block it touched, which is written. Then it spawns six
 * children, each of which does one thing no cell may: entry 1 stores into
 * the guard below its native stack, and entry 2 jumps into a block of RAM
 * it never touched. Entries 3 and 4 grow data stack 0 until Bedrock refuses
 * backing for its page directory or data, or another stack alias. Entry 5
 * stores 64 MiB past the last block its RAM has. Entry 6 passes an alignment
 * fault record at an address that already has backing. Each child reports its
 * fault and ends. Entry 0 hears the close of the Channel whose SEND end
 * the child was given; the run
 * goes on, and entry 0 says ok and exits 0.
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
 * hands out its pages from the lowest up to RAM's end, which is a block's
 * boundary, stepping over one whole block, the boot state's, and has been
 * given none back (cell/stack.c). So the pages it has left, less whole
 * blocks, are the pages from the next one to its block's end. */
static uint64_t pool_next_in_block(void) {
    const uint64_t block = SYS_BLOCK_SIZE / SYS_PAGE_SIZE;
    return (block - cell_pool_free() % block) % block;
}

/* The first block of RAM the start did not commit: the binary's word
 * (cell/sys.h, SYS_BINARY_RAM), the unit a first touch may commit next. */
static uint64_t next_block(void) {
    return *(const volatile uint64_t*)(uintptr_t)(SYS_CELL_RAM_IPA + SYS_BINARY_RAM);
}

static uint64_t block_ipa(uint64_t block) {
    return SYS_CELL_RAM_IPA + block * SYS_BLOCK_SIZE;
}

/* Request the last two usable stack pages from the last page of one RAM
 * unit. Only one fits in that unit; the other can be granted separately. */
static void grant_edge(uint64_t first) {
    uint64_t va = SYS_DATA_STACK_VA + SYS_DATA_STACK_SIZE - 2 * SYS_PAGE_SIZE;
    uint64_t backing = block_ipa(first + 1) - SYS_PAGE_SIZE;
    if (hcall(SYS_OP_STACK_MAP, va + SYS_PAGE_SIZE, backing, 2, 0, 0, 0) != SYS_E_BOUNDS) {
        fail("a stack grant crossing the guard was not refused");
    }
    if (hcall(SYS_OP_STACK_MAP, va, backing, 2, 0, 0, 0) != 1
        || hcall(SYS_OP_STACK_MAP, va + SYS_PAGE_SIZE, backing + SYS_PAGE_SIZE, 1, 0, 0, 0) != 1)
    {
        fail("a short grant at the RAM unit boundary");
    }
    volatile uint8_t* stack = (volatile uint8_t*)(uintptr_t)va;
    volatile uint8_t* ram = (volatile uint8_t*)(uintptr_t)backing;
    stack[0] = 8;
    stack[SYS_PAGE_SIZE] = 9;
    if (hcall(SYS_OP_STACK_UNMAP, va + SYS_PAGE_SIZE, SYS_PAGE_SIZE, 0, 0, 0, 0) != 0
        || stack[0] != 8 || ram[0] != 8 || ram[SYS_PAGE_SIZE] != 9
        || hcall(SYS_OP_STACK_UNMAP, va, SYS_PAGE_SIZE, 0, 0, 0, 0) != 0)
    {
        fail("the stack grants did not preserve the backing or retained page");
    }
}

/* Entries 3 and 4: stack 0 grown a page at a time, until Bedrock refuses. A
 * page of a 2 MiB region of the stack whose directory exists takes one
 * page of the pool; the region's first takes two, its directory first. Entry
 * 3 opens a region exactly where the pool's next page begins a block, so
 * that every fresh block's first page is a directory; entry 4 never there, so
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

/* The selected fault, then a byte to the parent if the cell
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
        SAY("ramtouch: entry 3 grows a stack, each fresh block first a directory's\n");
        /* Terminal diagnostics and PANIC must leave this send unserved. */
        hcall_push(SYS_OP_MSG_SEND, (uint64_t)out, (uint64_t)(uintptr_t)"x", 1, 0, 0, 0);
        grow(entry);
    } else if (entry == 4) {
        SAY("ramtouch: entry 4 grows a stack, each fresh block first the stack's\n");
        grow(entry);
    } else if (entry == 5) {
        SAY("ramtouch: entry 5 stores 64 MiB past the last block its RAM has\n");
        *(volatile uint8_t*)(uintptr_t)(block_ipa(next_block()) + 64 * RAM_MIB) = 1;
    } else {
        SAY("ramtouch: entry 6 reports an alignment fault inside committed RAM\n");
        const struct sys_fault alignment = {
            .esr = UINT64_C(0x92000021), /* EL0 data abort, DFSC alignment fault */
            .far = SYS_CELL_RAM_IPA + 1,
        };
        cell_handle_fault(&alignment);
    }
    (void)cell_msg_send(out, "", 1, NULL, 0, 0);
    fail("a child went on");
}

/* The three blocks from first, each first touched by an access the host
 * does not decode or one that writes its address register, then read back:
 * a pair stored with a pre-index, a pair loaded, a load into its own base.
 * Then the block after them, first touched by a word stored across its
 * boundary from the third, whose first bytes are in a block committed. */
static void forms(uint64_t first) {
    uint64_t a = block_ipa(first) + 16;
    uint64_t one = 1;
    uint64_t two = 2;
    __asm__ volatile("stp %1, %2, [%0, #-16]!" : "+r"(a) : "r"(one), "r"(two) : "memory");
    volatile uint64_t* pair = (volatile uint64_t*)(uintptr_t)block_ipa(first);
    if (a != (uint64_t)(uintptr_t)pair || pair[0] != 1 || pair[1] != 2) {
        fail("a pair stored with a pre-index");
    }
    uint64_t x = 1;
    uint64_t y = 1;
    uint64_t b = block_ipa(first + 1) + 4096;
    __asm__ volatile("ldp %0, %1, [%2]" : "=&r"(x), "=&r"(y) : "r"(b) : "memory");
    uint64_t c = block_ipa(first + 2) + 8192;
    __asm__ volatile("ldr %0, [%0]" : "+r"(c) : : "memory");
    if (x != 0 || y != 0 || c != 0) {
        fail("a pair loaded, or a load into its base, did not read zero");
    }
    uint64_t across = block_ipa(first + 3) - 4;
    uint64_t word = 0x0807060504030201;
    __asm__ volatile("str %1, [%0]" : : "r"(across), "r"(word) : "memory");
    volatile uint8_t* bytes = (volatile uint8_t*)(uintptr_t)across;
    for (uint64_t i = 0; i < 8; i++) {
        if (bytes[i] != i + 1) {
            fail("a word stored across two blocks did not read back");
        }
    }
    SAY("ramtouch: four more committed by a stp, an ldp, a load into its base and a store "
        "across a block's end\n");
}

/* A child of that entry, its SEND end of a fresh Channel with its first
 * message: whether it sent a byte before the Channel closed with it. */
static int spawn(uint64_t entry) {
    int64_t s;
    int64_t r = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &s);
    if (r <= 0 || s <= 0) {
        fail("a Channel for a child");
    }
    int64_t cell = cell_fork(entry, NULL, 0, &s, 1);
    if (cell <= 0) {
        fail("a child's spawn");
    }
    cell_msg_recv(r, 2);
    int ran = 0;
    for (;;) { /* a byte if the child went on, then CLOSED when its SEND end went with it */
        const struct sys_event* e = cell_event_wait();
        /* The child's READY and ENDED, on its Cell handle, let go. */
        if (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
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
    /* The blocks after the start's, in order: two by a store, the third
     * by a load first. */
    const uint64_t    first = next_block();
    volatile uint8_t* one = (volatile uint8_t*)(uintptr_t)block_ipa(first);
    volatile uint8_t* two = (volatile uint8_t*)(uintptr_t)(block_ipa(first + 1) + 4096);
    volatile uint8_t* loaded = (volatile uint8_t*)(uintptr_t)(block_ipa(first + 2) + 12345);
    *one = 1;
    *two = 2;
    if (*loaded != 0) {
        fail("a block's first load did not read zero");
    }
    *loaded = 9;
    if (*one != 1 || *two != 2) {
        fail("a stored byte did not read back");
    }
    if (*loaded != 9) {
        fail("the byte stored after a load did not read back");
    }
    SAY("ramtouch: three blocks past the start's committed at their first touch, in order\n");
    forms(first + 3);

    /* Blocks first to first + 6 are committed now; first + 7 is the next. */
    if (hcall(SYS_OP_WRITE, block_ipa(first + 100), 4, 0, 0, 0, 0) != SYS_E_BOUNDS) {
        fail("a WRITE from a block never touched was not SYS_E_BOUNDS");
    }
    if (hcall(SYS_OP_WRITE, block_ipa(first + 7) - 2, 4, 0, 0, 0, 0) != SYS_E_BOUNDS) {
        fail("a WRITE into a block never touched was not SYS_E_BOUNDS");
    }
    static const char line[] = "ramtouch: a WRITE from a block a first touch committed\n";
    char*             at = (char*)(uintptr_t)block_ipa(first + 2);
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
    if (spawn(5)) {
        fail("entry 5 went on past its stray store");
    }
    if (spawn(6)) {
        fail("an alignment fault was retried");
    }
    grant_edge(first);
    SAY("ramtouch: ok\n");
    cell_exit(0);
}
