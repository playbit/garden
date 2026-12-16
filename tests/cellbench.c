/* A two-cell request/reply, commit and unmap benchmark. The peer samples the counter
 * without a doorbell from before the drop until after it. All messages and
 * result buffers passed to Bedrock live on the cell stack. */
#include "cell/cell.h"

#define ROUNDS 1000
#define BLOCKS 32
#define MIB    (UINT64_C(1) << 20)
struct monitor {
    _Atomic uint32_t arm, begin, end;
};
struct feedback {
    _Atomic uint32_t ready;
    uint64_t         gap, samples, elapsed;
};
static void result(const char* name, uint64_t n) {
    char     line[100], digits[20];
    unsigned len = 0, count = 0;
    while (*name) {
        line[len++] = *name++;
    }
    line[len++] = '=';
    do {
        digits[count++] = (char)('0' + n % 10);
        n /= 10;
    } while (n);
    while (count) {
        line[len++] = digits[--count];
    }
    line[len++] = '\n';
    cell_write(line, len);
}

static void checked(int ok, unsigned line) {
    if (!ok) {
        result("failed_at_line", line);
        cell_exit(1);
    }
}
#define check(ok) checked((ok), __LINE__)

static uint64_t ns(uint64_t ticks) {
    return ticks * UINT64_C(1000000000) / cell_ticks_per_second();
}

static uint64_t receive(int64_t* cap) {
    const struct sys_event* e = cell_event_wait();
    check(e->kind == SYS_EVENT_MESSAGE && e->size == 8 && e->ncaps == (cap != NULL));
    uint64_t n;
    __builtin_memcpy(&n, e->payload, sizeof n);
    if (cap) {
        *cap = (int64_t)e->caps[0];
    }
    cell_event_done();
    return n;
}

static void wait_flag(_Atomic uint32_t* flag, uint32_t value) {
    uint64_t deadline = cell_ticks() + 5 * cell_ticks_per_second();
    while (*flag != value) {
        check(cell_ticks() < deadline);
    }
}

