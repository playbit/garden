/* tests/incarnation: the Instance's holder names a cell by its slot and its
 * incarnation (cell/sys.h, CELL_STOP and CELL_PAUSE), as the inspector's
 * record gives them, so that a stop, a pause or a resume asked from what a
 * record showed never reaches a cell that started in the slot since. It
 * runs as init's stand-in, the line's one binary and first=, which gives
 * it the Instance. Entry 0 spawns a counter, entry 1, which counts in a page
 * of its own with no exit, finds its slot and incarnation in the
 * inspector's records, and stops it by both; spawns another, which takes
 * the slot the first left, with an incarnation of its own; then a STOP, a
 * PAUSE and a RESUME naming the first one's incarnation are refused, and
 * the second counts on; a pause and a resume by the second's, and by 0,
 * which names whichever cell runs there, act; with a Cell handle d must
 * be 0; and a STOP by 0 ends the second. Each EXITED says the low 32 bits
 * of the incarnation that ended. Each record names the share of memory
 * its cell is charged to: this cell's own slot's for itself and for the
 * counter it spawned, the two records saying the same held and limit, of
 * at least the two cells' megabytes and the counter's page.
 *   ./run.sh incognito=1 first=0 _build/tests/incarnation.bin */
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)
#define EXPECT(cond, what) \
    do {                   \
        if (!(cond)) {     \
            fail(what);    \
        }                  \
    } while (0)

static int64_t boot_cap;
static int64_t instance_;

static void fail(const char* what) {
    SAY("incarnation: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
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

static void spin(uint64_t ms) {
    uint64_t t0 = cell_ticks();
    uint64_t ticks = cell_ticks_per_second() * ms / 1000;
    while (cell_ticks() - t0 < ticks) {}
}

/* Entry 1, the counter: a page of its own, a READ clone of it to the
 * parent on the SEND end it was given, then a word in it counted up for
 * ever, never an exit. */
static void counter(void) {
    const struct sys_event* e = cell_event_wait();
    EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == 0 && e->ncaps == 1, "the first message");
    int64_t out = (int64_t)e->caps[0];
    cell_event_done();
    int64_t mem = cell_mem_create(SYS_PAGE_SIZE);
    EXPECT(mem > 0, "the counter's page");
    struct sys_mem_info info;
    volatile uint64_t*  count = cell_mem_map(mem, &info);
    EXPECT(count != NULL, "its map");
    int64_t clone = cell_cap_clone(mem, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    EXPECT(clone > 0, "a READ clone of it");
    EXPECT(cell_msg_send(out, NULL, 0, &clone, 1, 0) == 0, "the clone sent");
    for (;;) {
        *count = *count + 1;
    }
}

/* A boot message's capability is the Instance's: kept; any other dropped. */
static void boot_message(const struct sys_event* e, struct sys_boot_message* m) {
    EXPECT(e->size == sizeof *m, "a boot message that is not Bedrock's");
    memcpy(m, e->payload, sizeof *m);
    for (uint32_t i = 0; i < e->ncaps; i++) {
        if (m->kind == SYS_BOOT_INSTANCE && i == 0) {
            instance_ = (int64_t)e->caps[0];
        } else {
            EXPECT(cell_cap_drop((int64_t)e->caps[i]) == 0, "a boot message's capability dropped");
        }
    }
}

/* The boot messages up to WORDS, Bedrock's last for a line with no binary but
 * init's, the Instance among them. */
static void boot_messages(void) {
    for (;;) {
        cell_msg_recv(boot_cap, 1);
        const struct sys_event* e = cell_event_wait();
        struct sys_boot_message m;
        EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)boot_cap, "a boot message");
        boot_message(e, &m);
        cell_event_done();
        if (m.kind == SYS_BOOT_WORDS) {
            break;
        }
    }
    EXPECT(instance_ > 0, "the Instance: run with first=<this cell>");
}

/* The next EXITED, which must be of slot with the low 32 bits of
 * incarnation, stopped; READY and ENDED of the counters' handles passed. */
