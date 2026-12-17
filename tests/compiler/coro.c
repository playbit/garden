/* N6. A cooperative scheduler for scalar G programs. Main uses
 * the fixed native stack. Each other slot keeps one 64 KiB pool run
 * across generations. Only positive capabilities go to Bedrock. */
#include "cell/cell.h"
#include "lang/co.h"

struct context {
    uint64_t x[12], d[8], sp, fpcr;
};
_Static_assert(sizeof(struct context) == 176, "context.S");
void    app_switch(struct context* save, const struct context* next);
void    app_coro_begin(void);
int64_t app_monotime(void);
void    app_print_uint(uint64_t x);
void    app_print_flush(void);

enum state {
    FREE,
    RUNNING,
    READY,
    SENDING,
    RECEIVING,
    AWAITING,
    SELECT,
    STARTING,
    WAIT_CELL,
    DONE
};
struct offer {
    int64_t  h;
    uint64_t word;
};
enum { DISABLED = 0, UNTIL = 1 }; /* local handles are negative */
struct task {
    struct context regs;
    uintptr_t      top;
    uint32_t       generation, next;
    enum state     state;
    uint32_t       awaiter, waiting;
    uint64_t       child;
    struct offer   offers[FN_PARAMS_MAX];
    uint32_t       count, filled, chosen, timer;
    bool           fallback;
    int64_t        deadline;
    uint64_t       word;
    bool           accepted, canceled, dropped;
};

struct queue {
    uint32_t first, last;
};
struct channel {
    uint32_t generation, writers, readers;
    uint32_t start, capacity, head, count;
};
struct ends {
    int64_t tx, rx;
};

/* Charge the control's eight-byte entry header and one word per slot
 * (lang/crt.c g_stride). The fixed element size needs no stored header. */
static uint64_t       words[CO_CHANNEL_BYTES_MAX / 16];
static struct channel channels[CO_CHANNELS_MAX + 1];
static struct task    tasks[CO_FRAMES_MAX + 1];
static struct queue   runnable;
static uint32_t       current = 1;
static struct queue   waiting;
static uint32_t       sleepers;
static uint32_t       watchers;

static void write_text(const char* s) {
    size_t len = 0;
    while (s[len])
        ++len;
    cell_write(s, len);
}

static _Noreturn void fail(const char* s) {
    write_text(s);
    __asm__ volatile("brk #0");
    __builtin_unreachable();
}

/* A slot belongs to at most one list. Cancellation unlinks its node
 * immediately, before another coroutine can accept a withdrawn send. */
static void push(struct queue* q, uint32_t id) {
    if (q->last)
        tasks[q->last].next = id;
    else
        q->first = id;
    q->last = id;
    tasks[id].next = 0;
}

static uint32_t pop(struct queue* q) {
    uint32_t id = q->first;
    cell_assert(id != 0);
    q->first = tasks[id].next;
    if (!q->first)
        q->last = 0;
    return id;
}

static void remove_wait(struct queue* q, uint32_t id) {
    uint32_t prev = 0;
    for (uint32_t i = q->first; i; i = tasks[i].next) {
        if (i == id) {
            if (prev)
                tasks[prev].next = tasks[i].next;
            else
                q->first = tasks[i].next;
            if (q->last == id)
                q->last = prev;
            return;
        }
        prev = i;
    }
    cell_assert(0);
}

static void ready(uint32_t id) {
    struct task* t = &tasks[id];
    if (t->state == SENDING || t->state == RECEIVING || t->state == SELECT) {
        remove_wait(&waiting, id);
        if (t->deadline) {
            --sleepers;
            t->deadline = 0;
        }
    }
    if (t->state == STARTING || t->state == WAIT_CELL)
        --watchers;
    t->state = READY;
    push(&runnable, id);
}

/* Selects found due at one reading run in deadline order. Break ties
 * in slot order as in lang/crt.c g_wake_due. A deadline is live only
 * until the instant that ANY case wins. */
static uint32_t earliest(void) {
    uint32_t first = 0;
    for (uint32_t i = 1; i <= CO_FRAMES_MAX; ++i) {
        const struct task* t = &tasks[i];
        if (t->state == SELECT && t->deadline && (!first || t->deadline < tasks[first].deadline))
            first = i;
    }
    return first;
}

static void wake_due(int64_t now) {
    while (sleepers) {
        uint32_t first = earliest();
        cell_assert(first != 0);
        if (tasks[first].deadline > now)
            break;
        tasks[first].chosen = tasks[first].timer;
        ready(first);
    }
}

static uint32_t index_of(int64_t h);

