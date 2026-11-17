/* tests/large: a large Memory object, and what the cells beside it wait
 * (cell/sys.h, SYS_MEMORY_SIZE_MAX; sv/cell.c, "A large mapping's end,
 * ahead of its op"). An object of a block or more is a mapping of sv's
 * own, as large as its slot's share and the machine's room hold, and the
 * end of a cell's mapping of it is the host's work by what the cell
 * touched, 40 to 110 ms a GiB, which sv does with its lock given up.
 *
 * Entry 0 finds the largest object its share holds, a power of two from
 * 16 GiB down, and runs three cells, one after another, each in the slot
 * the last one left, timing its own turns while each works, a NOP round
 * trip and what it takes from its queue:
 *   1. makes the object, maps it, finds it zero, stores a word in every
 *      page and reads every word back, then drops it;
 *   2. the same, and sends it to entry 0 in place of the drop, which
 *      maps it, reads every page and drops it;
 *   3. the same, then a send that is refused, after which its mapping is
 *      where it was with every word in it, and exits with it mapped.
 * Each cell also stores into a record of the heap it shares with entry 0
 * and says so right before its mapping's end, and entry 0 commits the
 * heap at that moment: the commit closes the cell's window while the
 * cell's VM is busy, sv settles it afterwards, and the cell's next store
 * to the record must open it again. sv's "pool" line at the end counts
 * the windows settled so, 2 or 3 a run: whether a commit falls inside an
 * end is a matter of microseconds, which the test does not check.
 *
 * What it checks of the lock: each cell says when its mapping's end is
 * over, before anything else, and entry 0 counts the round trips it made
 * between the two notes. An end in the hold of the lock lets it make
 * none, since its doorbell waits for the lock; with the lock given up it
 * makes one every 30 to 100 us for as long as the end takes, 5 to 22 ms
 * for 128 MiB. Fewer than 16 has the cell run once more, since a busy
 * Mac that takes entry 0's thread for those milliseconds gives the same
 * count; fewer than 16 twice is the test's failure, an end in the hold
 * being so every time. And a turn of 500 ms or more: an end in the hold
 * is 0.6 to 1.8 s for 16 GiB.
 *
 * What it shows and does not check: the longest turn. Under the Mac's
 * nested virtualization every cell stops once at each end of a mapping
 * this size, about 4 ms for 128 MiB and 34 ms a GiB
 * (docs/measurements/memory-large.md), and the turn is timed whole so
 * that the stop is in it wherever it finds entry 0, in its commit as in
 * a NOP.
 *
 *   ./run.sh incognito=1 _build/tests/large.bin
 * makes an object of 128 MiB on the usual 2,048 MiB, whose shares are
 * 220 MiB. For one of 16 GiB, a machine and a share that hold it:
 *   ./run.sh incognito=1 agent=1 gateway=0 mem=40000 _build/apps/gateway.bin
 *   _build/garden load -w 200 _build/tests/large.bin ram=20000
 *   _build/garden halt */
#include "cell/cell.h"

#define PAGE  SYS_PAGE_SIZE
#define WORDS (PAGE / sizeof(uint64_t))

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

/* ticks in microseconds, without overflowing 64 bits. */
static uint64_t us(uint64_t t) {
    return (t / freq) * 1000000u + ((t % freq) * 1000000u) / freq;
}

static _Noreturn void fail(const char* what) {
    put_str("large: FAILED: ");
    put_str(what);
    put_str("\n");
    cell_exit(1);
}

/* The record the cells share: a word for each entry, in the heap. */
static volatile uint64_t* record(void) {
    volatile uint64_t* r = cell_root();
    if (r == NULL) {
        r = cell_set_root(cell_palloc(4 * sizeof(uint64_t)));
    }
    return r;
}

static uint64_t word(uint64_t page, uint64_t size) {
    return (page + 1) * 0x9E3779B97F4A7C15u ^ size;
}

/* Every page's word against what was stored. */
static void verify(const volatile uint64_t* p, uint64_t size) {
    for (uint64_t page = 0; page < size / PAGE; page++) {
        if (p[page * WORDS] != word(page, size)) {
            fail("a page's word read back wrong");
        }
    }
}

static void say(int64_t out, char what) {
    if (cell_msg_send(out, &what, 1, NULL, 0, 0) < 0) {
        fail("a cell's note to entry 0");
    }
}

