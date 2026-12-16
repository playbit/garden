/* tests/cells: as many cells as the machine is given, and all of them ended
 * at once (docs/m6.md 5, "How many cells"). A tree of cells from this one
 * binary: entry 0, the root, spawns branches, entry 1, one after another; a
 * branch spawns up to FANOUT leaves, entry 2, each of which says a byte to
 * its branch and waits, and then tells the root how many it has, what a
 * CELL_FORK that was refused returned and how long its spawns took, and waits
 * too. The root goes on until the tree has TARGET cells or a CELL_FORK is
 * refused, a branch's or its own; says how many cells live beside it, what
 * stopped the tree, and what a leaf's spawn took at the tree's 10th cell,
 * its 100th and its last, from the CELL_FORK to the leaf's byte. Then it drops
 * its Cell handles, which ends the branches, and their ends drop theirs,
 * which ends the leaves: every cell of the tree in one burst. Every one of
 * them holds a SEND end of the root's Channel, so the Channel closes when
 * the last has ended: the root says how long the burst took, and exits.
 *
 * FANOUT is 100 leaves a branch, and TARGET 10,000, a hundred branches
 * full: more than a machine holds today, so that what the run shows is
 * what stops a tree. That is the root's share of memory (cell/sys.h,
 * SYS_MEMORY_SIZE_MAX), which every cell of the tree is charged to, a
 * megabyte each with its Cell object and the Channels: 883 cells beside
 * the root in a share of 886 MiB (cell/sys.h, CELL_SPAWN); or the
 * machine's memory, which Bedrock asks at every start (bedrock/room.h; its "memory"
 * line at the end counts what it refused); or Bedrock's limit of slots,
 * cells=<n>. More cells than one share holds are several trees, this
 * binary several times on the line: each root has a share, and three of
 * them are some 2,600 cells, each tree at its share, which a machine of
 * 2,048 MiB holds, a cell that waits being half a megabyte; twelve, the
 * most a line has, some 5,260 at once, three or four trees at their
 * shares and the others at the machine's room; or they reach a limit of
 * 250.
 * Under init, first=<cell>, the burst is more ends than init's boot queue
 * and completion queue hold: every EXITED reaches init all the same, most
 * of them owed for a while, the root's last, as Bedrock's "exits owed to init"
 * line says: none never told.
 *   ./run.sh incognito=1 _build/tests/cells.bin
 *   ./run.sh incognito=1 _build/tests/cells.bin _build/tests/cells.bin \
 *       _build/tests/cells.bin
 *   ./run.sh incognito=1 cells=20 _build/tests/cells.bin
 *   ./run.sh incognito=1 first=1 _build/tests/cells.bin _build/apps/init.bin
 *   ./run.sh incognito=1 cells=250 first=3 _build/tests/cells.bin \
 *       _build/tests/cells.bin _build/tests/cells.bin _build/apps/init.bin */
#include "cell/cell.h"

#define FANOUT 100
#define TARGET 10000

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

static void fail(const char* what) {
    SAY("cells: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* What the root tells a branch: the tree's cells so far, the branch among
 * them, and the leaves it is to spawn. */
struct order {
    uint64_t before;
    uint64_t leaves;
};

/* What a branch tells the root: the leaves it has, 0 or what the CELL_FORK
 * after them returned, and the microseconds of the spawns that made the
 * tree's 10th cell and its 100th, 0 when neither was this branch's, and of
 * its last. */
struct report {
    uint64_t leaves;
    int64_t  refused;
    uint64_t us_10;
    uint64_t us_100;
    uint64_t us_last;
};

static uint64_t us_since(uint64_t t0) {
    return (cell_ticks() - t0) * 1000000u / cell_ticks_per_second();
}

/* A cell of the tree that only waits: until its parent's Cell handle to it
 * is dropped, which ends it. */
static void stay(void) {
    for (;;) { /* Bound: Bedrock ends the cell */
        (void)cell_event_wait();
        cell_event_done();
    }
}

/* The next event that is not the READY or ENDED of a cell this one
 * spawned, which come on its Cell handles and are let go. */
static const struct sys_event* event_wait(void) {
    const struct sys_event* e = cell_event_wait();
    while (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
        cell_event_done();
        e = cell_event_wait();
    }
    return e;
}

/* Entry 2, a leaf: a byte to its branch, on the first of the two SEND
 * ends its first message carries; the second is the root's, which it
 * holds until it ends. */
static void leaf(void) {
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->ncaps != 2) {
        fail("a leaf's first message");
    }
    int64_t out = (int64_t)e->caps[0];
    cell_event_done();
    if (cell_msg_send(out, "u", 1, NULL, 0, 0) != 0) {
        fail("a leaf's byte");
    }
    stay();
}

/* Entry 1, a branch: its leaves, one at a time, each heard before the
 * next; then the report. The Cell handles stay in its table until it ends. */
static void branch(void) {
    const struct sys_event* e = cell_event_wait();
    if (e->kind != SYS_EVENT_MESSAGE || e->size != sizeof(struct order) || e->ncaps != 1) {
        fail("a branch's first message");
    }
    struct order o;
    memcpy(&o, e->payload, sizeof o);
    int64_t up = (int64_t)e->caps[0];
    cell_event_done();
    int64_t s;
    int64_t r = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &s);
    if (r <= 0) {
        fail("a branch's Channel");
    }
    struct report rep = { 0, 0, 0, 0, 0 };
    while (rep.leaves < o.leaves) {
        int64_t ends[2] = {
            cell_cap_clone(s, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE),
            cell_cap_clone(up, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE)
        };
        if (ends[0] <= 0 || ends[1] <= 0) {
            fail("the SEND clones for a leaf");
        }
        uint64_t t0 = cell_ticks();
        int64_t  cell = cell_fork(2, NULL, 0, ends, 2);
        if (cell < 0) {
            rep.refused = cell; /* the clones stay here, and go with this cell */
            break;
        }
        cell_msg_recv(r, 1);
        e = event_wait();
        if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)r || e->size != 1) {
            fail("a leaf's byte at its branch");
        }
        cell_event_done();
        rep.us_last = us_since(t0);
        rep.leaves++;
        if (o.before + rep.leaves == 10) {
            rep.us_10 = rep.us_last;
        }
        if (o.before + rep.leaves == 100) {
            rep.us_100 = rep.us_last;
        }
    }
    if (cell_msg_send(up, &rep, sizeof rep, NULL, 0, 0) != 0) {
        fail("a branch's report");
    }
    stay();
}

