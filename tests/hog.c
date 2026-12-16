/* tests/hog: a cell that takes Memory objects without end, and beside it
 * tests/neighbour, which must still get one (cell/sys.h,
 * SYS_MEMORY_SIZE_MAX: a slot's share of memory, a half of the machine,
 * about 880 MiB of 2,048, the part run.sh's cellshare=2 or init gives it). The
 * hog creates objects of 4 MiB and keeps every handle until Bedrock refuses,
 * then objects of 64 KiB, the least Bedrock makes, until Bedrock refuses those too,
 * so that no Memory it may have is left; it says what it got and knocks
 * on the boot Channel. The neighbour answers whether its own MEM_CREATE
 * was served while the hog holds what it took. Then the hog drops every
 * handle and takes the same again: what it gave back is its to have.
 * Last, a cell it spawns has no share of its own (bedrock/bedrock.h, cell_share),
 * and neither has one that cell spawns. Each start costs at least a MiB.
 * A spawn while the hog holds its share is refused,
 * a cell spawned after the hog dropped 12 MiB gets those less its own
 * charge and the hog none of them, a cell that a cell it spawns then
 * spawns gets less again, by its spawner, and once they are ended by the
 * drop of a Cell handle the hog has the 12 MiB again, but 64 KiB it
 * leaves for a step of its table of handles. Its
 * exit code is 0 when the neighbour got its memory, the second taking
 * was the first's and the spawned cells got what the hog left.
 *
 *   ./run.sh incognito=1 _build/tests/hog.bin _build/tests/neighbour.bin
 *
 * 4 MiB a piece first, so that the hog's table of handles, of which a
 * step is 14 KiB of its share, is not much of what it took. */
#include "cell/cell.h"

#define PIECE (4 * 1024 * 1024)
#define CRUMB (64 * 1024)
#define MIB   (1024 * 1024)
/* The handles the hog keeps: 4 MiB each of a share of 16 GiB, which a
 * machine of 128 GiB has, and what is left of a piece in 64 KiB ones. */
#define PIECES 4096
#define CRUMBS (PIECE / CRUMB)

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

static int64_t  held[PIECES + CRUMBS];
static uint64_t held_count;

/* Objects of size until Bedrock refuses or the handles are spent: how many,
 * each handle kept, and the refusal at *refusal. The 64 KiB ones have 64
 * handles: what the 4 MiB ones leave of a share is under 4 MiB, 63 of
 * them at the most, whatever the share's size is at this boot. */
static uint64_t take(uint64_t size, uint64_t handles, int64_t* refusal) {
    uint64_t n = 0;
    *refusal = 0;
    while (n < handles) {
        int64_t r = cell_mem_create(size);
        if (r < 0) {
            *refusal = r;
            break;
        }
        held[held_count++] = r;
        n++;
    }
    return n;
}

/* Everything Bedrock lets the cell have, said in a line; 1 when it ended in
 * SYS_E_FULL. */
static int take_all(uint64_t* pieces, uint64_t* crumbs) {
    int64_t r;
    *pieces = take(PIECE, PIECES, &r);
    *crumbs = r == SYS_E_FULL ? take(CRUMB, CRUMBS, &r) : 0;
    put_str("hog: ");
    put_u64(*pieces);
    put_str(" objects of 4 MiB and ");
    put_u64(*crumbs);
    put_str(" of 64 KiB, ");
    put_u64((*pieces * PIECE + *crumbs * CRUMB) / 1024);
    put_str(r == SYS_E_FULL ? " KiB, then SYS_E_FULL\n" : " KiB, then no refusal or another\n");
    return r == SYS_E_FULL;
}

/* Entry 1, a cell the hog or its entry 2 spawned: it takes all Bedrock lets it
 * have, says how many KiB that was on the SEND end it was given, the
 * hog's, and waits, holding them, for the drop of its Cell handle, or of
 * its spawner's, to end it. */
