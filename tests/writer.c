/* tests/writer: tests/race's partner (docs/m3.md 6). It opens the space
 * whose id arrives on the boot Channel, maps it whole, and fills it ROUNDS
 * times with a pattern that names the round in every word, while race
 * commits it; then it prints its rounds per second, tells race it is
 * done, and exits. Its first store to each block after every commit is an
 * exit that waits for the commit's hash and writes to finish, and not for
 * its flush (docs/m3.md 3, 4). */
#include "cell/cell.h"

#define SAY(s)      cell_write(s, sizeof s - 1)
#define RACE_BLOCKS 32   /* as tests/race */
#define ROUNDS      1000 /* three seconds: every one of race's commits finds it writing */
#define BLOCK_WORDS (SYS_BLOCK_SIZE / 8)

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void fail(const char* what) {
    SAY("writer: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t ep = (int64_t)boot->boot_cap;
    if (ep == 0) {
        fail("no boot Channel: run beside tests/race");
    }
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->size != 16) {
        fail("the id from race");
    }
    uint64_t id[2];
    memcpy(id, e->payload, sizeof id);
    cell_event_done();
    int64_t space = cell_space_open(id);
    if (space <= 0) {
        fail("SPACE_OPEN");
    }
    uint64_t* p = cell_space_map(space, 0, RACE_BLOCKS);
    if (p == NULL) {
        fail("SPACE_MAP");
    }
    uint64_t freq = cell_ticks_per_second();
    uint64_t t0 = cell_ticks();
    for (uint64_t round = 1; round <= ROUNDS; round++) {
        for (uint64_t i = 0; i < RACE_BLOCKS * BLOCK_WORDS; i++) {
            p[i] = (round << 32) | (i % BLOCK_WORDS);
        }
    }
    uint64_t ms = (cell_ticks() - t0) * 1000 / freq;
    SAY("writer: ");
    put_u64(ROUNDS);
    SAY(" rounds of 64 MiB in ");
    put_u64(ms);
    SAY(" ms: ");
    put_u64(ROUNDS * 1000 / ms);
    SAY(" rounds per second\n");
    if (cell_msg_send(ep, NULL, 0, NULL, 0, 0) != 0) {
        fail("telling race it is done");
    }
}