static void exited(uint32_t slot, uint64_t incarnation) {
    cell_msg_recv(boot_cap, 1);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
            cell_event_done();
            continue;
        }
        struct sys_boot_message m;
        EXPECT(e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)boot_cap, "an EXITED");
        boot_message(e, &m);
        cell_event_done();
        EXPECT(m.kind == SYS_BOOT_EXITED, "an EXITED");
        EXPECT(m.cell == slot && m.incarnation == (uint32_t)incarnation, "the EXITED of the cell");
        EXPECT(m.code == SYS_EXIT_STOPPED, "a stop's EXITED");
        return;
    }
}

/* A counter spawned, its Cell handle into *cell and its page mapped. */
static volatile const uint64_t* spawn_counter(int64_t rep_r, int64_t rep_s, int64_t* cell) {
    int64_t s = cell_cap_clone(rep_s, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
    EXPECT(s > 0, "a SEND clone");
    cell_msg_recv(rep_r, 1);
    *cell = cell_fork(1, NULL, 0, &s, 1);
    EXPECT(*cell > 0, "CELL_FORK of a counter");
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_READY) {
            cell_event_done();
            continue;
        }
        EXPECT(
            e->kind == SYS_EVENT_MESSAGE && e->endpoint == (uint64_t)rep_r && e->ncaps == 1,
            "the counter's page");
        int64_t mem = (int64_t)e->caps[0];
        cell_event_done();
        struct sys_mem_info      info;
        volatile const uint64_t* count = cell_mem_map(mem, &info);
        EXPECT(count != NULL, "the counter's page mapped");
        while (*count == 0) {}
        return count;
    }
}

/* Both records name this cell's slot's share (cell/sys.h, struct
 * sys_inspect_cell): it holds the two live cells at a megabyte each
 * (bedrock/cap.h, BEDROCK_CELL_RAM) and the counter's page, within a limit of whole
 * blocks. */
static void same_share(
    const struct sys_inspect_cell* self, const struct sys_inspect_cell* counter) {
    EXPECT(self->share == self->index, "this cell charged to its own slot's share");
    EXPECT(counter->share == self->index, "the counter charged to its spawner's share");
    EXPECT(self->zero == 0 && counter->zero == 0, "a record's zero");
    EXPECT(
        counter->held == self->held && counter->limit == self->limit, "one share in both records");
    EXPECT(self->limit != 0 && self->limit % SYS_BLOCK_SIZE == 0, "a limit of whole blocks");
    EXPECT(
        self->held >= 2 * (SYS_U64(1) << 20) + SYS_PAGE_SIZE && self->held <= self->limit,
        "what the share holds");
}

/* The record of the one running cell beside this one, which holds the
 * Instance, whose own record names the same share. */
static struct sys_inspect_cell counter_record(void) {
    static struct sys_inspect_cell r[16]; /* init's slot and those below it, used or not */
    int64_t                        n = hcall(
        SYS_OP_INSTANCE_INSPECT,
        (uint64_t)instance_,
        (uint64_t)r,
        sizeof r,
        SYS_INSPECT_CELLS,
        0,
        0);
    EXPECT(n > 0, "INSTANCE_INSPECT of the cells");
    struct sys_inspect_cell found;
    struct sys_inspect_cell self;
    uint32_t                seen = 0;
    uint32_t                selves = 0;
    for (int64_t i = 0; i < n; i++) {
        uint32_t s = r[i].state;
        if ((r[i].flags & SYS_INSPECT_HOLDS_INSTANCE) != 0) {
            self = r[i];
            selves++;
        } else if (s != SYS_CELL_STATE_FREE && s != SYS_CELL_STATE_DONE) {
            found = r[i];
            seen++;
        }
    }
    EXPECT(seen == 1, "one counter running");
    EXPECT(selves == 1, "this cell's own record");
    EXPECT(found.incarnation != 0, "an incarnation in the record");
    same_share(&self, &found);
    return found;
}

/* Whether the counter counts over 20 ms. */
static int counts(volatile const uint64_t* count) {
    spin(20); /* a pause's kick lands */
    uint64_t c1 = *count;
    spin(20);
    return *count != c1;
}

static int64_t stop(uint64_t slot, uint64_t incarnation) {
    return hcall(SYS_OP_CELL_STOP, (uint64_t)instance_, slot, incarnation, 0, 0, 0);
}

