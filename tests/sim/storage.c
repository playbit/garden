/* tests/sim/storage.c: the storage world of the simulator (docs/sim.md).
 *
 * The object store (lib/ostore.c) and Bedrock's device loops
 * (bedrock/store_device.c) as they ship, over a simulated drive of 256 MiB in
 * this process's memory. The drive has two states: what a read sees, and
 * what survives a power loss. A write changes the first. A sync that
 * succeeds copies every page written since the last one to the second. At a
 * power loss each 512-byte sector still pending is kept or lost by the seed,
 * so a page can be torn.
 *
 * Time is an integer of nanoseconds that moves only here, by the latency of
 * each device operation. tools/sim.py drives the world over stdin and stdout,
 * one line a command: do <order>, run <until ns> <events>, state, halt. An
 * order waits in a queue and runs inside run. Between two events the program
 * stops in gate(), inside whatever called the drive, and serves commands
 * there, so that a step is one device operation. */
#include "tests/sim/linux.h"

#include <inttypes.h>
#include <setjmp.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>

#include "bedrock/store.h"
#include "lib/ostore_private.h"

#define PAGE        OSTORE_PAGE_SIZE
#define PAGES       OSTORE_DEVICE_MIN /* the smallest volume, 256 MiB */
#define SECTOR      512
#define OBJECTS_MAX 8
#define ORDERS_MAX  64
#define FAULTS_MAX  16
#define LINE_SIZE   256
#define START_NS                                                               \
    UINT64_C(1000000000) /* the clock at power on, as Bedrock's simulation has \
                          */

enum { READ, WRITE, SYNC, KINDS };
static const char* const kind_name[KINDS] = { "read", "write", "sync" };
/* What an operation takes: a base and up to as much again by the seed. */
static const uint64_t latency_ns[KINDS] = { 70000, 20000, 400000 };

enum { EIO_, EINTR_, SHORT, LIE, POWER_BEFORE, POWER_AFTER, ACTIONS };
static const char* const action_name[ACTIONS] = {
    "eio", "eintr", "short", "lie", "power-before", "power-after"
};

struct fault {
    uint32_t kind, action;
    uint64_t number;
    bool     armed;
};

struct object {
    char     name[24];
    uint64_t id[2];
    uint64_t seed[OSTORE_BLOCK_PAGES]; /* a page's contents follow from it; 0 is
                                          zeros */
};

struct model {
    uint64_t      generation;
    uint32_t      count;
    struct object object[OBJECTS_MAX];
};

static uint8_t *     cache, *durable; /* what a read sees; what a power loss leaves */
static uint8_t       pending[PAGES];
static struct fault  faults[FAULTS_MAX];
static uint64_t      done[KINDS]; /* operations so far, by kind */
static bool          on, quiet, failed;
static struct ostore st;
static jmp_buf       power_off;

/* What was committed, what the flush in flight carries, and what the last
 * flush to end made durable: that one was acknowledged. */
static struct model live, flushing, acked;

static char     orders[ORDERS_MAX][LINE_SIZE];
static uint32_t order_head, order_count;

static uint64_t seed, now = START_NS, events, until, stop_events;

/* ---- Choices from the seed ------------------------------------------- */

/* One stream a purpose, so that a new choice of one kind moves no other's. */
enum { R_IDENTITY, R_CONTENT, R_LATENCY, R_POWER, STREAMS };
static uint64_t drawn[STREAMS];

static uint64_t draw(uint32_t stream) { /* splitmix64 of the seed, the stream and the count */
    uint64_t x = seed * 0x9E3779B97F4A7C15ull + stream * 0xD1B54A32D192ED03ull
               + ++drawn[stream] * 0x8CB92BA72F3D8DD7ull;
    x = (x ^ x >> 30) * 0xBF58476D1CE4E5B9ull;
    x = (x ^ x >> 27) * 0x94D049BB133111EBull;
    return x ^ x >> 31;
}

/* ---- Events and commands --------------------------------------------- */