/* "2934 us", or "no spawn" for a cell the tree did not come to have. */
static void say_us(uint64_t us) {
    if (us == 0) {
        SAY("no spawn");
    } else {
        put_u64(us);
        SAY(" us");
    }
}

static void say_result(int64_t r) {
    if (r == SYS_E_FULL) {
        SAY("SYS_E_FULL");
    } else {
        SAY("error ");
        put_u64((uint64_t)-r);
    }
}

/* Entry 0, the root. */
static void root(void) {
    int64_t s;
    int64_t r = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &s);
    if (r <= 0) {
        fail("the root's Channel");
    }
    static int64_t handles[TARGET / FANOUT]; /* the branches' Cell handles */
    uint64_t       cells = 0;                /* the tree's, without the root */
    uint64_t       branches = 0;
    int64_t        refused = 0;
    struct report  all = { 0, 0, 0, 0, 0 };
    while (cells < TARGET && refused == 0) {
        int64_t clone = cell_cap_clone(s, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
        if (clone <= 0) {
            fail("a SEND clone for a branch");
        }
        uint64_t     want = TARGET - cells - 1;
        struct order o = { cells + 1, want < FANOUT ? want : FANOUT };
        int64_t      cell = cell_fork(1, &o, sizeof o, &clone, 1);
        if (cell < 0) {
            refused = cell;
            if (cell_cap_drop(clone) != 0) { /* it did not move: no SEND end stays here */
                fail("the clone of a refused CELL_FORK");
            }
            break;
        }
        handles[branches] = cell;
        cell_msg_recv(r, 1);
        const struct sys_event* e = event_wait();
        if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)r
            || e->size != sizeof(struct report))
        {
            fail("a branch's report at the root");
        }
        struct report rep;
        memcpy(&rep, e->payload, sizeof rep);
        cell_event_done();
        branches++;
        cells += 1 + rep.leaves;
        all.leaves += rep.leaves;
        all.us_10 += rep.us_10;
        all.us_100 += rep.us_100;
        if (rep.leaves != 0) {
            all.us_last = rep.us_last;
        }
        refused = rep.refused;
    }
    SAY("cells: ");
    put_u64(cells);
    SAY(" cells live beside the root: ");
    put_u64(branches);
    SAY(" branches and ");
    put_u64(all.leaves);
    SAY(" leaves\n");
    if (refused == 0) {
        SAY("cells: the tree is whole\n");
    } else {
        SAY("cells: the next CELL_FORK was refused: ");
        say_result(refused);
        SAY("\n");
    }
    SAY("cells: a leaf's spawn, to its byte: ");
    say_us(all.us_10);
    SAY(" at the tree's 10th cell, ");
    say_us(all.us_100);
    SAY(" at its 100th, ");
    say_us(all.us_last);
    SAY(" at its last\n");
    /* The burst: the root's own SEND end goes, then the branches' Cell
     * handles; the Channel closes when no cell of the tree is left. */
    if (cell_cap_drop(s) != 0) {
        fail("the root's SEND end");
    }
    cell_msg_recv(r, 1); /* a credit, for the CLOSED */
    uint64_t t0 = cell_ticks();
    for (uint64_t i = 0; i < branches; i++) {
        if (cell_cap_drop(handles[i]) != 0) {
            fail("a branch's Cell handle");
        }
    }
    const struct sys_event* e = event_wait();
    if (e->kind != SYS_EVENT_CLOSED || e->endpoint != (uint64_t)r) {
        fail("the close of the root's Channel");
    }
    cell_event_done();
    SAY("cells: every cell of the tree has ended, ");
    put_u64(us_since(t0) / 1000);
    SAY(" ms after the root dropped its Cell handles\n");
    cell_exit(0);
}

void cell_main(const struct sys_boot_info* boot) {
    switch (boot->entry) {
        case 0:  root(); break;
        case 1:  branch(); break;
        case 2:  leaf(); break;
        default: fail("an entry the binary does not have");
    }
}