/* Entries 1, 2 and 3. */
static _Noreturn void work(uint64_t entry) {
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->ncaps != 1 || e->size != sizeof(uint64_t)) {
        fail("a cell's first message");
    }
    int64_t  out = (int64_t)e->caps[0];
    uint64_t size;
    __builtin_memcpy(&size, e->payload, sizeof size);
    cell_event_done();

    uint64_t           t0 = cell_ticks();
    int64_t            h = cell_mem_create(size);
    uint64_t           t1 = cell_ticks();
    volatile uint64_t* p = cell_mem_map(h, NULL);
    uint64_t           t2 = cell_ticks();
    if (h <= 0 || p == NULL) {
        fail("the object was not made and mapped");
    }
    if ((uint64_t)(uintptr_t)p % SYS_BLOCK_SIZE != 0) {
        fail("the object is not mapped on a block");
    }
    for (uint64_t page = 0; page < size / PAGE; page++) {
        if (p[page * WORDS] != 0) {
            fail("a new object is not zero");
        }
        p[page * WORDS] = word(page, size);
    }
    uint64_t t3 = cell_ticks();
    verify(p, size);
    uint64_t t4 = cell_ticks();

    volatile uint64_t* r = record();
    r[entry] = size; /* the heap's window is open now */
    say(out, 'd');   /* entry 0 commits the heap, which closes it, while the mapping ends */
    uint64_t t5 = cell_ticks();
    int64_t  result = 0;
    if (entry == 1) {
        result = cell_cap_drop(h);
    } else if (entry == 2) {
        result = cell_msg_send(out, "k", 1, &h, 1, 0);
    } else {
        /* A send nobody can take: a Channel of depth 0 whose receiver, this
         * cell, has no credit, asked for now. */
        int64_t s;
        int64_t recv = cell_channel_create(0, SYS_RIGHT_RECV, SYS_RIGHT_SEND, &s);
        if (recv <= 0
            || hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)recv, 0, 0, 0, 0, 0) != 0)
        {
            fail("the Channel of the refused send");
        }
        t5 = cell_ticks();
        result = cell_msg_send(s, "n", 1, &h, 1, SYS_MSG_NOW);
        if (result != SYS_E_FULL) {
            fail("the send that nobody can take was not refused");
        }
        result = 0;
    }
    uint64_t t6 = cell_ticks();
    say(out, 'x'); /* the end is over: before anything else, for entry 0's count */
    if (result != 0) {
        fail("the mapping's end");
    }
    r[entry] = size + 1; /* a store to the window the commit closed */
    if (entry == 3) {
        if (cell_mem_map(h, NULL) != (void*)p) {
            fail("after a refused send the object is mapped elsewhere");
        }
        verify(p, size);
    }
    put_str("large: cell ");
    put_u64(entry);
    put_str(": made in ");
    put_u64(us(t1 - t0));
    put_str(" us, mapped in ");
    put_u64(us(t2 - t1));
    put_str(" us, a word a page stored in ");
    put_u64(us(t3 - t2) / 1000);
    put_str(" ms and read back in ");
    put_u64(us(t4 - t3) / 1000);
    put_str(
        entry == 1   ? " ms, dropped in "
        : entry == 2 ? " ms, sent in "
                     : " ms, a send refused in ");
    put_u64(us(t6 - t5));
    put_str(" us\n");
    cell_exit(0); /* entry 3 with the object mapped */
}

/* The largest object the share holds, a power of two from 16 GiB down. */
static uint64_t largest(void) {
    for (uint64_t size = SYS_U64(16) << 30; size >= 16 * SYS_BLOCK_SIZE; size /= 2) {
        int64_t h = cell_mem_create(size);
        if (h > 0) {
            if (cell_cap_drop(h) != 0) {
                fail("the drop of an object nothing mapped");
            }
            return size;
        }
        if (h != SYS_E_FULL) {
            fail("MEM_CREATE refused with another error than SYS_E_FULL");
        }
    }
    fail("the share holds no object of 32 MiB");
}

/* One cell of entry, and entry 0's round trips beside it: how many of
 * them it made while the cell's mapping ended. */