__attribute__((format(printf, 1, 2))) static void event(const char* format, ...) {
    va_list args;
    printf("event %" PRIu64 " %" PRIu64 " ", ++events, now);
    failed = failed || strncmp(format, "FAIL ", 5) == 0;
    va_start(args, format);
    vprintf(format, args);
    va_end(args);
    putchar('\n');
}

static uint64_t digest(const struct object* o) { /* FNV-1a of the page seeds */
    uint64_t h = 0xcbf29ce484222325ull;
    for (uint32_t i = 0; i < OSTORE_BLOCK_PAGES; i++)
        h = (h ^ o->seed[i]) * 0x100000001b3ull;
    return h;
}

static void state(void) {
    uint32_t unsynced = 0, armed = 0;
    for (uint32_t i = 0; i < PAGES; i++)
        unsynced += pending[i];
    for (uint32_t i = 0; i < FAULTS_MAX; i++)
        armed += faults[i].armed;
    printf(
        "state time=%" PRIu64 " events=%" PRIu64 " power=%s generation=%" PRIu64 " acked=%" PRIu64
        " reads=%" PRIu64 " writes=%" PRIu64 " syncs=%" PRIu64 " pending=%u armed=%u orders=%u",
        now,
        events,
        on ? "on" : "off",
        on ? st.generation : 0,
        acked.generation,
        done[READ],
        done[WRITE],
        done[SYNC],
        unsynced,
        armed,
        order_count);
    for (uint32_t i = 0; i < live.count; i++)
        printf(" %s=%016" PRIx64, live.object[i].name, digest(&live.object[i]));
    putchar('\n');
}

/* Whether an order is one, with as many words as it takes. Whether it goes
 * where the run then is shows when its turn comes. */
static bool is_order(const char* line) {
    static const struct {
        const char* verb;
        int         words;
    } all[] = { { "boot", 1 },  { "create", 2 },    { "commit", 3 }, { "flush", 1 },
                { "check", 1 }, { "power-cut", 1 }, { "fault", 4 } };
    char a[32] = "", b[32], c[32], d[32], more;
    int  n = sscanf(line, "%31s %31s %31s %31s %c", a, b, c, d, &more);
    for (uint32_t i = 0; i < sizeof all / sizeof all[0]; i++)
        if (strcmp(a, all[i].verb) == 0)
            return n == all[i].words;
    return false;
}

/* Commands until one lets the world go on. */
static void serve(void) {
    char line[LINE_SIZE];
    for (;;) {
        fflush(stdout);
        if (!fgets(line, sizeof line, stdin) || strcmp(line, "halt\n") == 0)
            exit(0);
        size_t   n = strcspn(line, "\n");
        uint64_t limit;
        char     end;
        line[n] = 0;
        if (strcmp(line, "state") == 0) {
            state();
        } else if (sscanf(line, "pass %" SCNu64 "%c", &until, &end) == 1) {
            now = until > now ? until : now; /* tools/sim.py asks it only when idle */
            printf("stop %" PRIu64 " %" PRIu64 " time\n", events, now);
        } else if (sscanf(line, "run %" SCNu64 " %" SCNu64 "%c", &until, &limit, &end) == 2) {
            stop_events = events + limit;
            return;
        } else if (strncmp(line, "do ", 3) == 0 && is_order(line + 3) && order_count < ORDERS_MAX) {
            strcpy(orders[(order_head + order_count++) % ORDERS_MAX], line + 3);
            puts("ok");
        } else {
            puts("error no such order, or 64 wait already");
        }
    }
}

/* Before every event: stop here until a run reaches it. due is when it
 * happens, or UINT64_MAX when nothing is to come. Nothing follows a FAIL. */
static void gate(uint64_t due) {
    while (failed || events >= stop_events || due > until || due == UINT64_MAX) {
        const char* why = "events";
        if (failed) {
            why = "failed";
        } else if (events < stop_events && due == UINT64_MAX) {
            why = "idle"; /* the clock stays */
        } else if (events < stop_events) {
            why = "time";
            now = until;
        }
        printf("stop %" PRIu64 " %" PRIu64 " %s\n", events, now, why);
        serve();
        if (!failed && due == UINT64_MAX && order_count > 0)
            return;
    }
    if (due > now)
        now = due;
}