static void spawned(void) {
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->ncaps != 1) {
        put_str("hog: a spawned cell without its first message\n");
        cell_exit(1);
    }
    int64_t out = (int64_t)e->caps[0];
    cell_event_done();
    int64_t  r;
    uint64_t kib = take(PIECE, PIECES, &r) * (PIECE / 1024);
    if (r == SYS_E_FULL) {
        kib += take(CRUMB, CRUMBS, &r) * (CRUMB / 1024);
    }
    if (r != SYS_E_FULL || cell_msg_send(out, &kib, sizeof kib, NULL, 0, 0) != 0) {
        put_str("hog: a spawned cell that was not refused, or could not say so\n");
        cell_exit(1);
    }
    (void)cell_wait();
    cell_exit(1); /* nothing can wake it: it holds the only SEND end */
}

/* The next event that is not the READY or ENDED of a cell this one
 * spawned, which come on its Cell handle and are let go. */
static const struct sys_event* event_wait(void) {
    const struct sys_event* e = cell_event_wait();
    while (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
        cell_event_done();
        e = cell_event_wait();
    }
    return e;
}

/* A cell of that entry, and what it says was got, in KiB, on a Channel made
 * for it; the Cell handle at *cell, the RECV end at *recv, pulled from
 * with two credits, the answer's and the one that becomes CLOSED when the
 * cell's SEND end is gone (docs/mailbox.md 2). 0 when the spawn or the
 * answer failed. */
static int spawn_one(uint64_t entry, int64_t* cell, int64_t* recv, uint64_t* kib) {
    int64_t send;
    *recv = cell_channel_create(
        1, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, &send);
    if (*recv <= 0 || hcall(SYS_OP_MSG_RECV, (uint64_t)*recv, 2, 0, 0, 0, 0) != 2) {
        return 0;
    }
    *cell = cell_fork(entry, NULL, 0, &send, 1);
    if (*cell <= 0) {
        return 0;
    }
    const struct sys_event* e = event_wait();
    int                     said = e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)*recv
                                && e->size == sizeof *kib;
    if (said) {
        memcpy(kib, e->payload, sizeof *kib);
    }
    cell_event_done();
    return said;
}

/* Entry 2, between the hog and a cell of entry 1: it spawns that cell
 * with the hog's SEND end, so that the cell says what it got to the hog
 * itself, and waits, holding its Cell handle, so that the hog's drop of
 * this cell's ends both. */
static void between(void) {
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->ncaps != 1) {
        put_str("hog: a spawned cell without its first message\n");
        cell_exit(1);
    }
    int64_t out = (int64_t)e->caps[0];
    cell_event_done();
    if (cell_fork(1, NULL, 0, &out, 1) <= 0) {
        put_str("hog: a spawned cell that could not spawn\n");
        cell_exit(1); /* which closes the hog's SEND end: it hears CLOSED for an answer */
    }
    for (;;) { /* Bound: the hog's drop of this cell's handle */
        (void)event_wait();
        cell_event_done();
    }
}

/* The spawned cell ended by the drop of its Cell handle: 1 once the close
 * of the SEND end is heard, by when Bedrock has freed everything its holder
 * held, the cell's own charge with it. A cell it spawned is stopped
 * by then and ends a moment later: the one that goes through entry 2
 * gave that cell the SEND end, so the close is that cell's end, the later
 * of the two. */
static int end_one(int64_t cell, int64_t recv) {
    if (cell_cap_drop(cell) != 0) {
        return 0;
    }
    const struct sys_event* e = event_wait();
    int                     closed = e->kind == SYS_EVENT_CLOSED && e->endpoint == (uint64_t)recv;
    cell_event_done();
    return closed && cell_cap_drop(recv) == 0;
}

/* What a cell spawned at entry, alone under the hog or with a cell
 * between, got of the 12 MiB the hog dropped: at least a piece, and no
 * more than they leave after at least a MiB per cell; the hog none
 * while the cell holds it. 1 when that held and the cells ended. */