static uint64_t beside(uint64_t entry, uint64_t size, int64_t heap) {
    int64_t s;
    int64_t recv = cell_channel_create(SYS_CHANNEL_DEPTH, SYS_RIGHT_RECV, SYS_RIGHT_SEND, &s);
    if (recv <= 0) {
        fail("entry 0's Channel");
    }
    record()[entry] = 0; /* a second cell of the entry stores its own words */
    int64_t cell = cell_spawn(entry, &size, sizeof size, &s, 1);
    if (cell <= 0) {
        fail("a SPAWN");
    }
    uint64_t trips = 0, longest = 0, at_end = 0, during = 0;
    int64_t  object = 0;
    int      ended = 0, done = 0, ending = 0;
    uint64_t start = cell_ticks();
    uint64_t last = start;
    while (!ended) { /* Bound: the cell's end */
        (void)hcall(SYS_OP_NOP, 0, 0, 0, 0, 0, 0);
        /* A turn, timed whole: from the last one's NOP to this one's,
         * with whatever the last one took from the queue, the commit
         * too. Whatever stops this cell falls into a turn, in a call or
         * between two. */
        uint64_t now = cell_ticks();
        uint64_t d = now - last;
        last = now;
        trips++;
        during += (uint64_t)(ending && !done);
        if (d > longest) {
            longest = d;
            at_end = ending;
        }
        const struct sys_event* e = cell_event_next();
        if (e == NULL) {
            continue;
        }
        if (e->kind == SYS_EVENT_ENDED) {
            ended = 1;
        } else if (e->kind == SYS_EVENT_MESSAGE && e->size == 1 && e->payload[0] == 'd') {
            ending = 1;
            /* The cell stored into the heap and its mapping ends now.
             * Without SYNC: the commit is over in a fraction of the end,
             * and its COMMITTED comes as an event, let go below. */
            if (cell_commit(&heap, 1, 0) <= 0) {
                fail("entry 0's commit of the heap");
            }
        } else if (e->kind == SYS_EVENT_MESSAGE && e->size == 1 && e->payload[0] == 'k') {
            if (e->ncaps != 1) {
                fail("the object did not come with its message");
            }
            object = (int64_t)e->caps[0];
        } else if (e->kind == SYS_EVENT_MESSAGE && e->size == 1 && e->payload[0] == 'x') {
            done = 1;
        }
        cell_event_done();
    }
    uint64_t took = cell_ticks() - start;
    if (!done) {
        fail("a cell ended before it was done");
    }
    if (record()[entry] != size + 1) {
        fail("the cell's last store to the heap is not there");
    }
    put_str("large: beside cell ");
    put_u64(entry);
    put_str(": ");
    put_u64(trips);
    put_str(" round trips in ");
    put_u64(us(took) / 1000);
    put_str(" ms, the longest turn ");
    put_u64(us(longest));
    put_str(at_end ? " us, after the cell said its mapping ends; " : " us, before that; ");
    put_u64(during);
    put_str(" while the mapping ended\n");
    if (us(longest) >= 500000) {
        fail("a turn of 500 ms or more beside a large mapping");
    }
    if (entry == 2) {
        if (object <= 0) {
            fail("the object never came");
        }
        uint64_t                 t0 = cell_ticks();
        const volatile uint64_t* p = cell_mem_map(object, NULL);
        if (p == NULL) {
            fail("the map of the object that came");
        }
        verify(p, size);
        uint64_t t1 = cell_ticks();
        if (cell_cap_drop(object) != 0) {
            fail("the drop of the object that came");
        }
        put_str("large: the object that came: mapped and every page read in ");
        put_u64(us(t1 - t0) / 1000);
        put_str(" ms, dropped in ");
        put_u64(us(cell_ticks() - t1));
        put_str(" us\n");
    }
    (void)cell_cap_drop(cell);
    (void)cell_cap_drop(recv);
    return during;
}

void cell_main(const struct sys_boot_info* boot) {
    freq = cell_ticks_per_second();
    if (boot->entry != 0) {
        work(boot->entry);
    }
    (void)record();
    uint64_t size = largest();
    put_str("large: an object of ");
    put_u64(size >> 20);
    put_str(" MiB is the largest of a power of two that the share holds\n");
    int64_t heap = (int64_t)boot->heap;
    for (uint64_t entry = 1; entry <= 3; entry++) {
        uint64_t during = beside(entry, size, heap);
        if (during < 16) {
            put_str(
                "large: fewer than 16 round trips while that mapping ended: the cell once more\n");
            during = beside(entry, size, heap);
        }
        if (during < 16) {
            fail(
                "entry 0's doorbell waited through a mapping's end, twice: fewer than 16 round "
                "trips in each");
        }
    }
    put_str("large: ok\n");
    cell_exit(0);
}