/* ---- The drive -------------------------------------------------------- */

/* The machine goes off: what was pending is kept or lost a sector at a
 * time, and what a read sees after it is what survived. */
_Noreturn static void power_loss(const char* why) {
    uint32_t pages = 0, kept = 0;
    for (uint32_t p = 0; p < PAGES; p++) {
        if (!pending[p])
            continue;
        uint64_t keep = draw(R_POWER);
        for (uint32_t s = 0; s < PAGE / SECTOR; s++) {
            uint64_t at = (uint64_t)p * PAGE + s * SECTOR;
            if (keep >> s & 1) {
                memcpy(durable + at, cache + at, SECTOR);
                kept++;
            }
        }
        memcpy(cache + (uint64_t)p * PAGE, durable + (uint64_t)p * PAGE, PAGE);
        pending[p] = 0;
        pages++;
    }
    on = false;
    event("power off: %s, pages pending %u, sectors kept %u", why, pages, kept);
    longjmp(power_off, 1);
}

/* One operation: its time, and the fault armed for its number, if any. */
static uint32_t operation(uint32_t kind, uint64_t offset, uint64_t n) {
    gate(now + latency_ns[kind] + draw(R_LATENCY) % latency_ns[kind]);
    uint64_t    number = ++done[kind];
    uint32_t    action = ACTIONS;
    const char* note = "";
    for (uint32_t i = 0; i < FAULTS_MAX; i++) {
        if (faults[i].armed && faults[i].kind == kind && faults[i].number == number) {
            faults[i].armed = false;
            action = faults[i].action;
            note = action_name[action];
        }
    }
    if (kind == SYNC)
        event("sync#%" PRIu64 "%s%s", number, *note ? " " : "", note);
    else
        event(
            "%s#%" PRIu64 " page=%" PRIu64 " pages=%" PRIu64 "%s%s",
            kind_name[kind],
            number,
            offset / PAGE,
            (n + PAGE - 1) / PAGE,
            *note ? " " : "",
            note);
    if (action == POWER_BEFORE)
        power_loss("before the operation");
    return action;
}

int64_t linux_pread64(int64_t fd, void* buf, uint64_t n, uint64_t offset) {
    (void)fd;
    if (offset > (uint64_t)PAGES * PAGE || n > (uint64_t)PAGES * PAGE - offset)
        return 0;
    uint32_t action = quiet ? ACTIONS : operation(READ, offset, n);
    if (action == EIO_)
        return -5; /* <asm-generic/errno-base.h> EIO */
    if (action == EINTR_)
        return -LINUX_EINTR;
    if (action == SHORT)
        n = n > PAGE ? PAGE : SECTOR;
    memcpy(buf, cache + offset, n);
    if (action == POWER_AFTER)
        power_loss("after the operation");
    return (int64_t)n;
}

int64_t linux_pwrite64(int64_t fd, const void* buf, uint64_t n, uint64_t offset) {
    (void)fd;
    if (offset > (uint64_t)PAGES * PAGE || n > (uint64_t)PAGES * PAGE - offset)
        return 0;
    uint32_t action = operation(WRITE, offset, n);
    if (action == EIO_)
        return -5;
    if (action == EINTR_)
        return -LINUX_EINTR;
    if (action == SHORT)
        n = n > PAGE ? PAGE : SECTOR;
    memcpy(cache + offset, buf, n);
    for (uint64_t p = offset / PAGE; p * PAGE < offset + n; p++)
        pending[p] = 1;
    if (action == POWER_AFTER)
        power_loss("after the operation");
    return (int64_t)n;
}

int64_t linux_fsync(int64_t fd) {
    (void)fd;
    uint32_t action = operation(SYNC, 0, 0);
    if (action == EIO_)
        return -5;
    if (action == EINTR_)
        return -LINUX_EINTR;
    if (action == LIE)
        return 0; /* a drive that says yes and has kept nothing */
    for (uint32_t p = 0; p < PAGES; p++) {
        if (pending[p])
            memcpy(durable + (uint64_t)p * PAGE, cache + (uint64_t)p * PAGE, PAGE);
        pending[p] = 0;
    }
    if (action == POWER_AFTER)
        power_loss("after the operation");
    return 0;
}

