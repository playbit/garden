/* N6. A local, cooperative scheduler for scalar G programs. Main uses
 * the fixed native stack. Each other slot keeps one 64 KiB pool run
 * across generations. No handle or queued word goes to Bedrock. */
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

enum state { FREE, RUNNING, READY, SENDING, RECEIVING, AWAITING, TIMER, DONE };
struct task {
    struct context regs;
    uintptr_t      top;
    uint32_t       generation, next;
    enum state     state;
    uint32_t       awaiter, waiting;
    int64_t        deadline;
    uint64_t       word;
    bool           accepted, canceled, dropped;
};

struct queue {
    uint32_t first, last;
};
struct channel {
    uint32_t     generation, writers, readers;
    uint32_t     start, capacity, head, count;
    struct queue senders, receivers;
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
static uint32_t       earliest;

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
    tasks[id].state = READY;
    push(&runnable, id);
}

static void wake_due(int64_t now) {
    while (earliest && tasks[earliest].deadline <= now) {
        uint32_t id = earliest;
        earliest = tasks[id].next;
        ready(id);
    }
}

static _Noreturn void deadlock(void) {
    write_text("fatal: every coroutine is asleep\n");
    for (uint32_t i = 1; i <= CO_FRAMES_MAX; ++i) {
        const struct task* t = &tasks[i];
        if (t->state != SENDING && t->state != RECEIVING && t->state != AWAITING)
            continue;
        write_text(i == 1 ? "  main" : "  coro");
        if (t->state == AWAITING)
            write_text(": await of coro\n");
        else {
            write_text(t->state == SENDING ? ": send on channel " : ": recv on channel ");
            app_print_uint(t->waiting);
            app_print_flush();
            write_text("\n");
        }
    }
    cell_exit(2);
}

static void dispatch(void) {
    while (!runnable.first) {
        if (!earliest)
            deadlock();
        wake_due(cell_wait_clock((uint64_t)tasks[earliest].deadline));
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
    if (earliest)
        wake_due(app_monotime());
    ready(current);
    dispatch();
}

/* A select with one deadline. It stays pending even on cancellation.
 * Equal deadlines fire in slot order, as in lang/crt.c g_wake_due. */
void app_wait_until(int64_t deadline) {
    int64_t now = app_monotime();
    wake_due(now);
    if (deadline <= now)
        return;
    uint32_t* at = &earliest;
    while (
        *at
        && (tasks[*at].deadline < deadline || (tasks[*at].deadline == deadline && *at < current)))
        at = &tasks[*at].next;
    struct task* me = &tasks[current];
    me->state = TIMER;
    me->deadline = deadline;
    me->next = *at;
    *at = current;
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
    } else if (t->state == SENDING || t->state == RECEIVING) {
        struct channel* ch = &channels[t->waiting];
        remove_wait(t->state == SENDING ? &ch->senders : &ch->receivers, id);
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
        if (!--ch->writers)
            while (ch->receivers.first)
                ready(pop(&ch->receivers));
    } else if (!--ch->readers) {
        ch->count = 0;
        while (ch->senders.first)
            ready(pop(&ch->senders));
    }
    return 1;
}

static void buffer_word(struct channel* ch, uint64_t word) {
    cell_assert(ch->count < ch->capacity);
    words[ch->start + (ch->head + ch->count) % ch->capacity] = word;
    ++ch->count;
}

static void accept(uint32_t id) {
    tasks[id].accepted = true;
    ready(id);
}

static bool park(int64_t h, enum state state, struct queue* q) {
    struct task* me = &tasks[current];
    if (me->canceled)
        return false;
    me->waiting = index_of(h);
    me->accepted = false;
    me->state = state;
    push(q, current);
    dispatch();
    return me->accepted;
}

int64_t app_send(int64_t tx, uint64_t word) {
    struct channel* ch = channel_of(tx, TX);
    if (!ch || !ch->readers)
        return 0;
    if (ch->receivers.first) {
        uint32_t id = pop(&ch->receivers);
        tasks[id].word = word;
        accept(id);
    } else if (ch->count < ch->capacity) {
        buffer_word(ch, word);
    } else {
        tasks[current].word = word;
        return park(tx, SENDING, &ch->senders);
    }
    return 1;
}

int64_t app_recv(int64_t rx, uint64_t* word) {
    struct channel* ch = channel_of(rx, RX);
    if (!ch)
        return 0;
    if (ch->count) {
        *word = words[ch->start + ch->head];
        ch->head = (ch->head + 1) % ch->capacity;
        --ch->count;
        if (ch->senders.first) {
            uint32_t id = pop(&ch->senders);
            buffer_word(ch, tasks[id].word);
            accept(id);
        }
    } else if (ch->senders.first) {
        uint32_t id = pop(&ch->senders);
        *word = tasks[id].word;
        accept(id);
    } else {
        if (!ch->writers || !park(rx, RECEIVING, &ch->receivers))
            return 0;
        *word = tasks[current].word;
    }
    return 1;
}