static int64_t pause(uint64_t slot, uint64_t how, uint64_t incarnation) {
    return hcall(SYS_OP_CELL_PAUSE, (uint64_t)instance_, slot, how, incarnation, 0, 0);
}

static void parent(void) {
    boot_messages();
    int64_t rep_s;
    int64_t rep_r = cell_channel_create(
        SYS_CHANNEL_DEPTH,
        SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE,
        &rep_s);
    EXPECT(rep_r > 0, "the report Channel");

    int64_t                  a;
    volatile const uint64_t* count = spawn_counter(rep_r, rep_s, &a);
    struct sys_inspect_cell  first = counter_record();
    EXPECT(stop(first.index, first.incarnation) == 0, "a STOP by the record's incarnation");
    exited(first.index, first.incarnation);
    EXPECT(cell_cap_drop(a) == 0, "the first counter's handle dropped");
    SAY("incarnation: cell ");
    put_u64(first.index);
    SAY(" of incarnation ");
    put_u64(first.incarnation);
    SAY(" stopped by it; its record named cell ");
    put_u64(first.share);
    SAY("'s share, ");
    put_u64(first.held);
    SAY(" of ");
    put_u64(first.limit);
    SAY(" bytes held\n");

    int64_t b;
    count = spawn_counter(rep_r, rep_s, &b);
    struct sys_inspect_cell second = counter_record();
    EXPECT(second.index == first.index, "the second counter in the first's slot");
    EXPECT(second.incarnation > first.incarnation, "the second counter's incarnation");
    EXPECT(stop(first.index, first.incarnation) == SYS_E_INVALID, "a stale STOP");
    EXPECT(pause(first.index, SYS_PAUSE, first.incarnation) == SYS_E_INVALID, "a stale PAUSE");
    EXPECT(pause(first.index, SYS_RESUME, first.incarnation) == SYS_E_INVALID, "a stale RESUME");
    EXPECT(counts(count), "the second counter stopped counting");
    struct sys_inspect_cell now = counter_record();
    EXPECT(
        now.incarnation == second.incarnation && now.state != SYS_CELL_STATE_PAUSED,
        "the second counter as it was");
    SAY("incarnation: cell ");
    put_u64(second.index);
    SAY(" of incarnation ");
    put_u64(second.incarnation);
    SAY(": a STOP, a PAUSE and a RESUME of incarnation ");
    put_u64(first.incarnation);
    SAY(" refused, and it counts on\n");

    EXPECT(pause(second.index, SYS_PAUSE, second.incarnation) == 0, "a PAUSE by its incarnation");
    EXPECT(!counts(count), "the paused counter counted");
    EXPECT(pause(second.index, SYS_RESUME, second.incarnation) == 0, "a RESUME by it");
    EXPECT(counts(count), "the resumed counter did not count");
    EXPECT(pause(second.index, SYS_PAUSE, 0) == 0, "a PAUSE of any");
    EXPECT(!counts(count), "the counter paused by 0 counted");
    EXPECT(pause(second.index, SYS_RESUME, 0) == 0, "a RESUME of any");
    EXPECT(counts(count), "the counter resumed by 0 did not count");
    EXPECT(
        hcall(SYS_OP_CELL_PAUSE, (uint64_t)b, 0, SYS_PAUSE, second.incarnation, 0, 0)
            == SYS_E_INVALID,
        "an incarnation with a Cell handle");
    SAY("incarnation: a PAUSE and a RESUME by its incarnation and by 0 acted; with a Cell "
        "handle, an incarnation refused\n");

    EXPECT(stop(second.index, 0) == 0, "a STOP of any");
    exited(second.index, second.incarnation);
    EXPECT(cell_cap_drop(b) == 0, "the second counter's handle dropped");
    SAY("incarnation: a STOP of any ended it\n");
    SAY("incarnation: ok\n");
    cell_exit(0);
}

void cell_main(const struct sys_boot_info* boot) {
    switch (boot->entry) {
        case 0:
            boot_cap = (int64_t)boot->boot_cap;
            parent();
            break;
        case 1:  counter(); break;
        default: fail("an entry the binary does not have");
    }
}