static void peer_run(int64_t ep) {
    cell_msg_recv(ep, 1);
    check(receive(NULL) == 0);
    for (uint64_t seq = 0; seq < ROUNDS; seq++) {
        cell_msg_recv(ep, 1);
        check(cell_msg_send_wait(ep, &seq, sizeof seq, NULL, 0, 0) == 0);
        check(receive(NULL) == seq + 1);
    }
    uint64_t seq = ROUNDS;
    cell_msg_recv(ep, 1);
    check(cell_msg_send_wait(ep, &seq, sizeof seq, NULL, 0, 0) == 0);
    int64_t cap;
    check(receive(&cap) == 0);
    struct monitor* m = cell_mem_map(cap, NULL);
    check(m != NULL);
    int64_t          report = cell_mem_create(SYS_BLOCK_SIZE);
    struct feedback* f = cell_mem_map(report, NULL);
    int64_t          copy = cell_cap_clone(report, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    uint64_t         greeting = 0;
    cell_msg_recv(ep, 2); /* one start per mapping size */
    check(f && copy > 0 && cell_msg_send_wait(ep, &greeting, 8, &copy, 1, 0) == 0);
    for (uint32_t phase = 1; phase <= 4; phase++) {
        if (phase % 2 == 1) {
            check(receive(NULL) == ROUNDS + phase);
        }
        wait_flag(&m->arm, phase);
        uint64_t first = 0, max = 0, count = 0;
        uint64_t prev = cell_ticks(), deadline = prev + 5 * cell_ticks_per_second();
        f->ready = phase;
        for (;;) {
            uint32_t active = m->begin;
            uint32_t ended = m->end;
            uint64_t now = cell_ticks();
            check(now < deadline);
            if (active == phase || ended == phase) {
                if (!count) {
                    first = prev;
                }
                if (now - prev > max) {
                    max = now - prev;
                }
                count++;
            }
            prev = now;
            if (ended == phase) {
                break;
            }
        }
        f->gap = max;
        f->samples = count;
        f->elapsed = prev - first;
        f->ready = phase + 4;
    }
    uint64_t done = ROUNDS + 2;
    check(cell_msg_send(ep, &done, sizeof done, NULL, 0, 0) == 0);
}

static void writes(int64_t space) {
    check(cell_space_grow(space, BLOCKS - 1) == BLOCKS);
    volatile uint64_t* p = cell_space_map(space, 0, BLOCKS);
    check((uintptr_t)p >= SYS_SPACE_VA && (uintptr_t)p - SYS_SPACE_VA < (UINT64_C(1) << 40));
    for (uint64_t i = 0; i < BLOCKS * SYS_BLOCK_SIZE / 8; i++) {
        p[i] = i + 1;
    }
    check(cell_commit(&space, 1, SYS_COMMIT_SYNC) > 0);
    uint64_t start = cell_ticks();
    for (unsigned i = 0; i < BLOCKS; i++) {
        p[i * (SYS_BLOCK_SIZE / 8)] = i + 2;
    }
    uint64_t elapsed = cell_ticks() - start;
    for (unsigned i = 0; i < BLOCKS; i++) {
        check(p[i * (SYS_BLOCK_SIZE / 8)] == i + 2);
    }
    check(cell_commit(&space, 1, SYS_COMMIT_SYNC) > 0);
    result("first_write_ns", ns(elapsed) / BLOCKS);
}

static void unmap(
    int64_t ep, struct monitor* m, struct feedback* f, uint64_t size, uint32_t phase0) {
    int64_t h = cell_mem_create(size);
    check(h > 0);
    volatile uint64_t* p = cell_mem_map(h, NULL);
    check(p != NULL);
    for (uint64_t i = 0; i < size / 8; i += SYS_PAGE_SIZE / 8) {
        p[i] = i + 1;
    }
    for (uint64_t i = 0; i < size / 8; i += SYS_PAGE_SIZE / 8) {
        check(p[i] == i + 1);
    }
    /* Keep the backing pages alive across the timed revocation. */
    int64_t keep = cell_cap_clone(h, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    check(keep > 0);
    uint64_t seq = ROUNDS + phase0;
    check(cell_msg_send(ep, &seq, sizeof seq, NULL, 0, 0) == 0);
    uint64_t elapsed = 0;
    result("size_mib", size / MIB);
    uint64_t control_ticks = 0;
    for (uint32_t phase = phase0; phase < phase0 + 2; phase++) {
        m->arm = phase;
        wait_flag(&f->ready, phase);
        m->begin = phase;
        uint64_t start = cell_ticks();
        if (phase == phase0) {
            check(cell_cap_drop(h) == 0);
            elapsed = cell_ticks() - start;
        } else {
            while (cell_ticks() - start < control_ticks) {}
        }
        m->end = phase;
        wait_flag(&f->ready, phase + 4);
        control_ticks = f->elapsed;
        result(phase == phase0 ? "drop_neighbor_gap_ns" : "control_neighbor_gap_ns", ns(f->gap));
        result(phase == phase0 ? "drop_samples" : "control_samples", f->samples);
    }
    result("drop_ns", ns(elapsed));
    volatile uint64_t* kept = cell_mem_map(keep, NULL);
    check(kept != NULL);
    for (uint64_t i = 0; i < size / 8; i += SYS_PAGE_SIZE / 8)
        check(kept[i] == i + 1);
    check(cell_cap_drop(keep) == 0);
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        const struct sys_event* e = cell_event_wait();
        check(e->kind == SYS_EVENT_MESSAGE && e->ncaps == 1);
        int64_t ep = (int64_t)e->caps[0];
        cell_event_done();
        peer_run(ep);
        return;
    }
    uint64_t** root = cell_root();
    if (root != NULL) {
        check((uintptr_t)root >= SYS_HEAP_VA && (uintptr_t)root < SYS_SPACE_VA);
        check((uintptr_t)*root == (uintptr_t)root + 16 && **root == 0x1234abcd);
        volatile uint64_t* p = cell_space_map((int64_t)boot->store, 0, BLOCKS);
        check(p != NULL);
        for (uint64_t i = 0; i < BLOCKS * SYS_BLOCK_SIZE / 8; i++) {
            uint64_t block = i / (SYS_BLOCK_SIZE / 8);
            check(p[i] == (i % (SYS_BLOCK_SIZE / 8) ? i + 1 : block + 2));
        }
        result("reopened_ok", 1);
        return;
    }
    root = cell_palloc(sizeof *root);
    *root = cell_palloc(sizeof **root);
    **root = 0x1234abcd;
    check(cell_set_root(root) == root);
    int64_t heap = (int64_t)boot->heap;
    check(cell_commit(&heap, 1, SYS_COMMIT_SYNC) > 0);
    int64_t  far;
    uint32_t both = SYS_RIGHT_SEND | SYS_RIGHT_RECV;
    int64_t  ep = cell_channel_create(
        SYS_CHANNEL_DEPTH, both | SYS_RIGHT_DELEGATE, both | SYS_RIGHT_DELEGATE, &far);
    check(ep > 0 && cell_fork(1, NULL, 0, &far, 1) > 0);
    const struct sys_event* started = cell_event_wait();
    check(started->kind == SYS_EVENT_READY);
    cell_event_done();
    uint64_t seq = 0;
    cell_msg_recv(ep, 1);
    check(cell_msg_send_wait(ep, &seq, sizeof seq, NULL, 0, 0) == 0);
    check(receive(NULL) == 0);
    uint64_t start = cell_ticks();
    for (seq = 1; seq <= ROUNDS; seq++) {
        cell_msg_recv(ep, 1);
        check(cell_msg_send_wait(ep, &seq, sizeof seq, NULL, 0, 0) == 0);
        check(receive(NULL) == seq);
    }
    result("reply_ns", ns(cell_ticks() - start) / ROUNDS);
    writes((int64_t)boot->store);
    int64_t cap = cell_mem_create(SYS_BLOCK_SIZE);
    check(cap > 0);
    struct monitor* m = cell_mem_map(cap, NULL);
    check(m != NULL);
    int64_t clone = cell_cap_clone(cap, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    seq = 0;
    cell_msg_recv(ep, 1);
    check(clone > 0 && cell_msg_send_wait(ep, &seq, sizeof seq, &clone, 1, 0) == 0);
    int64_t report;
    check(receive(&report) == 0);
    struct feedback* f = cell_mem_map(report, NULL);
    check(f != NULL);
    cell_msg_recv(ep, 1);
    unmap(ep, m, f, 128 * MIB, 1);
    unmap(ep, m, f, 1024 * MIB, 3);
    check(receive(NULL) == ROUNDS + 2);
    result("bench_ok", 1);
}