int64_t linux_getrandom(void* buf, uint64_t n) {
    uint64_t word = draw(R_IDENTITY);
    n = n < sizeof word ? n : sizeof word;
    memcpy(buf, &word, n);
    return (int64_t)n;
}

/* ---- What the core and the device loops call ------------------------- */

_Noreturn void bedrock_die(const char* what) {
    event("bedrock stopped: %s", what);
    power_loss("init ended");
}

/* Bedrock's own virtual clock and seed (bedrock/sim.h) are not in this
 * world, whose device loops ask for the ids above. */
bool bedrock_sim;
void sim_random(void* buf, uint64_t n) {
    (void)buf;
    (void)n;
    bedrock_die("sim_random without sim=");
}

_Noreturn void bedrock_exit(int64_t code) {
    fprintf(stderr, "simstore: bug: bedrock_exit(%" PRId64 ") reached\n", code);
    abort();
}

void print_str(int64_t fd, const char* s) {
    (void)fd;
    fputs(s, stderr);
}

/* What host_store_open asks, which opens a real device and never runs here. */
int boot_desktop_requested(void) {
    return 0;
}

void boot_desktop_open(void* device) {
    (void)device;
    bedrock_die("unexpected desktop container in simstore");
}

int sha256_supported(uint64_t hwcap) {
    (void)hwcap;
    return 0;
}

void sha256_selftest(void) {}

const uint64_t ostore_host_record_size = 0;

void ostore_host_report(void* dev, uint32_t kind, uint64_t place, const char* what) {
    (void)dev;
    event("store report kind=%u at=%" PRIu64 ": %s", kind, place, what);
}

_Noreturn void ostore_host_fail(void* dev, const char* what) {
    (void)dev;
    bedrock_die(what);
}

int ostore_host_held(void* dev, uint64_t rec) {
    (void)dev;
    (void)rec;
    return 1;
}

void ostore_host_unlinked(void* dev, uint64_t rec, uint64_t old_flags) {
    (void)dev;
    (void)rec;
    (void)old_flags;
}

/* The tables of one power-on, given back at the next. */
static struct {
    void*    at;
    uint64_t size;
} tables[64];

void* ostore_host_reserve(void* old, uint64_t old_size, uint64_t size) {
    void* p = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    if (p == MAP_FAILED)
        return NULL;
    for (uint32_t i = 0; i < 64; i++) {
        if (tables[i].at != old)
            continue;
        if (old && munmap(old, old_size) != 0)
            abort();
        tables[i].at = p;
        tables[i].size = size;
        return p;
    }
    abort();
}

int ostore_host_room(uint64_t bytes) {
    (void)bytes;
    return 1;
}

void ostore_host_back(void* at, uint64_t bytes) {
    (void)at;
    (void)bytes;
}

/* ---- Orders ------------------------------------------------------------ */

static int64_t             drive_fd = 3; /* what the device loops pass; it names no file */
static struct ostore_block node;
static uint8_t             block[OSTORE_BLOCK_PAGES * PAGE];
static struct ostore_reach reach[PAGES];

static void page_fill(uint8_t* p, uint64_t from) {
    uint64_t x = from * 0x9E3779B97F4A7C15ull | 1;
    for (uint32_t i = 0; i < PAGE / 8; i++) {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        uint64_t word = from ? x : 0;
        memcpy(p + 8 * i, &word, 8);
    }
}

static struct object* object_named(const char* name) {
    for (uint32_t i = 0; i < live.count; i++)
        if (strcmp(live.object[i].name, name) == 0)
            return &live.object[i];
    return NULL;
}

/* The objects as the model has them, read back: the first that differs. */
static const struct object* differs(const struct model* m) {
    for (uint32_t i = 0; i < m->count; i++) {
        const struct object* o = &m->object[i];
        int64_t              rec = ostore_find(&st, o->id);
        uint8_t              page[PAGE];
        if (rec < 0 || ostore_block_read(&st, (uint64_t)rec, 0, block, &node) != 0)
            return o;
        for (uint32_t p = 0; p < OSTORE_BLOCK_PAGES; p++) {
            page_fill(page, o->seed[p]);
            if (memcmp(page, block + (uint64_t)p * PAGE, PAGE) != 0)
                return o;
        }
    }
    return NULL;
}

