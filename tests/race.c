/* tests/race: the commit under a concurrent writer (docs/m3.md 4, 6;
 * acceptance 5). Two roles by what the heap's root record says, in turn.
 * The race: a space of RACE_BLOCKS blocks under the heap, its id kept in
 * the heap's root record, and a cell spawned from this binary, the writer,
 * which holds the binary's heap as this cell does and opens the space
 * through it (docs/store_plan.md 13); then COMMITS commits with SYNC
 * while the writer fills the space, each printed with its generation and
 * its time, until the writer says it is done. The check, on the next
 * boot: it maps every block and reads each, whose first access Bedrock ends
 * the cell at when no revision of it matches its hash (docs/project.md
 * 10), and says how many blocks hold one round of the writer's pattern
 * throughout: a block the writer was filling at the close holds two,
 * which is the writer's business (docs/m2.md 1), not a torn revision.
 *   ./run.sh _build/tests/race.bin   the race, then on the next boot the check */
#include "cell/cell.h"

#define SAY(s)      cell_write(s, sizeof s - 1)
#define RACE_BLOCKS 32 /* 64 MiB: what tests/bench fills and commits */
#define COMMITS     20
#define GAP_MS      25   /* between commits: the writer's turn, several rounds of it */
#define ROUNDS      1000 /* the writer's: three seconds, so every commit finds it writing */
#define BLOCK_WORDS (SYS_BLOCK_SIZE / 8)