static _Noreturn void deadlock(void) {
    write_text("fatal: every coroutine is asleep\n");
    for (uint32_t i = 1; i <= CO_FRAMES_MAX; ++i) {
        const struct task* t = &tasks[i];
        if (t->state != SENDING && t->state != RECEIVING && t->state != AWAITING
            && t->state != SELECT)
            continue;
        write_text(i == 1 ? "  main" : "  coro");
        if (t->state == AWAITING)
            write_text(": await of coro\n");
        else if (t->state == SELECT) {
            bool any = false;
            for (uint32_t j = 0; j < t->count; ++j) {
                if (t->offers[j].h >= 0)
                    continue;
                write_text(any ? ", " : ": select on channel ");
                app_print_uint(index_of(t->offers[j].h));
                app_print_flush();
                any = true;
            }
            write_text(any ? "\n" : ": select with no enabled cases\n");
        } else {
            write_text(t->state == SENDING ? ": send on channel " : ": recv on channel ");
            app_print_uint(t->waiting);
            app_print_flush();
            write_text("\n");
        }
    }
    cell_exit(2);
}

/* Taking a result consumes it in Bedrock, even when an ENDED
 * notification was dispatched before anyone called await. */
static int take_cell(uint64_t h, uint64_t* code) {
    int64_t result = hcall(SYS_OP_CELL_TAKE, h, 0, 0, 0, 0, 0);
    if (result == SYS_E_AGAIN)
        return -1;
    if (result == SYS_E_CLOSED || result == SYS_E_INVALID || result == SYS_E_RIGHTS)
        return 0;
    if (result < 0)
        fail("await: Bedrock refused Cell completion\n");
    *code = (uint64_t)(result + SYS_EXIT_FAULTED);
    return 1;
}

static void cell_end(uint64_t h, bool ended) {
    for (uint32_t i = 1; i <= CO_FRAMES_MAX; ++i) {
        struct task* t = &tasks[i];
        if (t->state != WAIT_CELL || t->child != h)
            continue;
        int result = ended ? take_cell(h, &t->word) : 0;
        cell_assert(result >= 0);
        t->accepted = result != 0;
        ended = false;
        ready(i);
    }
}

void app_forget_cell(uint64_t h) {
    if (watchers)
        cell_end(h, false);
}

static void notices(void) {
    const struct sys_event* e;
    while ((e = cell_event_next())) {
        if (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
            struct sys_ended end = { 0 };
            if (e->kind == SYS_EVENT_ENDED) {
                cell_assert(e->size == sizeof end);
                memcpy(&end, e->payload, sizeof end);
                cell_end(e->endpoint, true);
            }
            for (uint32_t i = 1; i <= CO_FRAMES_MAX; ++i) {
                struct task* t = &tasks[i];
                if (t->state != STARTING || t->child != e->endpoint)
                    continue;
                if (e->kind == SYS_EVENT_ENDED && !(end.flags & SYS_ENDED_READY)
                    && end.code != SYS_EXIT_STOPPED)
                    fail("spawn: the cell ended in its start\n");
                ready(i);
                break;
            }
        } else if (e->kind == SYS_EVENT_MESSAGE) {
            fail("unexpected message in scalar program\n");
        }
        cell_event_done();
    }
}

static void dispatch(void) {
    for (;;) {
        notices();
        if (runnable.first)
            break;
        if (sleepers)
            wake_due(cell_wait_clock((uint64_t)tasks[earliest()].deadline));
        else if (watchers)
            (void)cell_wait();
        else
            deadlock();
    }
    uint32_t old = current;
    current = pop(&runnable);
    tasks[current].state = RUNNING;
    if (current != old)
        app_switch(&tasks[old].regs, &tasks[current].regs);
}

bool app_canceled(void) {
    return tasks[current].canceled;
}

void app_yield(void) {
    notices();
    if (sleepers)
        wake_due(app_monotime());
    ready(current);
    dispatch();
}

/* Negative handles distinguish local ownership from cell capabilities.
 * An await releases its slot before the task binding goes out of scope.
 * A stale drop must never cancel a new occupant of the same slot. */
enum kind { TASK = 1, TX, RX };
_Static_assert(CO_FRAMES_MAX < 256 && CO_CHANNELS_MAX < 256, "local handle index");

static int64_t handle(enum kind kind, uint32_t id, uint32_t gen) {
    return -(int64_t)(((uint64_t)gen << 10) | (id << 2) | kind);
}

static enum kind kind_of(int64_t h) {
    return (enum kind)((0 - (uint64_t)h) & 3);
}

static uint32_t index_of(int64_t h) {
    return (uint32_t)(0 - (uint64_t)h) >> 2 & 255;
}

