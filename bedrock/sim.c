/* bedrock/sim.c: a run on virtual time (docs/sim.md, "How Bedrock runs on
 * virtual time"). The main thread takes one event, the earliest, and hands
 * the turn on. Each slot's thread and the flush thread run only with the
 * turn and give it up where they would sleep, so what a thread waits for
 * can change only while another has the turn, and no wake is needed: a
 * thread is ready when the word it sleeps on has moved. When none is
 * ready the turn is free, the main thread looks at the host's devices, and
 * once those are quiet too the instant is over. */
#include "bedrock/sim.h"

#include "cell/sys.h"
#include "bedrock/bedrock.h"
#include "bedrock/cell.h"
#include "bedrock/display.h"
#include "bedrock/gpu.h"
#include "bedrock/input.h"
#include "bedrock/linux.h"
#include "bedrock/mem.h"
#include "bedrock/port.h"
#include "bedrock/print.h"
#include "bedrock/sim_link.h"
#include "bedrock/store.h"

#define START_NS UINT64_C(1000000000)          /* 0 is "no deadline" in a WAIT */
#define EPOCH_NS UINT64_C(1767225600000000000) /* 2026-01-01T00:00:00Z */
/* A slot's place, then the flush thread's: a line's 32 binaries, init and
 * every cell those start. More is refused. */
#define SLOTS_MAX 256
#define FLUSH     SLOTS_MAX
#define PARTIES   (SLOTS_MAX + 1)
#define NONE      UINT32_MAX
/* Steps of the cells' threads in one instant: four times what tests/hello
 * takes. Past it nothing the cells wait for will come. */
#define STEPS_MAX (UINT64_C(1) << 22)
/* The first steps of an instant take no time, and each one after them a
 * microsecond. A program may loop until the clock moves: Home describes
 * its window again until a motion moves a pixel. */
#define STEPS_FREE 4096
#define STEP_NS    1000
/* A thread that keeps being ready goes behind the others so often, so that
 * one that polls for another cell's answer lets that cell run. */
#define STEPS_TURN 1024
/* Host time without a step, or with the GPU busy: a cell loops without a
 * call, or the host's service is stuck. */
#define STALL_NS UINT64_C(20000000000)
#define OUT_MAX  16384
#define LINE_MAX 1024 /* an order, and an event's text */

bool bedrock_sim;

static uint64_t seed;
static uint64_t now = START_NS;
static int64_t  gpu_slot = -1; /* the GPU's cell, until it ends: another may get its slot */

/* Written by the thread with the turn, and read by the next one, which
 * the futex on go or turn orders after it. */
struct party {
    volatile uint32_t* word; /* what it sleeps on, NULL when it can run */
    uint32_t           seen;
    volatile uint32_t  go; /* a futex: 1 when the turn is its */
    bool               made;
    uint64_t           steps;
    uint64_t           random;
    char               said[LINE_MAX / 4]; /* the line its cell has begun */
    uint32_t           said_len;
};
static struct party      parties[PARTIES];
static uint64_t          random_main;
static uint64_t          random_link[2];
static volatile uint32_t turn =
    1;                 /* a futex: 0 when nobody is ready and the main thread may look */
static uint64_t round; /* events taken; with the seed, the order of the threads */
static uint64_t steps; /* in this instant */
static uint64_t paced; /* of those, the ones that are not the GPU's cell's */
static uint64_t timers[SIM_TIMERS];
static uint32_t running = NONE; /* the thread with the turn, for a stall's message */
static bool     failed;         /* no thread runs again */
static bool     looking;        /* between orders: what the cells answer takes no time at all */

static int64_t  port = -1;
static char     out[OUT_MAX];
static uint32_t out_len;
static char     in[LINE_MAX];
static uint32_t in_len;
static uint64_t events; /* recorded so far: the last one's number */

/* ---- What is said to the other side --------------------------------- */

struct text {
    char     s[LINE_MAX];
    uint32_t n;
};

static void put(struct text* t, const char* s) {
    while (*s != 0 && t->n < sizeof t->s) { /* Bound: the text's room */
        t->s[t->n++] = *s++;
    }
}

