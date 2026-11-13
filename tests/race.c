/* tests/race: the commit under a concurrent writer (docs/m3.md 4, 6;
 * acceptance 5), with tests/writer on the boot Channel. Two roles by what
 * it finds at boot. With the boot Channel it is the committer: a space of
 * RACE_BLOCKS blocks, its id kept in the heap's root record and sent to
 * the writer, then COMMITS commits with SYNC while the writer fills the
 * space, each printed with its generation and its time, until the
 * writer says it is done. Alone, with the root record present, it is the
 * verifier: it maps every block and reads each, whose first access sv
 * ends the cell at when no revision of it matches its hash
 * (docs/project.md 10), and says how many blocks
 * hold one round of the writer's pattern throughout: a block the writer
 * was filling at the close holds two, which is the writer's business
 * (docs/m2.md 1), not a torn revision.
 *   ./run.sh _build/tests/race.bin _build/tests/writer.bin   the race
 *   ./run.sh _build/tests/race.bin                          the check */
#include "cell/cell.h"

#define SAY(s)      cell_write(s, sizeof s - 1)
#define RACE_BLOCKS 32 /* 64 MiB: what tests/bench fills and commits */
#define COMMITS     20
#define GAP_MS      25 /* between commits: the writer's turn, several rounds of it */
#define BLOCK_WORDS (SYS_BLOCK_SIZE / 8)

struct record {
    uint64_t id[2]; /* the space's */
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

/* The verifier: every block read and hashed by sv at its first access,
 * then counted. */
static void verify(const struct record* r) {
    uint64_t id[2];
    memcpy(id, r->id, sizeof id);
    int64_t space = cell_space_open(id);
    if (space <= 0) {
        fail("SPACE_OPEN of the space the record names");
    }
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

void cell_main(const struct sys_boot_info* boot) {
    int64_t        heap = (int64_t)boot->heap;
    int64_t        ep = (int64_t)boot->boot_cap;
    struct record* r = cell_root();
    if (ep == 0) {
        if (r == NULL) {
            fail("nothing to verify: run with tests/writer first");
        }
        verify(r);
        return;
    }
    /* The id crosses to sv and to the writer, so it lives in RAM; the heap
     * keeps the copy (docs/m2.md 1: no pointer leaves the heap, and no
     * IPA points into it). */
    uint64_t id[2];
    int64_t  space;
    if (r == NULL) {
        space = cell_space_create(RACE_BLOCKS, 0, id);
        if (space <= 0) {
            fail("SPACE_CREATE");
        }
        r = cell_palloc(sizeof *r);
        memcpy(r->id, id, sizeof id);
        cell_set_root(r);
        if (cell_commit(&heap, 1, SYS_COMMIT_SYNC) <= 0) {
            fail("COMMIT of the heap");
        }
    } else {
        memcpy(id, r->id, sizeof id);
        space = cell_space_open(id);
        if (space <= 0) {
            fail("SPACE_OPEN of the space the record names");
        }
    }
    if (cell_msg_send(ep, id, sizeof id, NULL, 0, 0) != 0) {
        fail("sending the id");
    }
    /* The commits, while the writer fills the space on another core, with
     * a gap of writing between them: a commit holds sv's lock through its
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
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->size != 0) {
        fail("the writer's done message");
    }
    cell_event_done();
    SAY("race: the writer is done\n");
}