static struct task* task_of(int64_t h) {
    uint32_t id = index_of(h);
    if (id <= 1 || id > CO_FRAMES_MAX)
        return NULL;
    struct task* t = &tasks[id];
    return h == handle(TASK, id, t->generation) && t->state != FREE ? t : NULL;
}

int64_t app_coro_spawn(uint64_t entry, uint64_t a, uint64_t b, uint64_t c, uint64_t d) {
    uint32_t id = 2;
    while (id <= CO_FRAMES_MAX && tasks[id].state != FREE)
        ++id;
    if (id > CO_FRAMES_MAX)
        fail("coroutines: more than G_COROUTINES_MAX live at once\n");
    struct task* t = &tasks[id];
    uintptr_t    top = t->top;
    if (!top) {
        const uint32_t bytes = 64 * 1024;
        void*          base = cell_pool_run(bytes / SYS_PAGE_SIZE);
        if (!base)
            fail("coroutines: no RAM for a frame of coro\n");
        top = (uintptr_t)base + bytes;
    }
    cell_assert(t->generation != UINT32_MAX);
    *t = (struct task){
        .generation = t->generation + 1, .top = top, .canceled = tasks[current].canceled
    };
    t->regs.sp = top;
    t->regs.x[0] = entry;
    t->regs.x[1] = a;
    t->regs.x[2] = b;
    t->regs.x[3] = c;
    t->regs.x[4] = d;
    t->regs.x[11] = (uintptr_t)app_coro_begin;
    ready(id);
    return handle(TASK, id, t->generation);
}

_Noreturn void app_coro_done(uint64_t word) {
    struct task* t = &tasks[current];
    t->word = word;
    t->state = t->dropped ? FREE : DONE;
    if (t->awaiter)
        ready(t->awaiter);
    dispatch();
    cell_assert(0);
    __builtin_unreachable();
}

int64_t app_await(int64_t h, void* result) {
    struct task* t = task_of(h);
    if (!t)
        return 0;
    if (t->state != DONE) {
        struct task* me = &tasks[current];
        if (me->canceled)
            return 0;
        cell_assert(t->awaiter == 0);
        t->awaiter = current;
        me->state = AWAITING;
        me->waiting = index_of(h);
        dispatch();
        if (t->state != DONE)
            return 0;
    }
    if (result)
        memcpy(result, &t->word, sizeof t->word);
    t->state = FREE;
    return 1;
}

static void cancel(uint32_t id) {
    struct task* t = &tasks[id];
    if (t->state == DONE) {
        t->state = FREE;
        return;
    }
    t->dropped = true;
    t->canceled = true;
    if (t->state == AWAITING) {
        tasks[t->waiting].awaiter = 0;
        ready(id);
    } else if (t->state == SENDING || t->state == RECEIVING || t->state == WAIT_CELL) {
        ready(id);
    }
}

/* First fit among the live ring buffers. Each collision skips at
 * least one entire extent. Unbuffered channels consume no slots. */
static uint32_t reserve(uint32_t count) {
    uint32_t start = 0;
    for (uint32_t round = 0; round <= CO_CHANNELS_MAX; ++round) {
        if (start + count > sizeof words / sizeof words[0])
            break;
        uint32_t next = start;
        for (uint32_t i = 1; i <= CO_CHANNELS_MAX; ++i) {
            const struct channel* ch = &channels[i];
            uint32_t              end = ch->start + ch->capacity;
            if ((ch->readers || ch->writers) && ch->start < start + count && end > next)
                next = end;
        }
        if (next == start)
            return start;
        start = next;
    }
    fail("channel: no room for the declared buffer\n");
}

struct ends app_channel(int64_t capacity) {
    if ((uint64_t)capacity > sizeof words / sizeof words[0])
        fail("channel: buffer exceeds G_CHANNEL_BYTES_MAX bytes\n");
    uint32_t id = 1;
    while (id <= CO_CHANNELS_MAX && (channels[id].readers || channels[id].writers))
        ++id;
    if (id > CO_CHANNELS_MAX)
        fail("channel: more than G_CHANNELS_MAX channels live at once\n");
    struct channel* ch = &channels[id];
    uint32_t        n = (uint32_t)capacity;
    cell_assert(ch->generation != UINT32_MAX);
    *ch = (struct channel){
        .generation = ch->generation + 1,
        .writers = 1,
        .readers = 1,
        .capacity = n,
        .start = n ? reserve(n) : 0
    };
    return (struct ends){ handle(TX, id, ch->generation), handle(RX, id, ch->generation) };
}