static void put_u64(struct text* t, uint64_t v) {
    char     digits[21];
    uint32_t d = sizeof digits - 1;
    digits[d] = 0;
    do {
        digits[--d] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    put(t, digits + d);
}

/* " <slot> <binary>": the last part of the path a cell was started by. */
static void put_cell(struct text* t, const struct cell* c) {
    const char* name = c->path;
    for (uint32_t i = 0; i < sizeof c->path && c->path[i] != 0; i++) {
        if (c->path[i] == '/')
            name = c->path + i + 1;
    }
    put(t, " ");
    put_u64(t, c->index);
    put(t, " ");
    put(t, name);
}

void sim_flush(void) {
    uint32_t done = 0;
    while (port >= 0 && done < out_len) { /* Bound: the bytes, and the host's reading */
        int64_t n = linux_write(port, out + done, out_len - done);
        if (n > 0) {
            done += (uint32_t)n;
        } else if (n == -LINUX_EAGAIN) {
            struct linux_pollfd p = { .fd = (int32_t)port, .events = LINUX_POLLOUT };
            (void)linux_ppoll(&p, 1, NULL);
        } else if (n != -LINUX_EINTR) {
            port = -1; /* first: bedrock_die flushes */
            bedrock_die("sim=: the control port could not be written");
        }
    }
    out_len = 0;
}

static void say(const struct text* t) {
    if (out_len + t->n + 1 > sizeof out)
        sim_flush();
    memcpy(out + out_len, t->s, t->n);
    out_len += t->n;
    out[out_len++] = '\n';
}

static void begin_event(struct text* t) {
    t->n = 0;
    put(t, "event ");
    put_u64(t, ++events);
    put(t, " ");
    put_u64(t, now);
    put(t, " ");
}

static void event(const char* what, uint64_t v) {
    struct text t;
    begin_event(&t);
    put(&t, what);
    put_u64(&t, v);
    say(&t);
}

static void event_cell(const char* what, const struct cell* c, const char* after) {
    struct text t;
    begin_event(&t);
    put(&t, what);
    if (c != NULL)
        put_cell(&t, c);
    put(&t, after);
    say(&t);
}

void sim_presented(uint64_t frame) {
    event("present ", frame);
}

void sim_shown(uint64_t frame) {
    event("shown ", frame);
}

/* The line a slot's cell has begun, as an event. */
static void say_line(uint64_t slot) {
    struct party* p = &parties[slot];
    struct text   t;
    begin_event(&t);
    put(&t, "say ");
    put_u64(&t, slot);
    put(&t, " ");
    p->said[p->said_len] = 0;
    put(&t, p->said);
    say(&t);
    p->said_len = 0;
}

void sim_exited(const struct cell* c) {
    if (parties[c->index].said_len != 0)
        say_line(c->index); /* its last, without an end: the next cell here starts its own */
    struct text how = { .n = 0 };
    if (c->exit_code == SYS_EXIT_FAULTED) {
        put(&how, " fault");
    } else if (c->exit_code == SYS_EXIT_STOPPED) {
        put(&how, " stopped");
    } else {
        put(&how, " ");
        put_u64(&how, (uint64_t)c->exit_code);
    }
    how.s[how.n] = 0;
    event_cell("exit", c, how.s);
    if (c->index == gpu_slot)
        gpu_slot = -1; /* what the host has yet to say to it goes nowhere */
}

void sim_packet(const char* what, uint32_t way, uint64_t number, uint32_t size) {
    struct text t;
    begin_event(&t);
    put(&t, way == 0 ? "link 0>1 " : "link 1>0 ");
    put(&t, what);
    put(&t, " #");
    put_u64(&t, number);
    put(&t, " ");
    put_u64(&t, size);
    say(&t);
}

/* What a cell prints, a line an event, on its own thread. Not the GPU
 * cell's: it counts batches, which the host's GPU decides. */
void sim_said(const uint8_t* bytes, uint64_t n) {
    uint64_t slot = bedrock_thread() - 1;
    if (slot >= SLOTS_MAX || (int64_t)slot == gpu_slot)
        return;
    struct party* p = &parties[slot];
    for (uint64_t i = 0; i < n; i++) { /* Bound: one drain */
        if (bytes[i] != '\n') {
            if (p->said_len < sizeof p->said - 1)
                p->said[p->said_len++] = bytes[i] < ' ' ? ' ' : (char)bytes[i];
            continue;
        }
        say_line(slot);
    }
}

/* ---- The clock and the seed ------------------------------------------ */

uint64_t sim_now(void) {
    return now;
}

uint64_t sim_wall(void) {
    return EPOCH_NS + (now - START_NS);
}

/* SplitMix64 (Steele, Lea and Flood, 2014): a counter, mixed. */
static uint64_t mix(uint64_t x) {
    x ^= x >> 30;
    x *= UINT64_C(0xBF58476D1CE4E5B9);
    x ^= x >> 27;
    x *= UINT64_C(0x94D049BB133111EB);
    return x ^ x >> 31;
}
#define GOLDEN UINT64_C(0x9E3779B97F4A7C15)

static uint32_t party_of(uint64_t thread) {
    if (thread == BEDROCK_THREAD_FLUSH)
        return FLUSH;
    if (thread == 0 || thread > SLOTS_MAX)
        bedrock_die("sim=: more cells than a simulated run holds");
    return (uint32_t)(thread - 1);
}

void sim_random(void* buf, uint64_t n) {
    uint64_t  thread = bedrock_thread();
    uint64_t* s = thread == 0 ? &random_main : &parties[party_of(thread)].random;
    uint8_t*  p = buf;
    uint64_t  word = 0;
    for (uint64_t i = 0; i < n; i++) { /* Bound: SYS_RANDOM_MAX */
        if (i % 8 == 0)
            word = mix(seed + mix(thread + 1) + GOLDEN * ++*s);
        p[i] = (uint8_t)(word >> i % 8 * 8);
    }
}

uint64_t sim_draw(uint32_t way) {
    return mix(seed + mix(UINT64_MAX - way) + GOLDEN * ++random_link[way]);
}

void sim_timer_set(enum sim_timer which, uint64_t at) {
    timers[which] = at;
}

/* ---- The turn -------------------------------------------------------- */

/* Whether thread i runs the GPU's cell, its own or lent. */
static bool runs_gpu(uint32_t i) {
    const struct cell* c = i < bedrock_cell_count ? bedrock_cell(i) : NULL;
    return i == gpu_slot || (c != NULL && c->lent != NULL && c->lent->index == gpu_slot);
}

/* The ready thread that is first in this round's order, or NONE. The GPU's
 * cell is behind all others, whoever's thread runs it: how often it has
 * something to do is the host's doing, and must not come between two
 * others. */
static uint32_t pick(void) {
    uint32_t best = NONE;
    uint64_t best_rank = 0;
    for (uint32_t i = 0; i < PARTIES; i++) {
        const struct party* p = &parties[i];
        if (!p->made || (p->word != NULL && *p->word == p->seen))
            continue;
        uint64_t rank = mix(seed + GOLDEN * (round + 1) + mix(i + 1)) >> 24;
        rank += p->steps / STEPS_TURN << 40;
        rank |= runs_gpu(i) ? UINT64_C(1) << 63 : 0;
        if (best == NONE || rank < best_rank) {
            best = i;
            best_rank = rank;
        }
    }
    return failed ? NONE : best;
}

static void give(uint32_t to) {
    running = to;
    volatile uint32_t* word = to == NONE ? &turn : &parties[to].go;
    __atomic_store_n(word, to == NONE ? 0 : 1, __ATOMIC_RELEASE);
    if (linux_futex_wake(word, 1) < 0)
        bedrock_die("futex wake failed");
}

static void take(struct party* p) {
    while (__atomic_load_n(&p->go, __ATOMIC_ACQUIRE) == 0) { /* Bound: until its turn */
        int64_t r = linux_futex_wait(&p->go, 0);
        if (r != 0 && r != -LINUX_EAGAIN && r != -LINUX_EINTR)
            bedrock_die("futex wait failed");
    }
    p->go = 0;
    p->word = NULL;
}

void sim_thread(uint64_t thread) {
    struct party* p = &parties[party_of(thread)];
    p->word = NULL;
    p->made = true;
}

void sim_begin(void) {
    take(&parties[party_of(bedrock_thread())]);
}

void sim_wait(volatile uint32_t* word, uint32_t value) {
    if (bedrock_thread() == 0)
        bedrock_die("sim=: the main thread cannot wait for a cell's");
    uint32_t      me = party_of(bedrock_thread());
    struct party* p = &parties[me];
    p->word = word;
    p->seen = value;
    uint32_t next = pick();
    if (next == me) {
        p->word = NULL;
        return;
    }
    give(next);
    take(p);
}

/* The run cannot go on: the reason, an event tools/sim.py ends the run
 * with, and no thread is given the turn again. */
static void fail(const char* why, const struct cell* c) {
    event_cell(why, c, "");
    failed = true;
}

void sim_step(struct cell* c, bool asleep) {
    struct party* p = &parties[c->index];
    steps++;
    if (!runs_gpu(c->index)) { /* how many that one takes is the host's doing */
        p->steps++;
        if (!looking && ++paced > STEPS_FREE)
            now += STEP_NS;
    }
    if (steps == STEPS_MAX)
        fail("FAIL runaway: many steps and the instant does not end. Last to run:", c);
    if (!asleep && pick() == c->index)
        return;
    uint32_t seen = c->wake; /* in the hold the step ran in, as host.c says */
    bedrock_unlock();
    sim_wait(asleep ? &c->wake : NULL, seen);
    bedrock_lock();
}

/* ---- The instant ----------------------------------------------------- */

/* Until the turn is free. */
static void settle_threads(void) {
    uint64_t last = steps;
    uint64_t deadline = bedrock_host_ns() + STALL_NS;
    uint32_t held;
    while ((held = __atomic_load_n(&turn, __ATOMIC_ACQUIRE)) != 0) { /* Bound: STALL_NS */
        (void)linux_futex_wait_until(&turn, held, deadline);
        if (bedrock_host_ns() < deadline)
            continue;
        uint64_t so_far = __atomic_load_n(&steps, __ATOMIC_RELAXED);
        if (so_far == last) {
            uint32_t at = running;
            fail(
                "FAIL stall: 20 s of the host's time in one step of",
                at < bedrock_cell_count ? bedrock_cell(at) : NULL);
            return;
        }
        last = so_far;
        deadline = bedrock_host_ns() + STALL_NS;
    }
}

/* The host's descriptors served with the turn, then the turn handed on. */
static int64_t serve(int64_t timeout) {
    turn = 1;
    int64_t n = bedrock_events(timeout);
    give(pick());
    return n;
}

/* Until no thread is ready, the flush thread's writes are done and the
 * host's GPU has answered all it was asked. */
static void settle(void) {
    uint64_t last = steps;
    uint64_t deadline = bedrock_host_ns() + STALL_NS;
    while (!failed) { /* Bound: STEPS_MAX, STALL_NS */
        settle_threads();
        int64_t served = failed ? 0 : serve(0);
        if (failed || turn != 0)
            continue;
        bool quiet = gpu_slot < 0 || gpu_ring_idle();
        if (served == 0 && quiet)
            return;
        if (served == 0)
            (void)serve(1); /* the GPU's answers come through the port */
        if (steps != last) {
            last = steps;
            deadline = bedrock_host_ns() + STALL_NS;
        } else if (bedrock_host_ns() >= deadline) {
            fail(
                quiet ? "FAIL stall: a device stays ready and no cell runs, for 20 s"
                      : "FAIL stall: the host's GPU is busy after 20 s",
                NULL);
        }
    }
}

/* A change from outside, with the turn and before it is handed on. */
static void begin_instant(uint64_t at) {
    turn = 1;
    now = at;
    round++;
    steps = paced = 0;
    for (uint32_t i = 0; i < PARTIES; i++)
        parties[i].steps = 0;
}

static void end_instant(void) {
    give(pick());
    settle();
}

/* ---- Events ---------------------------------------------------------- */

/* The next event's time, or 0 for none, and at one time the first of the
 * timers in their order, then of the slots in theirs. */
static uint64_t next_due(uint32_t* which) {
    uint64_t at = 0;
    for (uint32_t i = 0; i < SIM_TIMERS; i++) {
        if (timers[i] != 0 && (at == 0 || timers[i] < at)) {
            at = timers[i];
            *which = i;
        }
    }
    bedrock_lock();
    for (uint32_t i = 0; i < bedrock_cell_count; i++) { /* Bound: the slots */
        uint64_t by = cell_wake_by(bedrock_cell(i));
        if (by != 0 && (at == 0 || by < at)) {
            at = by;
            *which = SIM_TIMERS + i;
        }
    }
    bedrock_unlock();
    return at < now && at != 0 ? now : at;
}

static void dispatch(uint32_t which) {
    if (which == SIM_ARRIVAL) {
        sim_link_arrive();
    } else if (which == SIM_VBLANK) {
        timers[which] = 0;
        bedrock_vblank();
    } else if (which == SIM_TICK) {
        timers[which] = 0;
        event("flush tick ", round);
        bedrock_tick();
    } else {
        struct cell* c = bedrock_cell(which - SIM_TIMERS);
        event_cell("wake", c, "");
        bedrock_lock();
        cell_wake(c);
        bedrock_unlock();
    }
}

static const char* run(uint64_t until, uint64_t count) {
    uint64_t last = count > UINT64_MAX - events ? UINT64_MAX : events + count;
    while (!failed && events < last) { /* Bound: count, STEPS_MAX */
        uint32_t which = 0;
        uint64_t at = next_due(&which);
        if (at == 0)
            return "idle";
        if (at > until) {
            now = until > now ? until : now;
            return "time";
        }
        begin_instant(at);
        dispatch(which);
        end_instant();
    }
    return failed ? "stall" : "events";
}

/* ---- Orders ---------------------------------------------------------- */

static void stop(const char* why) {
    struct text t = { .n = 0 };
    put(&t, "stop ");
    put_u64(&t, events);
    put(&t, " ");
    put_u64(&t, now);
    put(&t, " ");
    put(&t, why);
    say(&t);
}

static void answer(const char* s) {
    struct text t = { .n = 0 };
    put(&t, s);
    say(&t);
}

static void put_link(struct text* t) {
    static const char* const names[SIM_LINK_COUNTS] = {
        "sent=", "heard=", "overtaken=", "full=", "lost=", "unheard=", "waiting="
    };
    for (uint32_t k = 0; sim_link_is_open() && k < 2 * SIM_LINK_COUNTS; k++) {
        put(t, k < SIM_LINK_COUNTS ? " link0." : " link1.");
        put(t, names[k % SIM_LINK_COUNTS]);
        put_u64(t, sim_link_count(k / SIM_LINK_COUNTS, (enum sim_link_count)(k % SIM_LINK_COUNTS)));
    }
}

static void state(void) {
    static const char* const names[] = { "free", "runnable", "waiting", "done" };
    struct text              t = { .n = 0 };
    uint64_t                 when;
    const uint8_t*           pixels;
    uint32_t                 live = 0;
    put(&t, "state now=");
    put_u64(&t, now);
    put(&t, " period=");
    put_u64(&t, display_mode()->period_ns);
    put(&t, " presented=");
    put_u64(&t, display_presented(&pixels));
    put(&t, " shown=");
    put_u64(&t, display_frame(&when));
    put(&t, " shown_at=");
    put_u64(&t, when);
    put_link(&t);
    bedrock_lock();
    for (uint32_t i = 0; i < bedrock_cell_count; i++) { /* Bound: the slots */
        const struct cell* c = bedrock_cell(i);
        bool               lives = c->state == CELL_RUNNABLE || c->state == CELL_WAITING;
        live += lives;
        if (c->state == CELL_FREE || t.n > sizeof t.s - 80) /* live= still counts it */
            continue;
        put(&t, " cell");
        put_u64(&t, i);
        put(&t, "=");
        put(&t, (uint32_t)c->state < 4 ? names[c->state] : "?");
        if (cell_wake_by(c) != 0) {
            put(&t, "-until-");
            put_u64(&t, cell_wake_by(c));
        }
    }
    bedrock_unlock();
    put(&t, " live=");
    put_u64(&t, live);
    say(&t);
}

/* A word of the order at *s, compared and passed. */
static bool word(const char** s, const char* is) {
    uint32_t n = 0;
    while (is[n] != 0) { /* Bound: is */
        if ((*s)[n] != is[n])
            return false;
        n++;
    }
    if ((*s)[n] != 0 && (*s)[n] != ' ')
        return false;
    *s += n + ((*s)[n] == ' ');
    return true;
}

static bool number(const char** s, uint64_t* v) {
    uint32_t n = 0;
    *v = 0;
    while ((*s)[n] >= '0' && (*s)[n] <= '9') { /* Bound: 64 bits */
        uint64_t d = (uint64_t)((*s)[n++] - '0');
        if (*v > (UINT64_MAX - d) / 10)
            return false;
        *v = *v * 10 + d;
    }
    if (n == 0 || ((*s)[n] != 0 && (*s)[n] != ' '))
        return false;
    *s += n + ((*s)[n] == ' ');
    return true;
}

/* Input is an event of its own, at the time the clock stands at. */
static void order_input(const char* line) {
    struct text t;
    begin_event(&t);
    put(&t, "input ");
    put(&t, line);
    begin_instant(now);
    say(&t);
    input_script_line(line, display_mode());
    end_instant();
}

/* "<0, 1 or both> <setting> <value>": for the packets sent from now on. */
static bool order_link(const char* s) {
    static const char* const names[SIM_LINK_SETTINGS] = {
        "latency", "jitter", "rate", "queue", "loss", "reorder"
    };
    uint64_t i = 0;
    uint64_t value;
    bool     both = word(&s, "both");
    if (!both && (!number(&s, &i) || i > 1))
        return false;
    for (uint32_t k = 0; k < SIM_LINK_SETTINGS; k++) {
        if (!word(&s, names[k]))
            continue;
        return number(&s, &value) && *s == 0
            && sim_link_set((uint32_t)i, (enum sim_link_setting)k, value)
            && (!both || sim_link_set(1, (enum sim_link_setting)k, value));
    }
    return false;
}

/* "<name>": the shown frame as _build/sim/<name>.png of the share. A name
 * is letters, digits, - and _, so that it stays in that directory. */
static bool order_shot(const char* s) {
    static const char dir[] = "/garden/_build/sim/";
    char              path[96];
    uint32_t          n = sizeof dir - 1;
    memcpy(path, dir, n);
    for (; *s != 0; s++) { /* Bound: the path's room */
        bool good = (*s >= 'a' && *s <= 'z') || (*s >= 'A' && *s <= 'Z') || (*s >= '0' && *s <= '9')
                 || *s == '-' || *s == '_';
        if (!good || n > sizeof path - 6)
            return false;
        path[n++] = *s;
    }
    if (n == sizeof dir - 1)
        return false;
    memcpy(path + n, ".png", 5);
    return display_shot(path);
}

static bool order_do(const char* s) {
    if (word(&s, "input") && *s != 0) {
        order_input(s);
        return true;
    }
    if (word(&s, "shot"))
        return order_shot(s);
    return word(&s, "link") && order_link(s);
}

static void order(const char* s) {
    uint64_t until, count;
    if (word(&s, "run") && number(&s, &until) && number(&s, &count) && *s == 0) {
        stop(run(until, count));
    } else if (word(&s, "pass") && number(&s, &until) && *s == 0) {
        uint32_t which;
        if (next_due(&which) == 0) {
            now = until > now ? until : now;
            stop("time");
        } else {
            answer("error something is due");
        }
    } else if (word(&s, "do")) {
        answer(order_do(s) ? "ok" : "error the world does not take that order");
    } else if (word(&s, "state") && *s == 0) {
        state();
    } else if (word(&s, "halt") && *s == 0) {
        bedrock_lock();
        bedrock_halt(0);
    } else {
        answer("error no such order");
    }
    sim_flush();
}

int sim_readable(int64_t fd) {
    if (fd != port || port < 0)
        return 0;
    if (in_len == sizeof in)
        bedrock_die("sim=: an order longer than a line's room");
    int64_t n = linux_read(port, in + in_len, sizeof in - in_len);
    if (n < 0 && n != -LINUX_EAGAIN && n != -LINUX_EINTR)
        bedrock_die("sim=: the control port could not be read");
    in_len += n > 0 ? (uint32_t)n : 0;
    return 1;
}

/* The boot runs at the first instant, then the clock stands until an order
 * moves it. Between orders the agent port is served, so that a look through
 * the gateway runs what cells it needs at the time the clock stands at. Each
 * look has STEPS_MAX of its own and spends none of the instant's free steps,
 * so that however many there are, the clock stays. */
_Noreturn void sim_main(void) {
    turn = 1;
    end_instant();
    stop(failed ? "stall" : "events");
    sim_flush();
    for (;;) { /* Bound: until halt, or vzrun ends */
        uint32_t end = 0;
        while (end < in_len && in[end] != '\n')
            end++;
        if (end == in_len) {
            looking = true;
            steps = 0;
            (void)serve(-1);
            settle();
            looking = false;
            sim_flush();
            continue;
        }
        char line[LINE_MAX];
        memcpy(line, in, end);
        line[end] = 0;
        in_len -= end + 1;
        for (uint32_t i = 0; i < in_len; i++)
            in[i] = in[end + 1 + i];
        order(line);
    }
}

/* ---- The word -------------------------------------------------------- */

/* Words whose devices are a person's, another machine's or a secret's, or
 * another life of Bedrock, whose clock would start again, and a compiler
 * that is a process of its own on the host's time. */
static const char* const refused[] = {
    "window=",     "panel=", "input=",    "dhcp=",       "quic=",        "quic_client=",
    "peer=",       "vault=", "gardenap=", "restart=",    "system=",      "replicator=",
    "storeowner=", "slot=",  "pi5debug=", "bootreport=", "buildworker=", "paired=",
};

void sim_open(const char** envp, bool binaries, int64_t gpu) {
    const char* value = NULL;
    for (uint32_t i = 0; i < 64 && envp[i] != NULL; i++) { /* Bound: as env_value's */
        const char* e = envp[i];
        if (e[0] == 's' && e[1] == 'i' && e[2] == 'm' && e[3] == '=')
            value = e + 4;
    }
    if (value == NULL)
        return;
    if (!number(&value, &seed) || *value != 0)
        bedrock_die("sim=: the seed is a number, 0 to 2^64 - 1");
    if (!binaries)
        bedrock_die("sim=: only with a line of binaries");
    for (uint32_t i = 0; i < 64 && envp[i] != NULL; i++) {
        for (uint32_t k = 0; k < sizeof refused / sizeof refused[0]; k++) {
            uint32_t n = 0;
            while (refused[k][n] != 0 && envp[i][n] == refused[k][n])
                n++;
            if (refused[k][n] == 0) {
                print_str(BEDROCK_STDERR, "bedrock: ");
                print_str(BEDROCK_STDERR, refused[k]);
                print_str(BEDROCK_STDERR, " does not go with sim=: its device is not simulated\n");
                bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
            }
        }
    }
    gpu_slot = gpu;
    bedrock_sim = true;
}

void sim_store_check(void) {
    if (store_flushed() != 1)
        bedrock_die("sim=: the store is not a blank one made for this run");
}

void sim_port_open(void) {
    port = port_host_open(1 + PORT_PEER);
    if (port < 0)
        bedrock_die("sim=: no peer port to take orders on: run with tools/sim.py");
    bedrock_watch(port);
}