/* The check of a store against a model, outside the drive's time. The
 * store's own check needs one with no commit since its last flush. */
static void check(const struct model* m, const char* what) {
    quiet = true;
    const struct object* bad = differs(m);
    uint64_t             problems = st.changed ? 0 : ostore_verify(&st, reach, 1);
    quiet = false;
    if (bad)
        event("FAIL %s: object %s is not as committed", what, bad->name);
    else if (problems)
        event("FAIL %s: the store has %" PRIu64 " problems", what, problems);
    else
        event(
            "%s: generation %" PRIu64 ", %u objects, %s",
            what,
            m->generation,
            m->count,
            st.changed ? "read back only, a commit waits" : "0 problems");
}

static void boot(void) {
    for (uint32_t i = 0; i < 64; i++) {
        if (tables[i].at && munmap(tables[i].at, tables[i].size) != 0)
            abort();
        tables[i].at = NULL;
    }
    memset(&st, 0, sizeof st);
    on = true;
    int64_t r = ostore_open(&st, &drive_fd, PAGES);
    if (r == OSTORE_E_EMPTY && acked.generation == 0) {
        uint64_t identity[2];
        store_random_id(identity);
        r = ostore_format(&st, &drive_fd, PAGES, PAGES, identity);
        live = (struct model){ .generation = st.generation };
        flushing = acked = live;
        event("store formatted: generation %" PRIu64, st.generation);
    }
    if (r != 0) {
        event("FAIL the store does not open: %" PRId64, r);
        on = false;
        return;
    }
    /* A crash leaves the last flush acknowledged or the one in flight. */
    if (st.generation == acked.generation) {
        live = acked;
    } else if (st.generation == flushing.generation) {
        live = flushing;
    } else {
        event(
            "FAIL recovered generation %" PRIu64 ", acknowledged %" PRIu64 ", in flight %" PRIu64,
            st.generation,
            acked.generation,
            flushing.generation);
        return;
    }
    acked = flushing = live;
    check(&live, "recovered");
}

static void create(const char* name) {
    if (live.count == OBJECTS_MAX || object_named(name)
        || strlen(name) >= sizeof live.object[0].name)
    {
        event("FAIL create %s: eight short names at most, each once", name);
        return;
    }
    struct object* o = &live.object[live.count];
    memset(o, 0, sizeof *o);
    strcpy(o->name, name);
    store_random_id(o->id);
    int64_t rec = ostore_create(&st, o->id, OSTORE_BLOCK_PAGES, 0, 0);
    if (rec < 0) {
        event("FAIL create %s: %" PRId64, name, rec);
        return;
    }
    live.count++;
    event("created %s", name);
}

/* A transaction that gives pages of an object new contents. */
static void commit(const char* name, uint32_t pages) {
    struct object* o = object_named(name);
    if (!o) {
        event("FAIL commit: no object %s", name);
        return;
    }
    int64_t rec = ostore_find(&st, o->id);
    if (rec < 0 || ostore_block_read(&st, (uint64_t)rec, 0, block, &node) != 0) {
        event("FAIL commit %s: the block does not read", name);
        return;
    }
    struct ostore_pair path[OSTORE_LEVELS], leaf = { 0 };
    uint32_t           paths = (uint32_t)st.table.rec[rec].height - 1;
    if (!ostore_reserve_work(&st, path, paths, OSTORE_OWED(1))
        || !ostore_reserve_work(&st, &leaf, 1, OSTORE_RUN_PAGES))
    {
        event("FAIL commit %s: the drive is full", name);
        return;
    }
    for (uint32_t i = 0; i < pages; i++) {
        uint64_t p = draw(R_CONTENT) % OSTORE_BLOCK_PAGES;
        o->seed[p] = draw(R_CONTENT) | 1;
        page_fill(block + p * PAGE, o->seed[p]);
    }
    ostore_tx_begin(&st);
    ostore_tx_object(&st, (uint64_t)rec, path, paths);
    int64_t r = ostore_stage(
        &st, (uint64_t)rec, 0, block, NULL, &node, (struct ostore_target){ .pair = &leaf });
    if (r != 0 || ostore_tx_end(&st) <= 0) {
        event("FAIL commit %s: %" PRId64, name, r);
        return;
    }
    live.generation = st.generation;
    event("committed %s: generation %" PRIu64 ", not yet durable", name, live.generation);
}