static struct channel* channel_of(int64_t h, enum kind kind) {
    uint32_t id = index_of(h);
    if (!id || id > CO_CHANNELS_MAX || (kind != TX && kind != RX))
        return NULL;
    struct channel* ch = &channels[id];
    if (h != handle(kind, id, ch->generation) || !(kind == TX ? ch->writers : ch->readers))
        return NULL;
    return ch;
}

int64_t app_local_clone(int64_t h) {
    enum kind       kind = kind_of(h);
    struct channel* ch = channel_of(h, kind);
    if (!ch)
        return 0;
    uint32_t* count = kind == TX ? &ch->writers : &ch->readers;
    if (*count == UINT32_MAX)
        return 0;
    ++*count;
    return h;
}

/* A single FIFO covers all pending operations, at most CO_FRAMES_MAX
 * coroutines of FN_PARAMS_MAX cases each. Taking one offer removes
 * every other case in that select before the peer can run again.
 * Closure (word == NULL) asks a selector to retry in source order. */
static bool match(int64_t h, uint64_t* word) {
    for (uint32_t id = waiting.first; id; id = tasks[id].next) {
        struct task* t = &tasks[id];
        for (uint32_t j = 0; j < t->count; ++j) {
            struct offer a = t->offers[j];
            if (a.h != h)
                continue;
            if (word) {
                if (kind_of(h) == TX)
                    *word = a.word;
                else
                    t->word = *word;
                t->chosen = j + 1;
                t->accepted = true;
            }
            ready(id);
            return true;
        }
    }
    return false;
}

int64_t app_local_drop(int64_t h) {
    enum kind kind = kind_of(h);
    if (kind == TASK) {
        if (task_of(h))
            cancel(index_of(h));
        return 1;
    }
    struct channel* ch = channel_of(h, kind);
    if (!ch)
        return 0;
    if (kind == TX) {
        if (--ch->writers)
            return 1;
    } else {
        if (--ch->readers)
            return 1;
        ch->count = 0;
    }
    int64_t opposite = handle(kind == TX ? RX : TX, index_of(h), ch->generation);
    while (match(opposite, NULL)) {}
    return 1;
}

static void buffer_word(struct channel* ch, uint64_t word) {
    cell_assert(ch->count < ch->capacity);
    words[ch->start + (ch->head + ch->count) % ch->capacity] = word;
    ++ch->count;
}

/* 1 accepted, 0 closed, -1 not ready. */
static int try_send(int64_t tx, uint64_t word) {
    struct channel* ch = channel_of(tx, TX);
    if (!ch || !ch->readers)
        return 0;
    if (match(handle(RX, index_of(tx), ch->generation), &word))
        return 1;
    if (ch->count == ch->capacity)
        return -1;
    buffer_word(ch, word);
    return 1;
}

static int try_recv(int64_t rx, uint64_t* word) {
    struct channel* ch = channel_of(rx, RX);
    if (!ch)
        return 0;
    int64_t tx = handle(TX, index_of(rx), ch->generation);
    if (ch->count) {
        *word = words[ch->start + ch->head];
        ch->head = (ch->head + 1) % ch->capacity;
        --ch->count;
        uint64_t next;
        if (match(tx, &next))
            buffer_word(ch, next);
        return 1;
    }
    if (match(tx, word))
        return 1;
    return ch->writers ? -1 : 0;
}

static bool park(int64_t h, enum state state, uint64_t word) {
    struct task* me = &tasks[current];
    if (me->canceled)
        return false;
    me->waiting = index_of(h);
    me->accepted = false;
    me->deadline = 0;
    me->state = state;
    me->count = 1;
    me->offers[0] = (struct offer){ h, word };
    push(&waiting, current);
    dispatch();
    return me->accepted;
}

int64_t app_send(int64_t tx, uint64_t word) {
    int status = try_send(tx, word);
    return status >= 0 ? status : park(tx, SENDING, word);
}

int64_t app_recv(int64_t rx, uint64_t* word) {
    int status = try_recv(rx, word);
    if (status >= 0)
        return status;
    if (!park(rx, RECEIVING, 0))
        return 0;
    *word = tasks[current].word;
    return 1;
}

/* Evaluate all operands before registration. The result is 1-based in
 * source order among non-default arms. Zero chooses the default. */
void app_select_start(int64_t count, int64_t fallback) {
    struct task* me = &tasks[current];
    cell_assert((uint64_t)count <= FN_PARAMS_MAX);
    me->count = (uint32_t)count;
    me->filled = 0;
    me->fallback = fallback != 0;
    me->chosen = 0;
    me->accepted = false;
}

