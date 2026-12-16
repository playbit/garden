/* tests/churn: what a cell gives back is its to have again (bedrock/cap.h): an
 * object is freed when its last capability is destroyed, its memory and
 * its entry of the table the next object's, and a slot's share
 * (cell/sys.h, SYS_MEMORY_SIZE_MAX) counts only what is not freed. Passes
 * 3 to 6 make and drop more than the share holds at once, some 880 MiB of
 * a machine of 2,048:
 *   1. 2,000 objects of 64 KiB, each mapped, found zero, written and
 *      dropped: a freed object's bytes are not the next one's;
 *   2. 16 of 4 MiB the same way, each a mapping of Bedrock's own that goes
 *      back to the host;
 *   3. 2,000 of 1 MiB, 2 GiB through a share of 880 MiB, timed;
 *   4. 8,000 Channels, 1,062 MiB of queues through it, timed;
 *   5. 1,000 cells spawned from this binary at entry 1, each saying a
 *      byte and ending, its Cell handle dropped: a megabyte of the share
 *      each while it lives, 1,000 MiB through it;
 *   6. 120 cells at entry 2, each of which makes two Channels, parks the
 *      RECV end of each in the other's queue with an object of 4 MiB
 *      beside it, and ends: nothing can take either queue, and Bedrock
 *      discards both where the cell ends (docs/mailbox.md 5), or the
 *      share these cells are charged to would hold more than 8 MiB for
 *      each, 960 MiB for the 120, and refuse one before the last.
 *   ./run.sh incognito=1 _build/tests/churn.bin */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void fail(const char* what, uint64_t at) {
    SAY("churn: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY(" at round ");
    put_u64(at);
    SAY("\n");
    cell_exit(1);
}

static uint64_t clock_ns(void) {
    return (uint64_t)hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
}

/* rounds objects of size, each mapped, every word found zero, every word
 * written, dropped. */
static void mapped(uint64_t size, uint64_t rounds) {
    for (uint64_t i = 0; i < rounds; i++) {
        int64_t h = cell_mem_create(size);
        if (h <= 0) {
            fail("MEM_CREATE refused", i);
        }
        volatile uint64_t* p = cell_mem_map(h, NULL);
        if (p == NULL) {
            fail("MEM_MAP refused", i);
        }
        for (uint64_t w = 0; w < size / 8; w++) {
            if (p[w] != 0) {
                fail("a new object is not zero", i);
            }
            p[w] = ~w;
        }
        if (cell_cap_drop(h) != 0) {
            fail("CAP_DROP refused", i);
        }
    }
}

static void said(const char* what, uint64_t rounds, uint64_t ns) {
    SAY("churn: ");
    put_u64(rounds);
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    put_u64(ns / rounds);
    SAY(" ns a round\n");
}

/* Entry 2: two Channels, each one's RECV end and 4 MiB in the other's
 * queue, the cell counted with no credit on both so that it takes neither
 * itself. 1 when both sends went. */
static int parked(void) {
    int64_t a1;
    int64_t b1;
    int64_t a0 = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &a1);
    int64_t b0 = cell_channel_create(
        1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &b1);
    int64_t m1 = cell_mem_create(4 * 1024 * 1024);
    int64_t m2 = cell_mem_create(4 * 1024 * 1024);
    if (a0 <= 0 || b0 <= 0 || m1 <= 0 || m2 <= 0) {
        return 0;
    }
    if (hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)a1, 0, 0, 0, 0, 0) != 0
        || hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)b1, 0, 0, 0, 0, 0) != 0)
    {
        return 0;
    }
    int64_t into_b[2] = { a1, m1 };
    int64_t into_a[2] = { b1, m2 };
    return cell_msg_send(b0, "a", 1, into_b, 2, 0) == 0
        && cell_msg_send(a0, "b", 1, into_a, 2, 0) == 0;
}

/* rounds cells of that entry, one after another: each says a byte, 'c'
 * when it did what it was to do, and its Cell handle is dropped. */
static void spawned(uint64_t entry, uint64_t rounds) {
    int64_t send;
    int64_t recv = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &send);
    if (recv <= 0) {
        fail("CHANNEL_CREATE refused", 0);
    }
    for (uint64_t i = 0; i < rounds; i++) {
        int64_t gift = cell_cap_clone(send, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
        if (gift <= 0) {
            fail("CAP_CLONE refused", i);
        }
        cell_msg_recv(recv, 1);
        int64_t child = SYS_E_FULL;
        /* A slot is free a moment after its cell's end. Bound: 10,000 tries. */
        for (uint32_t tries = 0; child == SYS_E_FULL && tries < 10000; tries++) {
            child = cell_fork(entry, NULL, 0, &gift, 1);
        }
        if (child <= 0) {
            fail("CELL_FORK refused", i);
        }
        const struct sys_event* e = cell_event_wait();
        /* A child's READY and ENDED, on its Cell handle, let go. */
        while (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
            cell_event_done();
            e = cell_event_wait();
        }
        if (e->kind != SYS_EVENT_MESSAGE || e->size != 1 || e->payload[0] != 'c') {
            fail("the child could not do its part", i);
        }
        cell_event_done();
        if (cell_cap_drop(child) != 0) {
            fail("the Cell handle's drop refused", i);
        }
    }
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry != 0) { /* a spawned child: a byte on the handle it was given */
        const struct sys_event* e = cell_event_wait();
        int64_t                 gift = e->ncaps == 1 ? (int64_t)e->caps[0] : 0;
        cell_event_done();
        const char* said = boot->entry == 1 || parked() ? "c" : "n";
        if (gift == 0 || cell_msg_send(gift, said, 1, NULL, 0, 0) < 0) {
            cell_exit(1);
        }
        cell_exit(0);
    }
    mapped(64 * 1024, 2000);
    SAY("churn: 2000 objects of 64 KiB, each zero when new\n");
    mapped(4 * 1024 * 1024, 16);
    SAY("churn: 16 objects of 4 MiB, each zero when new\n");
    uint64_t t0 = clock_ns();
    for (uint64_t i = 0; i < 2000; i++) {
        int64_t h = cell_mem_create(1024 * 1024);
        if (h <= 0 || cell_cap_drop(h) != 0) {
            fail("MEM_CREATE or CAP_DROP of 1 MiB refused", i);
        }
    }
    said(" objects of 1 MiB made and dropped, ", 2000, clock_ns() - t0);
    t0 = clock_ns();
    for (uint64_t i = 0; i < 8000; i++) {
        int64_t b;
        int64_t a = cell_channel_create(
            1, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &b);
        if (a <= 0 || cell_cap_drop(a) != 0 || cell_cap_drop(b) != 0) {
            fail("CHANNEL_CREATE or a CAP_DROP refused", i);
        }
    }
    said(" Channels made and dropped, ", 8000, clock_ns() - t0);
    spawned(1, 1000);
    SAY("churn: 1000 cells spawned and ended\n");
    spawned(2, 120);
    SAY("churn: 120 cells ended with two Channels parked in each other\n");
    SAY("churn: ok\n");
    cell_exit(0);
}