struct record {
    uint64_t id[2]; /* the space's */
    uint64_t raced; /* the last boot raced: this one checks */
};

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
    SAY("race: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* The space the record names, through the heap that owns it. */
static int64_t open_space(int64_t heap, const uint64_t rid[2]) {
    uint64_t id[2]; /* the id crosses to Bedrock, so it lives in RAM */
    memcpy(id, rid, sizeof id);
    int64_t space = cell_space_open(heap, id);
    if (space <= 0) {
        fail("SPACE_OPEN of the space the record names");
    }
    return space;
}

/* The check: every block read and hashed by Bedrock at its first access,
 * then counted. */
static void verify(int64_t heap, const struct record* r) {
    int64_t         space = open_space(heap, r->id);
    const uint64_t* p = cell_space_map(space, 0, RACE_BLOCKS);
    if (p == NULL) {
        fail("SPACE_MAP of every block");
    }
    uint64_t whole = 0;
    uint64_t never = 0;
    for (uint64_t b = 0; b < RACE_BLOCKS; b++) {
        const uint64_t* w = p + b * BLOCK_WORDS;
        uint64_t        round = w[0] >> 32;
        uint64_t        same = 1;
        for (uint64_t i = 1; i < BLOCK_WORDS; i++) {
            if ((w[i] >> 32) != round || (w[i] & 0xffffffff) != i) {
                same = 0;
                break;
            }
        }
        whole += same && round != 0;
        never += round == 0 && w[1] == 0;
    }
    SAY("race: ");
    put_u64(RACE_BLOCKS);
    SAY(" blocks verify; ");
    put_u64(whole);
    SAY(" hold one round throughout, ");
    put_u64(never);
    SAY(" were never written\n");
}

/* Entry 1, the writer: the space whose id its first message carries,
 * opened through the heap, mapped whole and filled ROUNDS times with a
 * pattern that names the round in every word, while the race commits it;
 * then its rounds per second, and an empty message on the SEND end the
 * message brought. Its first store to each block after every commit is an
 * exit that waits for the commit's hash and writes to finish, and not for
 * its flush (docs/m3.md 3, 4). */
static void writer(int64_t heap) {
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->size != 16 || e->ncaps != 1) {
        fail("the id and the Channel from the race");
    }
    uint64_t id[2];
    memcpy(id, e->payload, sizeof id);
    int64_t done = (int64_t)e->caps[0];
    cell_event_done();
    int64_t   space = open_space(heap, id);
    uint64_t* p = cell_space_map(space, 0, RACE_BLOCKS);
    if (p == NULL) {
        fail("the writer's SPACE_MAP");
    }
    uint64_t freq = cell_ticks_per_second();
    uint64_t t0 = cell_ticks();
    for (uint64_t round = 1; round <= ROUNDS; round++) {
        for (uint64_t i = 0; i < RACE_BLOCKS * BLOCK_WORDS; i++) {
            p[i] = (round << 32) | (i % BLOCK_WORDS);
        }
    }
    uint64_t ms = (cell_ticks() - t0) * 1000 / freq;
    SAY("race: the writer: ");
    put_u64(ROUNDS);
    SAY(" rounds of 64 MiB in ");
    put_u64(ms);
    SAY(" ms: ");
    put_u64(ROUNDS * 1000 / ms);
    SAY(" rounds per second\n");
    if (cell_msg_send(done, NULL, 0, NULL, 0, 0) != 0) {
        fail("telling the race it is done");
    }
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t heap = (int64_t)boot->heap;
    if (boot->entry == 1) {
        writer(heap);
        return;
    }
    struct record* r = cell_root();
    if (r != NULL && r->raced) {
        verify(heap, r);
        r->raced = 0;
        if (cell_commit(&heap, 1, SYS_COMMIT_SYNC) <= 0) {
            fail("COMMIT of the heap after the check");
        }
        return;
    }
    uint64_t id[2];
    int64_t  space;
    if (r == NULL) {
        space = cell_space_create(heap, RACE_BLOCKS, 0, id);
        if (space <= 0) {
            fail("SPACE_CREATE");
        }
        r = cell_palloc(sizeof *r);
        memcpy(r->id, id, sizeof id);
        cell_set_root(r);
    } else {
        memcpy(id, r->id, sizeof id);
        space = open_space(heap, id);
    }
    r->raced = 1;
    int64_t both[2] = { heap, space }; /* the record and the space it names, born at once */
    if (cell_commit(both, 2, SYS_COMMIT_SYNC) <= 0) {
        fail("COMMIT of the heap and the space");
    }
    int64_t back;
    int64_t done = cell_channel_create(
        1, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &back);
    if (done <= 0)
        fail("creating the reply Channel");
    cell_msg_recv(done, 1);
    if (cell_fork(1, id, sizeof id, &back, 1) <= 0) {
        fail("CELL_FORK of the writer");
    }
    /* The commits, while the writer fills the space on another core, with
     * a gap of writing between them: a commit holds Bedrock's lock through its
     * hash and its writes, and the writer's first store to a closed window
     * waits for it; the flush that follows holds it no longer (docs/m3.md
     * 3), and the writer writes through that. Bound: COMMITS. */
    uint64_t freq = cell_ticks_per_second();
    for (uint64_t n = 1; n <= COMMITS; n++) {
        uint64_t until = cell_ticks() + GAP_MS * freq / 1000;
        while (cell_ticks() < until) {} /* a cell has no sleep: it spins */
        uint64_t t0 = cell_ticks();
        int64_t  gen = cell_commit(&space, 1, SYS_COMMIT_SYNC);
        uint64_t t1 = cell_ticks();
        if (gen <= 0) {
            fail("COMMIT");
        }
        SAY("race: commit ");
        put_u64(n);
        SAY(": generation ");
        put_u64((uint64_t)gen);
        SAY(" in ");
        put_u64((t1 - t0) * 1000000 / freq);
        SAY(" us\n");
    }
    for (;;) { /* Bound: the writer's one message; its Cell handle's events passed over */
        const struct sys_event* e = cell_event_wait();
        int                     ok = e->kind == SYS_EVENT_MESSAGE && (int64_t)e->endpoint == done;
        if (ok && e->size != 0) {
            fail("the writer's done message");
        }
        cell_event_done();
        if (ok) {
            break;
        }
    }
    SAY("race: the writer is done\n");
}