static void offer(int64_t h, uint64_t word) {
    struct task* me = &tasks[current];
    cell_assert(me->filled < me->count);
    me->offers[me->filled++] = (struct offer){ h, word };
}

void app_select_send(int64_t h, uint64_t word) {
    offer(h, word);
}

void app_select_recv(int64_t h) {
    offer(h, 0);
}

void app_select_until(int64_t enabled, int64_t deadline) {
    offer(enabled ? UNTIL : DISABLED, (uint64_t)deadline);
}

int64_t app_select_wait(void) {
    struct task* me = &tasks[current];
    cell_assert(me->filled == me->count);
    do {
        me->deadline = 0;
        for (uint32_t j = 0; j < me->count; ++j) {
            struct offer a = me->offers[j];
            if (a.h == DISABLED)
                continue;
            if (a.h == UNTIL) {
                if (app_monotime() >= (int64_t)a.word)
                    return j + 1;
                me->deadline = (int64_t)a.word;
                me->timer = j + 1;
                continue;
            }
            int status = kind_of(a.h) == TX ? try_send(a.h, a.word) : try_recv(a.h, &me->word);
            if (status >= 0) {
                me->accepted = status == 1;
                return j + 1;
            }
        }
        if (me->fallback)
            return 0;
        if (me->deadline)
            ++sleepers;
        me->state = SELECT;
        push(&waiting, current);
        dispatch();
    } while (!me->chosen);
    return me->chosen;
}

int64_t app_select_result(uint64_t* word) {
    struct task* me = &tasks[current];
    if (me->accepted && word)
        *word = me->word;
    return me->accepted;
}

void app_wait_until(int64_t deadline) {
    app_select_start(1, 0);
    app_select_until(1, deadline);
    (void)app_select_wait();
}

/* Main announces readiness at ROOT_START, after its initializers.
 * A same-binary child must accept the exact first message for its
 * checked entry before becoming ready. The address is a relocation
 * in the parent binary. No address is sent by CELL_FORK. */
const uint32_t cell_starts_itself = 1;
void           app_call_child(uint64_t entry, const uint64_t args[4]);

void app_root_ready(const struct sys_boot_info* boot) {
    if (boot->entry)
        fail("spawn: no such entry\n");
    if (boot->boot_cap && cell_cap_drop(boot->boot_cap) < 0)
        fail("drop boot\n");
    cell_ready();
}

void app_child(const struct sys_boot_info* boot, uint64_t tag, uint64_t n, uint64_t entry) {
    if (boot->entry != tag)
        return;
    uint64_t                args[4] = { 0 };
    const struct sys_event* e = cell_event_next();
    if (!e || e->kind != SYS_EVENT_MESSAGE || e->endpoint)
        fail("spawn: the cell has no first message\n");
    if (boot->boot_cap || n > 4 || e->size != n * sizeof(*args) || e->ncaps || e->entry_kinds)
        fail("spawn: the first message is not the entry's arguments\n");
    memcpy(args, e->payload, e->size);
    cell_event_done();
    cell_ready();
    app_call_child(entry, args);
    cell_exit(0);
}

struct optional_cell {
    uint64_t ok;
    int64_t  h;
};

/* CELL_FORK admits an existing child's start even if its Task gets
 * canceled before READY. No namespace bindings or boot grant here. */
struct optional_cell app_cell_spawn(
    uint64_t tag, uint64_t n, uint64_t a, uint64_t b, uint64_t c, uint64_t d) {
    cell_assert(tag > 1 && n <= 4);
    static uint64_t args[4];
    args[0] = a;
    args[1] = b;
    args[2] = c;
    args[3] = d;
    int64_t h = cell_fork_attached(tag, n ? args : NULL, n * sizeof(*args), NULL, 0, NULL);
    if (h == SYS_E_BUSY)
        return (struct optional_cell){ 0 };
    if (h <= 0)
        fail(
            "spawn: refused by Bedrock (no free cell slot, or no room in the machine's "
            "memory or in the program's share of it for the cell and its binary's .bss)\n");
    tasks[current].child = (uint64_t)h;
    tasks[current].state = STARTING;
    ++watchers;
    dispatch();
    return (struct optional_cell){ 1, h };
}

int64_t app_wait_cell(uint64_t h, uint64_t* code) {
    int status = take_cell(h, code);
    if (status >= 0)
        return status;
    struct task* me = &tasks[current];
    if (me->canceled)
        return 0;
    me->state = WAIT_CELL;
    me->child = h;
    me->accepted = false;
    ++watchers;
    dispatch();
    if (me->accepted)
        *code = me->word;
    return me->accepted;
}