static void flush(void) {
    uint64_t g = ostore_flush_begin(&st);
    if (g == 0) {
        event("flush: nothing changed");
        return;
    }
    live.generation = g;
    flushing = live;
    ostore_flush_write(&st);
    if (ostore_flush_end(&st) != g)
        event("FAIL the flush ended at another generation");
    acked = flushing;
    event("acknowledged generation %" PRIu64, g);
}

static bool fault(const char* kind, const char* number, const char* action) {
    struct fault f = { .kind = KINDS, .action = ACTIONS, .armed = true };
    for (uint32_t i = 0; i < KINDS; i++)
        f.kind = strcmp(kind, kind_name[i]) == 0 ? i : f.kind;
    for (uint32_t i = 0; i < ACTIONS; i++)
        f.action = strcmp(action, action_name[i]) == 0 ? i : f.action;
    if (f.kind == KINDS || f.action == ACTIONS || (f.action == LIE && f.kind != SYNC)
        || (f.action == SHORT && f.kind == SYNC))
        return false;
    /* A number, or +n: the nth from here. */
    char* end;
    f.number = strtoull(number + (*number == '+'), &end, 10);
    if (*end || f.number == 0)
        return false;
    f.number += *number == '+' ? done[f.kind] : 0;
    if (f.number <= done[f.kind])
        return false;
    for (uint32_t i = 0; i < FAULTS_MAX; i++) {
        if (!faults[i].armed) {
            faults[i] = f;
            event("armed %s#%" PRIu64 " %s", kind, f.number, action);
            return true;
        }
    }
    return false;
}

static void order(const char* line) {
    char     a[32] = "", b[32] = "", c[32] = "", d[32] = "", more;
    int      n = sscanf(line, "%31s %31s %31s %31s %c", a, b, c, d, &more);
    uint32_t pages = (uint32_t)strtoul(c, NULL, 10);
    if (n == 4 && strcmp(a, "fault") == 0 && fault(b, c, d))
        return;
    if (n == 1 && strcmp(a, "boot") == 0 && !on)
        boot();
    else if (n == 2 && strcmp(a, "create") == 0 && on)
        create(b);
    else if (n == 3 && strcmp(a, "commit") == 0 && on && pages > 0 && pages <= OSTORE_BLOCK_PAGES)
        commit(b, pages);
    else if (n == 1 && strcmp(a, "flush") == 0 && on)
        flush();
    else if (n == 1 && strcmp(a, "check") == 0 && on)
        check(&live, "checked");
    else if (n == 1 && strcmp(a, "power-cut") == 0 && on)
        power_loss("between operations");
    else
        event("FAIL order '%s': it does not go, with the power %s", line, on ? "on" : "off");
}

int main(int argc, char** argv) {
    char* end = NULL;
    if (argc != 2 || (seed = strtoull(argv[1], &end, 10), *end)) {
        fprintf(stderr, "usage: simstore <seed>, driven by tools/sim.py (docs/sim.md)\n");
        return 2;
    }
    cache = mmap(
        NULL, (uint64_t)PAGES * PAGE, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    durable = mmap(
        NULL, (uint64_t)PAGES * PAGE, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    if (cache == MAP_FAILED || durable == MAP_FAILED) {
        perror("simstore: mmap");
        return 2;
    }
    (void)setjmp(power_off); /* here again with the power off, the orders left
                                still to run */
    for (;;) {
        gate(order_count ? now : UINT64_MAX);
        char line[LINE_SIZE];
        strcpy(line, orders[order_head]);
        order_head = (order_head + 1) % ORDERS_MAX;
        order_count--;
        order(line);
    }
}