static int spawned_took(uint64_t entry, uint64_t cells, uint64_t* kib) {
    int64_t cell;
    int64_t recv;
    if (!spawn_one(entry, &cell, &recv, kib) || *kib < PIECE / 1024
        || *kib > (3 * PIECE - cells * MIB) / 1024)
    {
        put_str("hog: a spawned cell did not get what the hog dropped less the cells' megabytes\n");
        return 0;
    }
    if (cell_mem_create(CRUMB) != SYS_E_FULL) {
        put_str("hog: the hog got memory while its spawned cell holds the rest of its share\n");
        return 0;
    }
    put_str(cells == 1 ? "hog: a cell it spawned got " : "hog: a cell of a cell it spawned got ");
    put_u64(*kib);
    put_str(" KiB of the 12288 dropped, and the hog none\n");
    return end_one(cell, recv);
}

/* The hog holds its whole share, in pieces of 4 MiB: a cell it spawns
 * costs at least a megabyte of that share, and what the cell may have is what the
 * hog and the cells leave of it. 1 when that held. */
static int spawned_share(void) {
    if (cell_fork(1, NULL, 0, NULL, 0) != SYS_E_FULL) {
        put_str("hog: a spawn was not refused while the hog holds its share\n");
        return 0;
    }
    put_str("hog: a spawn is refused while the hog holds its share\n");
    /* Leave room for two cell starts and at least one 4 MiB object. */
    if (cell_cap_drop(held[0]) != 0 || cell_cap_drop(held[1]) != 0 || cell_cap_drop(held[2]) != 0) {
        return 0;
    }
    uint64_t one;
    uint64_t two;
    if (!spawned_took(1, 1, &one) || !spawned_took(2, 2, &two)) {
        return 0;
    }
    /* A megabyte is 15 objects of 64 KiB with their entries, and a part. */
    if (two + 15 * (CRUMB / 1024) > one) {
        put_str("hog: the cell between cost the share less than its megabyte\n");
        return 0;
    }
    /* All of it but 64 KiB: the hog's table of handles may have grown a
     * step for the three handles of a spawn, where its taking left the
     * table full, and a step stays its share's. The last object is under
     * a block, so that it is charged its size and not 2 MiB. Then two
     * objects of 64 KiB are more than the share has, with the step or
     * without. */
    held[0] = cell_mem_create(PIECE);
    held[1] = cell_mem_create(PIECE);
    held[2] = cell_mem_create(PIECE / 2);
    int64_t last = cell_mem_create(PIECE / 2 - CRUMB);
    if (held[0] <= 0 || held[1] <= 0 || held[2] <= 0 || last <= 0) {
        put_str("hog: what its spawned cells held did not come back to the hog\n");
        return 0;
    }
    if (cell_mem_create(CRUMB) > 0 && cell_mem_create(CRUMB) > 0) {
        put_str("hog: the hog took more again than it dropped\n");
        return 0;
    }
    put_str("hog: the spawned cells ended, and the hog took 12 MiB less 64 KiB again\n");
    return 1;
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        spawned();
    }
    if (boot->entry == 2) {
        between();
    }
    uint64_t pieces;
    uint64_t crumbs;
    if (!take_all(&pieces, &crumbs) || boot->boot_cap == 0) {
        cell_exit(1);
    }
    cell_msg_recv((int64_t)boot->boot_cap, 1);
    if (cell_msg_send((int64_t)boot->boot_cap, "go", 2, NULL, 0, 0) != 0) {
        put_str("hog: no neighbour to knock on\n");
        cell_exit(1);
    }
    const struct sys_event* e = cell_event_wait();
    int got = e->kind == SYS_EVENT_MESSAGE && e->size == 1 && e->payload[0] == 'y';
    cell_event_done();
    put_str(got ? "hog: the neighbour got its memory\n" : "hog: the neighbour was refused\n");
    for (uint64_t i = 0; i < held_count; i++) {
        if (cell_cap_drop(held[i]) != 0) {
            put_str("hog: a drop was refused\n");
            cell_exit(1);
        }
    }
    held_count = 0;
    uint64_t again;
    uint64_t again_crumbs;
    int      same = take_all(&again, &again_crumbs) && again == pieces && again_crumbs == crumbs;
    put_str(
        same ? "hog: dropped it all and took the same again\n"
             : "hog: what it dropped did not come back\n");
    int tree = same && pieces >= 3 && spawned_share();
    cell_exit(got && same && tree ? 0 : 1);
}
