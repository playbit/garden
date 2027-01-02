/* N6. A cooperative scheduler for G programs. Main uses
 * the fixed native stack. Every other task runs on a pool run of its
 * function's size, kept for later tasks. Only positive capabilities
 * go to Bedrock. */
#include "cell/cell.h"
#include "cell/kvr.h"
#include "lang/co.h"
#include "lang/native/table.h"

struct context {
    uint64_t x[12], d[8], sp, fpcr;
};
_Static_assert(sizeof(struct context) == 176, "context.S");
void    app_switch(struct context* save, const struct context* next);
void    app_coro_begin(void);
int64_t app_cap_drop(int64_t h);
int64_t app_object_drop(int64_t h);
int64_t app_monotime(void);
void    app_print_uint(uint64_t x);
void    app_print_flush(void);

enum state {
    FREE,
    RUNNING,
    READY,
    AWAITING,
    SENDING, /* from here to WAIT_PROGRAM its offers are linked where it waits */
    RECEIVING,
    SELECT,
    STARTING,
    WAIT_CELL,
    WAIT_LOAN,
    WAIT_PROGRAM,
    DONE
};
/* Neither value can denote a local handle (nonzero generation). */
enum { REFUSED = -1 };
/* How a reader's values arrive. Other tasks run between a select taking a
 * value and its arm's receive, and one can close or move the reader. So the
 * select keeps this from when it takes the value. */
struct source {
    uint32_t size;  /* of a fixed or packed value within the cell, or 0 */
    bool     local; /* a handle within the cell */
    bool     replica, duplex;
};
/* One case of a select, or a send, a receive or a watch of a handle that
 * waits. While its task waits, it is in the list of what it waits for. It
 * lies in the frame of the operation, never in the task: the compiler
 * reserves the cases of a select in the frame that runs it. Another task can
 * read and answer them while their own is parked, since a stack never moves. */
struct offer {
    int64_t  h;
    uint64_t word;
    union {
        int64_t                    gift;
        const struct record_offer* record;
        const struct expected*     expected;
    };
    uint32_t      stride;
    uint32_t      task; /* whose it is while in a list, else 0 */
    struct offer *prev, *next;
};
struct waits {
    struct offer *first, *last;
};
_Static_assert(sizeof(struct offer) <= 48, "OFFER in src/sys/compiler/input/tasks.g");
/* An array stride is always a positive width at most SYS_MSG_MAX. */
enum { RECORD_OFFER = UINT32_MAX, MESSAGE_OFFER = UINT32_MAX - 1 };
enum { DISABLED = 0, UNTIL = 1 }; /* local handles are negative */
struct drops {
    uint32_t count;
    struct {
        uint32_t offset, skip;
    } item[];
};

struct task {
    struct row row;
    /* What every wait touches comes first and together. */
    struct task * prev, *next; /* in the one queue it is in */
    enum state    state;
    bool          retry;
    bool          blocked; /* in the queue of that name */
    bool          accepted, canceled, dropped;
    uint64_t      since; /* counts up with each wait */
    uint64_t      seq;   /* of a send that Bedrock has accepted but no one took */
    uint64_t      word;
    int64_t       then; /* what it receives from right after the send it makes, or 0 */
    int64_t       deadline;
    uint32_t      count, filled, chosen, timer;
    struct offer* offers; /* the count cases of the operation, until it ends */

    struct context       regs;
    uintptr_t            top;
    const char*          child_name;
    uint32_t             stack;
    uint64_t             kept, slots; /* data stacks of its arguments, and of its result */
    int64_t              result_stride;
    const struct layout* holder;
    uint64_t             header[8];
    uint32_t             strides[8];
    const struct drops*  owners;
    struct task*         awaiter;
    uint32_t             waiting; /* the index of the channel or task it waits for */
    struct sys_event*    packet;
    int64_t              selected;
    struct source        from; /* of selected */
    bool                 fallback;
    struct task *        up, *left, *right; /* in deadlines, while it waits for one */
    /* A peer deposits a message here before it wakes this task from a
     * select (select_buffer): a page, and a run for a value over one. */
    struct sys_event* selected_page;
    struct sys_event* selected_run;
    int64_t           outer;    /* as a channel's */
    uint32_t          released; /* owners before it have been visited */
};

struct queue {
    struct task *first, *last;
};
struct channel {
    struct row      row;
    uint32_t        writers, readers;
    uint32_t        start, capacity, head, count, stride, size, tail;
    int64_t         tx, rx;
    bool            shared, credit, closed, stored, record, narrow, duplex, endpoints;
    bool            strict, malformed, sole, foreign, replica, alias, live;
    uint8_t         batch, count_in, first, room, base;
    struct channel *below, *above; /* the buffers next to this one in its arena */
    uint64_t        saved;
    uint64_t        lo, hi;
    struct waits    senders, receivers; /* the oldest first */
    struct demand*  demand;             /* the one of the lists below it is in, or NULL */
    struct channel *before, *after;     /* in that list */
    uint32_t        slot;               /* of its pull in the ring, while asked */
    bool            outside;            /* counted in external */
    struct events*  events;
    /* A canceled pull leaves its event for the next waiter. An explicit
     * prefetch may fill a separate bounded queue behind that first page. */
    struct sys_event* arrived;
    int64_t           outer;    /* the owner whose value this is, while both are being released */
    uint32_t          released; /* fields of the newest queued message */
};
struct ends {
    int64_t tx, rx;
};
/* Channels whose receive credit in Bedrock is not what their readers need. */
struct demand {
    struct channel *first, *last;
};

/* Include the eight-byte header in the stride, as in lang/crt.c.
 * Fixed payloads need no stored length. */
static _Alignas(8) uint8_t arena[CO_CHANNEL_BYTES_MAX];
/* Variable arrays have a separate arena. Reserve a complete slot for
 * each transferable message and keep the element count with its data. */
enum {
    ARRAY_SIZE = CO_CHANNEL_BYTES_MAX + 1,
    PACKED_SIZE = ARRAY_SIZE + 1,
    SIZED_SIZE = ARRAY_SIZE + 2
};
static uint8_t* arrays;
/* What runs next, and the waits in no channel's lists. In one struct they are one
 * section of the 2,048 that a program can link (SECTIONS in
 * src/sys/compiler/linker.g). */
static struct {
    struct queue runnable;
    struct queue blocked;   /* by Bedrock having no room, the oldest first */
    struct waits watching;  /* for a handle, in the order of their tasks' slots */
    struct task* deadlines; /* the first to come, above the others */
    uint64_t     begun;
    uint32_t     selecting; /* tasks that wait in a select */
    uint32_t     unclocked; /* turns since the last look at the clock */
} sched;
static uint64_t readiness;
static int64_t  retiring; /* the innermost owner being released, a local handle */

/* The tasks and channels. The first few are part of the program, so most
 * programs take no memory for more. Main is task 1. */
enum { FIRST_TASKS = 2, FIRST_CHANNELS = 5 }; /* log2 */
static struct task    first_tasks[1 << FIRST_TASKS];
static struct channel first_channels[1 << FIRST_CHANNELS];
static struct table   tasks = {
    .size = sizeof(struct task),
    .first = FIRST_TASKS,
    .high = 1,
    .block = { (uint8_t*)first_tasks },
};
static struct table channels = {
    .size = sizeof(struct channel),
    .first = FIRST_CHANNELS,
    .block = { (uint8_t*)first_channels },
};

static struct task* current = &first_tasks[1];

static struct task* task_at(uint32_t id) {
    return table_row(&tasks, sizeof(struct task), FIRST_TASKS, id);
}

static struct channel* channel_at(uint32_t id) {
    return table_row(&channels, sizeof(struct channel), FIRST_CHANNELS, id);
}

static struct {
    /* Readers wait and no credit is out, the one that has waited longest first. */
    struct demand wanted;
    /* A credit is out and no reader waits. */
    struct demand unwanted;
    /* A pull is in the ring, and its result not yet read. */
    struct demand asked;
    /* Ring slots used since the first of those. */
    uint32_t slots;
    /* Channels that another cell can end a wait on. */
    uint32_t external;
} demands;
static struct {
    const char* name;
    uint64_t    entry, args[8];
} child;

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

static void push(struct queue* q, struct task* t) {
    t->prev = q->last;
    t->next = NULL;
    *(q->last ? &q->last->next : &q->first) = t;
    q->last = t;
}

static void unqueue(struct queue* q, struct task* t) {
    *(t->prev ? &t->prev->next : &q->first) = t->next;
    *(t->next ? &t->next->prev : &q->last) = t->prev;
}

static struct task* pop(struct queue* q) {
    struct task* t = q->first;
    cell_assert(t != NULL);
    unqueue(q, t);
    return t;
}

enum kind { TASK = 1, TX, RX };
static uint32_t  index_of(int64_t h);
static enum kind kind_of(int64_t h);
static bool      names(const struct channel* ch, int64_t h);

static struct channel* channel_named(int64_t h) {
    return h < 0 ? channel_at(index_of(h)) : NULL;
}

/* The list for waits on h, whose channel the caller has looked up. */
static struct waits* waits_at(struct channel* ch, int64_t h) {
    if (!ch)
        return &sched.watching;
    return kind_of(h) == TX ? &ch->senders : &ch->receivers;
}

static void withdraw(struct channel* ch) {
    struct demand* d = ch->demand;
    if (!d)
        return;
    *(ch->before ? &ch->before->after : &d->first) = ch->after;
    *(ch->after ? &ch->after->before : &d->last) = ch->before;
    ch->demand = NULL;
}

static void file(struct channel* ch, struct demand* d, struct channel* before) {
    ch->demand = d;
    ch->before = before;
    ch->after = before ? before->after : d->first;
    *(before ? &before->after : &d->first) = ch;
    *(ch->after ? &ch->after->before : &d->last) = ch;
}

/* Whether the first reader of one channel has waited longer than that of
 * another. The cases of one select count in source order. */
static bool longer(const struct channel* one, const struct channel* other) {
    const struct offer *a = one->receivers.first, *b = other->receivers.first;
    if (a->task == b->task)
        return a < b;
    return task_at(a->task)->since < task_at(b->task)->since;
}

/* Call after any change to a channel's waiters, ends, credit, batch, closed
 * or shared. Keeps the channel in the list for what pulls() owes Bedrock.
 * Another task can close a global end while a select waits on it, and that
 * waiter is owed nothing. */
static void refile(struct channel* ch) {
    bool reads = ch->readers && ch->receivers.first;
    bool outside = ch->shared && (reads || (ch->writers && ch->senders.first));
    demands.external += (uint32_t)outside - (uint32_t)ch->outside;
    ch->outside = outside;
    withdraw(ch);
    if (!ch->rx || (ch->credit && reads))
        return;
    if (ch->credit)
        file(ch, &demands.unwanted, demands.unwanted.last);
    else if (reads && !ch->closed && !ch->batch) {
        /* A reader that now waits alone at the head can be older than the
         * last in the list. Bound: the channels that wait for a credit,
         * which only refused aliases do for long. */
        struct channel* before = demands.wanted.last;
        while (before && longer(ch, before))
            before = before->before;
        file(ch, &demands.wanted, before);
    }
}

static inline void changed(struct channel* ch) {
    if (ch->rx || ch->shared || ch->demand) /* else all within the cell */
        refile(ch);
}

/* The other end has gone to another cell. */
static void share(struct channel* ch) {
    ch->shared = true;
    changed(ch);
}

/* Puts each enabled case of the running task in the list of what it waits
 * for. The cases of one task are next to each other there, in source order.
 * A send can outlive its channel's record, as when it carries the last end
 * of it. Only Bedrock can complete that one. */
static void join(void) {
    struct task* t = current;
    t->since = ++sched.begun;
    /* Main has its record from the start, which never went through table_take. */
    uint32_t id = t == &first_tasks[1] ? 1 : t->row.id;
    for (uint32_t j = 0; j < t->count; ++j) {
        struct offer* a = &t->offers[j];
        if (a->h == DISABLED || a->h == UNTIL)
            continue;
        struct channel* ch = channel_named(a->h);
        if (ch && !names(ch, a->h))
            continue;
        struct waits* q = waits_at(ch, a->h);
        struct offer* before = q->last;
        /* Bound: the cases of all tasks that wait for a cell, a loan or init */
        while (q == &sched.watching && before && before->task > id)
            before = before->prev;
        a->task = id;
        a->prev = before;
        a->next = before ? before->next : q->first;
        *(before ? &before->next : &q->first) = a;
        *(a->next ? &a->next->prev : &q->last) = a;
        if (!ch)
            continue;
        changed(ch);
        if (kind_of(a->h) == TX && ch->tx && !t->seq)
            t->blocked = true;
    }
    if (t->blocked)
        push(&sched.blocked, t);
}

static void leave(struct offer* a) {
    struct channel* ch = channel_named(a->h);
    struct waits*   q = waits_at(ch, a->h);
    *(a->prev ? &a->prev->next : &q->first) = a->next;
    *(a->next ? &a->next->prev : &q->last) = a->prev;
    a->task = 0;
    if (ch)
        changed(ch);
}

/* Selects found due at one reading run in deadline order. Break ties
 * in slot order as in lang/crt.c g_wake_due. */
static bool sooner(const struct task* a, const struct task* b) {
    return a->deadline != b->deadline ? a->deadline < b->deadline : a->row.id < b->row.id;
}

/* Merges two heaps of deadlines. As in table.h, what a merge passes trades
 * its sides, so that a run of merges takes a logarithm of them for each. */
static struct task* merge(struct task* a, struct task* b) {
    struct task *root = NULL, *up = NULL, **at = &root;
    while (a && b) { /* Bound: the tasks with a deadline, each once */
        struct task* first = sooner(a, b) ? a : b;
        b = first == a ? b : a;
        a = first->right;
        first->right = first->left;
        first->up = up;
        *at = up = first;
        at = &first->left;
    }
    *at = a ? a : b;
    if (*at)
        (*at)->up = up;
    return root;
}

/* A deadline is live only until the instant that ANY case wins. */
static void forget_deadline(struct task* t) {
    struct task*  rest = merge(t->left, t->right);
    struct task** at = !t->up ? &sched.deadlines : t->up->left == t ? &t->up->left : &t->up->right;
    *at = rest;
    if (rest)
        rest->up = t->up;
    t->deadline = 0;
}

/* One case has won, or the task is to look at all of them again. None is
 * left for another task to answer before this one runs. */
static void ready(struct task* t) {
    if (t->state >= SENDING) {
        cell_assert(t->state != DONE);
        for (uint32_t j = 0; j < t->count; ++j)
            if (t->offers[j].task)
                leave(&t->offers[j]);
        if (t->blocked)
            unqueue(&sched.blocked, t);
        t->blocked = false;
        if (t->state == SELECT) {
            --sched.selecting;
            if (t->deadline)
                forget_deadline(t);
        }
    }
    t->state = READY;
    push(&sched.runnable, t);
}

/* Turns since the last look at the clock, while some task sleeps. A look
 * is an exit of over a microsecond, which 16 turns made most of a private
 * exchange. With 256 a timer beside 50 us of work a turn was 13 ms late
 * (docs/measurements/native-turns.md). The count must not follow the time,
 * so that a simulated run repeats itself (docs/sim.md). */
enum { CLOCK_EVERY = 64 };

static void wake_due(int64_t now) {
    sched.unclocked = 0;
    while (sched.deadlines && sched.deadlines->deadline <= now) {
        struct task* t = sched.deadlines;
        t->chosen = t->timer;
        ready(t);
    }
}

/* Tasks that wake each other, or a stream of events, must yield to
 * deadlines. */
static void look(void) {
    if (sched.deadlines && ++sched.unclocked == CLOCK_EVERY)
        wake_due(app_monotime());
}

static _Noreturn void deadlock(void) {
    write_text("fatal: every coroutine is asleep\n");
    for (uint32_t i = 1; i <= tasks.high; ++i) {
        const struct task* t = task_at(i);
        if (t->state != SENDING && t->state != RECEIVING && t->state != AWAITING
            && t->state != SELECT)
            continue;
        write_text("  ");
        write_text(i == 1 ? (child.name ? child.name : "main") : "coro");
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

static void dispatch(void);

/* The operation has its answer, and its frame can go. */
static void operation_over(struct task* me) {
    me->offers = NULL;
    me->count = 0;
}

/* The running task waits for an event that names h. */
static void watch(enum state state, uint64_t h) {
    struct task* me = current;
    struct offer only = { .h = (int64_t)h };
    cell_assert(!me->offers);
    me->state = state;
    me->count = 1;
    me->offers = &only;
    join();
    dispatch();
    operation_over(me);
}

/* The first task in slot order that waits for h in one of two ways. */
static struct task* watcher(uint64_t h, enum state one, enum state other) {
    for (struct offer* a = sched.watching.first; a; a = a->next) {
        struct task* t = task_at(a->task);
        if ((uint64_t)a->h == h && (t->state == one || t->state == other))
            return t;
    }
    return NULL;
}

static void cell_end(uint64_t h, bool ended) {
    struct task* t;
    /* An await in a select is a borrow. Wake each to repoll in source
     * order, including when ownership moved. */
    while ((t = watcher(h, SELECT, WAIT_CELL))) {
        if (t->state == WAIT_CELL) {
            int result = ended ? take_cell(h, &t->word) : 0;
            cell_assert(result >= 0);
            t->accepted = result != 0;
            ended = false;
        }
        ready(t);
    }
}

/* An offered Memory or Display stays with its lender. A handle can
 * have one accepted loan. Include RETURNED events still in the CQ. */
static struct {
    uint64_t item[SYS_LOANS_MAX + SYS_CQ_ENTRIES];
    uint32_t count;
} loans;

int64_t app_offer(int64_t h) {
    return h > 0 ? -h : h;
}

static void loan_end(uint64_t h) {
    for (uint32_t k = 0; k < loans.count; ++k) {
        if (loans.item[k] != h)
            continue;
        loans.item[k] = loans.item[--loans.count];
        struct task* t;
        while ((t = watcher(h, WAIT_LOAN, WAIT_LOAN)))
            ready(t);
        return;
    }
}

void app_forget_cell(uint64_t h) {
    loan_end(h);
    cell_end(h, false);
}

static void    pulls(bool last);
static int64_t doze(void);
static void    channel_event(const struct sys_event* e);
static void    retire(const struct sys_event* e);

/* Init's answer to one resolve below: status zero with a Program, or a refusal. */
static bool program_event(const struct sys_event* e) {
    if (e->kind != SYS_EVENT_MESSAGE && e->kind != SYS_EVENT_CLOSED)
        return false;
    struct task* t = watcher(e->endpoint, WAIT_PROGRAM, WAIT_PROGRAM);
    if (!t)
        return false;
    int64_t status = SYS_E_INVALID;
    if (e->kind == SYS_EVENT_MESSAGE && e->size == sizeof status)
        memcpy(&status, e->payload, sizeof status);
    t->accepted = !status && e->ncaps == 1;
    if (t->accepted)
        t->word = e->caps[0];
    else
        retire(e);
    cell_assert(!cell_cap_drop((int64_t)e->endpoint));
    ready(t);
    return true;
}

static _Noreturn void start_failure(const char* name, int64_t code) {
    write_text(name ? "spawn cell " : "spawn prog");
    if (name)
        write_text(name);
    write_text(": the cell ended in its start (");
    if (code == SYS_EXIT_FAULTED) {
        write_text("faulted");
    } else {
        write_text(code < 0 ? "exit -" : "exit ");
        app_print_uint(code < 0 ? 0 - (uint64_t)code : (uint64_t)code);
        app_print_flush();
    }
    fail("); Bedrock's lines above say how\n");
}

static void notices(void) {
    const struct sys_event* e;
    while ((e = cell_event_next())) {
        if (e->kind == SYS_EVENT_READY || e->kind == SYS_EVENT_ENDED) {
            struct sys_ended end = { 0 };
            if (e->kind == SYS_EVENT_ENDED) {
                cell_assert(e->size == sizeof end);
                memcpy(&end, e->payload, sizeof end);
                ++readiness;
                cell_end(e->endpoint, true);
            }
            struct task* t = watcher(e->endpoint, STARTING, STARTING);
            if (t) {
                if (e->kind == SYS_EVENT_ENDED && !(end.flags & SYS_ENDED_READY)
                    && end.code != SYS_EXIT_STOPPED)
                    start_failure(t->child_name, end.code);
                ready(t);
            }
        } else if (e->kind == SYS_EVENT_RETURNED)
            loan_end(e->endpoint);
        else if (!program_event(e))
            channel_event(e);
        cell_event_done();
    }
}

/* The stacks of the running task's last result (stack.c). */
extern uint64_t app_stack_kept;
void            app_stack_give(uint64_t slots);
void*           app_stack_copy(int64_t*, const void*, int64_t, int64_t, int64_t);

static bool awaited(void);

static void dispatch(void) {
    for (;;) {
        notices();
        pulls(!sched.runnable.first);
        /* After a push no task can run, and doze reads the clock. */
        if (!demands.asked.first)
            look();
        if (sched.runnable.first)
            break; /* Whatever has arrived since waits for its turn. */
        if (!demands.asked.first && cell_event_peek(0))
            continue;
        if (awaited())
            wake_due(doze());
        else
            deadlock();
    }
    struct task* old = current;
    old->kept = app_stack_kept;
    current = pop(&sched.runnable);
    current->state = RUNNING;
    app_stack_kept = current->kept;
    if (current != old)
        app_switch(&old->regs, &current->regs);
}

/* The receive or select that asks has taken a message from another cell. */
static bool taken;

/* A task whose peer keeps up finds a message each time it asks, and never
 * waits. Let the tasks that can run go first, as when it does wait: it
 * then holds its message in the same way until it runs again. */
static void turn(void) {
    if (!taken)
        return;
    look();
    if (!sched.runnable.first)
        return;
    ready(current);
    dispatch();
}

bool app_canceled(void) {
    return current->canceled;
}

void app_yield(void) {
    notices();
    if (sched.deadlines)
        wake_due(app_monotime());
    ready(current);
    dispatch();
}

/* Negative handles distinguish local ownership from cell capabilities.
 * An await releases its slot before the task binding goes out of scope.
 * A stale drop must never cancel a new occupant of the same slot. */
_Static_assert(2 + TABLE_INDEX_BITS + TABLE_GENERATION_BITS == 63, "a local handle is negative");

static int64_t handle(enum kind kind, uint32_t id, uint64_t gen) {
    return -(int64_t)((gen << (2 + TABLE_INDEX_BITS)) | (id << 2) | kind);
}

static enum kind kind_of(int64_t h) {
    return (enum kind)((0 - (uint64_t)h) & 3);
}

static uint32_t index_of(int64_t h) {
    return (uint32_t)(0 - (uint64_t)h) >> 2 & ((1u << TABLE_INDEX_BITS) - 1);
}

static struct task* task_of(int64_t h) {
    uint32_t id = index_of(h);
    if (id <= 1 || id > tasks.high)
        return NULL;
    struct task* t = task_at(id);
    return h == handle(TASK, id, t->row.generation) && t->state != FREE ? t : NULL;
}

/* Storage for a task's value comes from the cell's free stacks. The
 * function below adds it to one set of the task's: kept for an argument,
 * until the body has placed it, or slots for the result, until an await
 * takes or copies it or the task is dropped. */
void* app_fill(uint64_t, const int64_t*, int64_t, int64_t, int64_t, const uint8_t*, uint64_t);
void* app_place(const struct layout*, uint32_t, uint64_t, const void*, const uint8_t*, uint64_t);

static void* task_copy(
    uint64_t* set, const int64_t* src, int64_t stride, const uint8_t* name, uint64_t where) {
    uint8_t own = 0;
    void*   dst = app_fill((uintptr_t)&own, src, *src, stride, 1, name, where);
    *set |= UINT64_C(1) << (own - 1);
    return dst;
}

static void* task_place(
    uint64_t*            set,
    const struct layout* table,
    uint32_t             type,
    const void*          src,
    const uint8_t*       name,
    uint64_t             where) {
    uint8_t own = 0;
    void*   dst = app_place(table, type, (uintptr_t)&own, src, name, where);
    *set |= UINT64_C(1) << (own - 1);
    return dst;
}

/* Large result storage was reserved first, above the copied arguments. */
static const uint64_t* task_result(const struct task* t) {
    if (t->result_stride >= -8192)
        return t->header;
    size_t width = (size_t)(-8192 - t->result_stride);
    return (const uint64_t*)(t->top - ((width + 15) & ~(size_t)15));
}

/* The compiler sizes each coroutine's stack for the function it runs. A
 * finished one's run of pages waits here, by its number of pages, for the
 * next of that size. So a cell has as many runs of a size as it had such
 * coroutines at once. The link lies in the STACK_LINK bytes at top
 * (program.g), above frames and results. */
enum { STACK_LINK = 16 };
static uintptr_t spare[SYS_STACK_SIZE / SYS_PAGE_SIZE + 1];

/* Memory for what waits in the cell: a page for a message, or a run for a
 * value over a page. The last one given back is the next one out. */
static void* spare_pages[2];

static void* take_pages(bool run) {
    void* p = spare_pages[run];
    if (!p)
        return cell_pool_run(run ? CO_CHANNEL_BYTES_MAX / SYS_PAGE_SIZE : 1);
    memcpy(&spare_pages[run], p, sizeof p);
    return p;
}

static void give_pages(bool run, struct sys_event** p) {
    if (!*p)
        return;
    memcpy(*p, &spare_pages[run], sizeof(void*));
    spare_pages[run] = *p;
    *p = NULL;
}

/* The next handle in the result of a dropped task, or false. A successful
 * await transferred these handles. A dropped task retains them, whether
 * cancellation came before or after DONE. */
static bool next_result(struct task* t, int64_t* value) {
    const uint64_t* words = task_result(t);
    while (t->owners && t->released < t->owners->count) {
        uint64_t word = words[t->owners->item[t->released].offset / 8];
        uint32_t skip = t->owners->item[t->released].skip;
        if (skip && !(uint8_t)word) {
            t->released += skip;
            continue;
        }
        t->released++;
        if (!skip) {
            *value = (int64_t)word;
            return true;
        }
    }
    return false;
}

static void finish_task(struct task* t) {
    app_stack_give(t->slots);
    t->slots = 0;
    give_pages(false, &t->selected_page);
    give_pages(true, &t->selected_run);
    t->state = FREE;
    table_give(&tasks, &t->row);
    uintptr_t* first = &spare[t->stack / SYS_PAGE_SIZE];
    *(uintptr_t*)t->top = *first;
    *first = t->top;
}

/* The lowest byte of the stack below top. */
static uintptr_t stack_bottom(const struct task* t) {
    return t->top + STACK_LINK - t->stack;
}

uint8_t app_private_scrub(uint8_t (*body)(void*), void* args, uintptr_t bottom, uintptr_t top);

/* A scrubbed function can be reached by both main and a coroutine.
 * The scheduler owns the stack and supplies both ends. The language
 * checker guarantees the call tree cannot suspend. */
uint8_t app_scrub_call(uint8_t (*body)(void*), void* args) {
    if (current == &first_tasks[1])
        return cell_scrub_call(body, args);
    return app_private_scrub(body, args, stack_bottom(current), current->top);
}

/* Large fixed results and fixed arguments share the initial stack
 * prefix, charged alongside the longest call path. Result strides
 * below -8192 encode sizes outside the -64-type range of holders. */
static uintptr_t reserve_fixed(struct task* t, size_t bytes) {
    cell_assert(bytes && bytes <= t->stack);
    uintptr_t sp = t->regs.sp - ((bytes + 15) & ~(size_t)15);
    cell_assert(sp >= stack_bottom(t));
    t->regs.sp = sp;
    return sp;
}

int64_t app_coro_spawn(
    uint64_t            entry,
    int64_t             stride,
    const struct drops* owners,
    uint32_t            width,
    uint32_t            bytes,
    uint64_t            first) {
    cell_assert(bytes && bytes <= SYS_STACK_SIZE && !(bytes % SYS_PAGE_SIZE));
    cell_assert(stride < 0 ? width && width <= bytes : !width && (!owners || !stride));
    if (owners) {
        cell_assert(owners->count && owners->count <= 64);
        for (uint32_t i = 0; i < owners->count; i++) {
            uint32_t offset = owners->item[i].offset;
            cell_assert(!(offset % 8) && offset / 8 < (width ? width / 8 : 1));
            cell_assert(owners->item[i].skip <= owners->count - i);
        }
    }
    uint32_t id = table_take(&tasks);
    if (!id)
        fail("coroutines: no RAM for another coroutine's record\n");
    struct task* t = task_at(id);
    uintptr_t*   idle = &spare[bytes / SYS_PAGE_SIZE];
    uintptr_t    top = *idle;
    if (top)
        *idle = *(uintptr_t*)top;
    else {
        void* base = cell_pool_run(bytes / SYS_PAGE_SIZE);
        if (!base)
            fail("coroutines: no RAM for a frame of coro\n");
        top = (uintptr_t)base + bytes - STACK_LINK;
    }
    cell_assert(t->state == FREE);
    *t = (struct task){ .row = t->row, .top = top, .stack = bytes, .canceled = current->canceled };
    t->result_stride = stride;
    t->regs.sp = top;
    t->regs.x[0] = entry;
    t->regs.x[1] = first;
    t->owners = owners;
    if (stride < 0) {
        cell_assert(stride >= -8);
        if (width > sizeof t->header) {
            t->regs.x[-stride] = reserve_fixed(t, width);
            t->result_stride = -8192 - (int64_t)width;
        } else {
            t->regs.x[-stride] = (uintptr_t)t->header;
            t->result_stride = -(int64_t)width;
        }
    }
    t->regs.x[11] = (uintptr_t)app_coro_begin;
    ready(t);
    return handle(TASK, id, t->row.generation);
}

/* A spawn cannot yield between creating the task and binding its
 * arguments. Copy each array before the caller can change it. */
void app_coro_arg(
    int64_t        h,
    uint32_t       index,
    uint64_t       value,
    int64_t        stride,
    const uint8_t* name,
    uint64_t       where) {
    struct task* t = task_of(h);
    cell_assert(t && t->state == READY && index < 8);
    if (!stride) {
        t->regs.x[index + 1] = value;
        return;
    }
    if (stride < 0) {
        cell_assert(stride >= -(int64_t)t->stack);
        uintptr_t sp = reserve_fixed(t, (size_t)-stride);
        memcpy((void*)sp, (const void*)(uintptr_t)value, (size_t)-stride);
        t->regs.x[index + 1] = sp;
        return;
    }
    t->regs.x[index + 1] = (uintptr_t)task_copy(
        &t->kept, (const int64_t*)(uintptr_t)value, stride, name, where);
}

void app_task_part(int64_t h, uint32_t index, uint32_t stride) {
    struct task* t = task_of(h);
    cell_assert(t && t->state == READY && index < 8 && stride);
    cell_assert(t->result_stride < 0 && index < (-t->result_stride) / 8);
    t->strides[index] = stride;
}

void app_assign(const struct layout*, uint32_t, void*, const void*);

/* Copy the complete sized record, including its array tail, before
 * the caller can resume. Only the destination owns moved handles. */
void app_task_record(
    int64_t              h,
    uint32_t             index,
    const void*          value,
    const struct layout* table,
    uint32_t             type,
    const uint8_t*       name,
    uint64_t             where) {
    struct task* t = task_of(h);
    cell_assert(t && t->state == READY && index < 8);
    t->regs.x[index + 1] = (uintptr_t)task_place(&t->kept, table, type, value, name, where);
}

/* The negative widths through 64 are fixed tuple headers. Keep
 * the holder type outside that range and match it at await. */
void app_task_holder(int64_t h, const struct layout* table, uint32_t type) {
    struct task* t = task_of(h);
    cell_assert(t && !t->result_stride && !t->owners && type && table);
    t->holder = table;
    t->result_stride = -64 - (int64_t)type;
}

/* A result that is not the function's own takes a stack after its last
 * statement. */
#define RESULT (const uint8_t*)"a coroutine's result", sizeof "a coroutine's result" - 1

static void retire_task(struct task* t);
static void drain(void);

_Noreturn void app_coro_done(uint64_t word) {
    struct task* t = current;
    if (!t->dropped && t->holder) {
        const void* src = (const void*)(uintptr_t)word;
        word = (uintptr_t)task_place(
            &t->slots, t->holder, (uint32_t)(-64 - t->result_stride), src, RESULT);
    } else if (!t->dropped && t->result_stride > 0) {
        word = (uintptr_t)task_copy(
            &t->slots, (const int64_t*)(uintptr_t)word, t->result_stride, RESULT);
    } else if (!t->dropped && t->result_stride < 0) {
        for (uint32_t i = 0; i < 8; i++)
            if (t->strides[i]) {
                const int64_t* src = (const int64_t*)(uintptr_t)t->header[i];
                t->header[i] = (uintptr_t)task_copy(&t->slots, src, t->strides[i], RESULT);
            }
    }
    app_stack_give(app_stack_kept);
    app_stack_kept = 0;
    t->word = word;
    if (!t->result_stride && t->owners)
        t->header[0] = word;
    t->state = DONE;
    if (t->dropped) {
        retire_task(t);
        drain();
    }
    if (t->awaiter)
        ready(t->awaiter);
    dispatch();
    cell_assert(0);
    __builtin_unreachable();
}

/* The awaiter waits for the task to end. NULL when there is no result to
 * collect: an old handle, or the awaiter was canceled first. */
static struct task* wait_task(int64_t h) {
    struct task* t = task_of(h);
    if (!t || t->state == DONE)
        return t;
    struct task* me = current;
    if (me->canceled)
        return NULL;
    /* Coroutines can share a global's task. The last one gets the
     * result, and the others stay asleep. */
    t->awaiter = current;
    me->state = AWAITING;
    me->waiting = index_of(h);
    dispatch();
    /* If another one got it, the slot can hold a later task. */
    return task_of(h) == t && t->state == DONE ? t : NULL;
}

void app_own(uint64_t place, const void* value);

/* The result of a finished task is alone on its stacks (app_coro_done), so
 * an await hands them to the awaiter's place and copies nothing. The task
 * keeps them until then. 0 for None. */
uint64_t app_await_take(int64_t h, uint64_t place, int64_t stride) {
    struct task* t = wait_task(h);
    if (!t)
        return 0;
    cell_assert(stride && stride == t->result_stride && t->slots && !(t->slots & (t->slots - 1)));
    uint64_t value = t->word;
    app_own(place, (const void*)(uintptr_t)value);
    t->slots = 0;
    finish_task(t);
    return value;
}

/* A tuple's fixed part is copied, and each buffer or array in it goes to
 * the next of the places that slots names, counted from base. */
int64_t app_await_parts(int64_t h, void* result, int64_t stride, uint64_t slots, uint64_t base) {
    struct task* t = wait_task(h);
    if (!t)
        return 0;
    cell_assert(stride < 0 && stride == t->result_stride && !t->holder);
    memcpy(result, task_result(t), (size_t)-stride);
    for (uint32_t i = 0; i < 8; i++) {
        if (!t->strides[i])
            continue;
        cell_assert(slots != 0);
        app_own(base + (uint32_t)__builtin_ctzll(slots), (const void*)(uintptr_t)t->header[i]);
        slots &= slots - 1;
    }
    cell_assert(!slots);
    t->slots = 0;
    finish_task(t);
    return 1;
}

/* The result copied behind the tag of an option that the awaiter keeps. */
int64_t app_await(int64_t h, void* result, int64_t stride) {
    struct task* t = wait_task(h);
    if (!t)
        return 0;
    cell_assert(stride == t->result_stride);
    if (t->holder) {
        app_assign(t->holder, (uint32_t)(-64 - stride), result, (const void*)(uintptr_t)t->word);
    } else if (stride < 0) {
        size_t width = stride < -8192 ? (size_t)(-8192 - stride) : (size_t)-stride;
        memcpy(result, task_result(t), width);
    } else if (stride > 0) {
        const int64_t* src = (const int64_t*)(uintptr_t)t->word;
        app_stack_copy(result, src, *src, stride, 1);
    } else if (result)
        memcpy(result, &t->word, sizeof t->word);
    finish_task(t);
    return 1;
}

static struct channel* channel_of(int64_t h, enum kind kind);

/* The sends that Bedrock has accepted and not yet reported as taken or
 * closed, and the task that waits for each, or NULL after a post. A batch
 * can refill up to a CQ of pending slots before notices() has accounted for
 * the corresponding TAKEN or CLOSED events. */
enum { MAX_PENDING = SYS_SENDS_PENDING_MAX + SYS_CQ_ENTRIES };
static struct {
    struct {
        uint64_t     sequence;
        struct task* sender;
    } item[MAX_PENDING];
    uint32_t count;
} pending;

static void remember(uint64_t sequence, struct task* sender) {
    cell_assert(pending.count < MAX_PENDING);
    pending.item[pending.count].sequence = sequence;
    pending.item[pending.count++].sender = sender;
}

/* Takes one out of the table, which has room for no more than Bedrock lets
 * a cell have. The latest is often the next to end. */
static struct task* forget(uint64_t sequence) {
    for (uint32_t i = pending.count; i--;) {
        if (pending.item[i].sequence != sequence)
            continue;
        struct task* sender = pending.item[i].sender;
        pending.item[i] = pending.item[--pending.count];
        return sender;
    }
    fail("send: unexpected completion\n");
}

/* Whether anything outside the cell can still end a wait. If not and no
 * task can run, they all sleep forever. Bedrock completes a send that it has
 * accepted, even after another task closed the end it was made on. */
static bool awaited(void) {
    if (demands.external || sched.deadlines || sched.watching.first)
        return true;
    for (uint32_t i = 0; i < pending.count; ++i)
        if (pending.item[i].sender && !channel_of(pending.item[i].sender->offers[0].h, TX))
            return true;
    return false;
}

static void cancel(struct task* t) {
    if (t->state == DONE) {
        if (!t->dropped) /* else it is being released already */
            retire_task(t);
        return;
    }
    t->dropped = true;
    t->canceled = true;
    if (t->state == AWAITING) {
        if (task_at(t->waiting)->awaiter == t)
            task_at(t->waiting)->awaiter = NULL;
        ready(t);
    } else if (t->state == SENDING || t->state == RECEIVING || t->state == WAIT_CELL) {
        if (t->seq) {
            int64_t r = hcall(SYS_OP_MSG_WITHDRAW, t->seq, 0, 0, 0, 0, 0);
            if (!r)
                return; /* A completion is owed. */
            cell_assert(r == 1);
            cell_assert(forget(t->seq) == t);
            t->seq = 0;
        }
        ready(t);
        pulls(false);
    }
}

/* The channels with a ring buffer, by address: in arena, and in arrays. */
static struct channel* buffers[2];

/* First fit for a buffer of n bytes among those of its arena. Sets where it
 * starts and the buffer below it, or returns false. */
static bool reserve(uint32_t n, bool array, uint32_t* start, struct channel** below) {
    *start = 0;
    *below = NULL;
    for (struct channel* ch = buffers[array]; ch; ch = ch->above) { /* Bound: 16 bytes each */
        if (ch->start - *start >= n)
            break;
        *start = ch->start + ch->capacity * ch->stride;
        *below = ch;
    }
    return *start + n <= sizeof arena;
}

/* Puts a buffer above another (NULL for the first place), or takes it out. */
static void link_buffer(struct channel* ch, struct channel* below) {
    struct channel** at = below ? &below->above : &buffers[ch->size == ARRAY_SIZE];
    ch->below = below;
    ch->above = *at;
    if (ch->above)
        ch->above->below = ch;
    *at = ch;
}

static void unlink_buffer(struct channel* ch) {
    struct channel** at = ch->below ? &ch->below->above : &buffers[ch->size == ARRAY_SIZE];
    cell_assert(*at == ch);
    *at = ch->above;
    if (ch->above)
        ch->above->below = ch->below;
}

/* After an end of a channel goes. Frees the channel once neither is left
 * and its queue is empty. An end in a channel's own queue can be its last,
 * so this may come twice for one channel. */
static void channel_free(struct channel* ch) {
    if (!ch->live || ch->readers || ch->writers || ch->count)
        return;
    cell_assert(!ch->tx && !ch->rx);
    /* Another task can close a global end while one waits on it. The next
     * channel in this record is not that one's. */
    while (ch->senders.first)
        leave(ch->senders.first);
    while (ch->receivers.first)
        leave(ch->receivers.first);
    cell_assert(!ch->demand && !ch->outside);
    ch->live = false;
    if (ch->capacity)
        unlink_buffer(ch);
    give_pages(false, &ch->arrived);
    table_give(&channels, &ch->row);
}

struct ends app_wire_channel(int64_t depth);

struct ends app_fixed_channel(int64_t capacity, uint32_t size) {
    cell_assert(
        size <= CO_CHANNEL_BYTES_MAX - 8 || size == ARRAY_SIZE || size == SIZED_SIZE
        || size == PACKED_SIZE);
    uint32_t stride = size ? 8 + ((size + 7u) & ~7u) : 16;
    if (size == ARRAY_SIZE)
        stride = 16 + SYS_MSG_MAX;
    if (size == SIZED_SIZE || size == PACKED_SIZE)
        stride = CO_CHANNEL_VBYTES;
    if ((uint64_t)capacity > sizeof arena / stride)
        fail("channel: buffer exceeds G_CHANNEL_BYTES_MAX bytes\n");
    uint32_t        n = (uint32_t)capacity, start = 0;
    struct channel* below = NULL;
    if (n && !reserve(n * stride, size == ARRAY_SIZE, &start, &below)) {
        if (size != ARRAY_SIZE)
            fail("channel: no room for the declared buffer\n");
        if (capacity > SYS_CHANNEL_DEPTH)
            fail("channel: buffer exceeds G_CHANNEL_BYTES_MAX bytes\n");
        return app_wire_channel(capacity);
    }
    uint32_t id = table_take(&channels);
    if (!id)
        fail("channel: no RAM for another channel's record\n");
    struct channel* ch = channel_at(id);
    cell_assert(!ch->live && !ch->arrived);
    *ch = (struct channel){
        .row = ch->row,
        .live = true,
        .writers = 1,
        .readers = 1,
        .capacity = n,
        .size = size,
        .stride = stride,
        .start = start
    };
    if (n)
        link_buffer(ch, below);
    return (struct ends){ handle(TX, id, ch->row.generation), handle(RX, id, ch->row.generation) };
}

struct ends app_array_channel(int64_t capacity) {
    if (capacity > SYS_CHANNEL_DEPTH)
        return app_fixed_channel(capacity, SIZED_SIZE);
    if (capacity && !arrays) {
        arrays = cell_pool_run(CO_CHANNEL_BYTES_MAX / SYS_PAGE_SIZE);
        if (!arrays)
            fail("channel: no RAM for variable slots\n");
    }
    return app_fixed_channel(capacity, ARRAY_SIZE);
}

/* A local-only sized record is not constrained by SYS_MSG_MAX.
 * A parked sender's data stack remains live until the transfer. */
struct ends app_packed_channel(int64_t capacity) {
    return capacity <= SYS_CHANNEL_DEPTH
             ? app_array_channel(capacity)
             : app_fixed_channel(capacity, PACKED_SIZE);
}

struct ends app_sized_channel(int64_t capacity) {
    return app_fixed_channel(capacity, SIZED_SIZE);
}

struct sized {
    const void* data;
    uint64_t    len;
};

/* Match g_buf_alloc. Store the live size and its bytes together.
 * Wrap only between entries, and leave a marker if space remains. */
static bool buffer_sized(struct channel* ch, const struct sized* msg) {
    uint8_t* base = arena + ch->start;
    uint32_t room = ch->capacity * CO_CHANNEL_VBYTES;
    uint64_t need = 8 + ((msg->len + 7) & ~UINT64_C(7));
    if (ch->count == ch->capacity || need > room)
        return false;
    if (ch->tail > ch->head) {
        if (ch->tail + need > room) {
            if (need > ch->head)
                return false;
            if (ch->tail < room)
                memset(base + ch->tail, 255, 8);
            ch->tail = 0;
        }
    } else if (ch->count && ch->tail + need > ch->head)
        return false;
    memcpy(base + ch->tail, &msg->len, 8);
    memcpy(base + ch->tail + 8, msg->data, msg->len);
    ch->tail += (uint32_t)need;
    ++ch->count;
    return true;
}

static void pop_sized(struct channel* ch, void* dst) {
    const uint8_t* base = arena + ch->start;
    uint32_t       room = ch->capacity * CO_CHANNEL_VBYTES;
    uint64_t       n = UINT64_MAX;
    if (ch->head < room)
        memcpy(&n, base + ch->head, 8);
    if (n == UINT64_MAX) {
        ch->head = 0;
        memcpy(&n, base, 8);
    }
    cell_assert(room - ch->head >= 8 && n <= room - ch->head - 8);
    cell_stack_claim_write(dst, 8 + n);
    if (ch->size == PACKED_SIZE) {
        cell_assert(n <= SYS_MSG_MAX);
        memcpy(dst, base + ch->head, 8 + n);
    } else
        memcpy(dst, base + ch->head + 8, n);
    ch->head += 8 + (((uint32_t)n + 7) & ~7u);
    if (!--ch->count)
        ch->head = ch->tail = 0;
}

/* A selected array stays in element units until a receiver or
 * buffer takes it. Private array slots carry the byte length. */
static void array_packet(void* dst, const uint64_t* src, uint32_t stride) {
    cell_assert(stride && *src <= SYS_MSG_MAX / stride);
    uint64_t bytes = *src * stride;
    memcpy(dst, &bytes, sizeof bytes);
    memcpy((uint8_t*)dst + sizeof bytes, src + 1, bytes);
}

/* A short array may end at the last mapped byte of a data stack.
 * Read just its count and the bytes present, never a whole slot. */
static void copy_value(void* dst, const void* src, uint32_t size) {
    if (size == PACKED_SIZE) {
        const struct sized* msg = src;
        cell_assert(msg->len <= SYS_MSG_MAX);
        memcpy(dst, &msg->len, 8);
        memcpy((uint8_t*)dst + 8, msg->data, msg->len);
        return;
    }
    if (size == SIZED_SIZE) {
        const struct sized* msg = src;
        /* Straight from the sender, so of any size. */
        cell_stack_claim_write(dst, msg->len);
        memcpy(dst, msg->data, msg->len);
        return;
    }
    if (size == ARRAY_SIZE) {
        uint64_t len;
        memcpy(&len, src, sizeof len);
        cell_assert(len <= SYS_MSG_MAX);
        size = (uint32_t)len + 8;
    }
    memcpy(dst, src, size);
}

static uint8_t* slot_at(struct channel* ch, uint32_t index) {
    uint8_t* base = ch->size == ARRAY_SIZE ? arrays : arena;
    return base + ch->start + index * ch->stride;
}

struct ends app_channel(int64_t capacity) {
    return app_fixed_channel(capacity, 0);
}

/* Whether h is an end of the channel now in the record, open or not. */
static bool names(const struct channel* ch, int64_t h) {
    return ch->live && h == handle(kind_of(h), ch->row.id, ch->row.generation);
}

static struct channel* channel_of(int64_t h, enum kind kind) {
    uint32_t id = index_of(h);
    if (!id || id > channels.high || (kind != TX && kind != RX))
        return NULL;
    struct channel* ch = channel_at(id);
    if (h != handle(kind, id, ch->row.generation) || !(kind == TX ? ch->writers : ch->readers))
        return NULL;
    return ch;
}

static struct source source_of(const struct channel* ch) {
    return (struct source){
        .size = ch->size,
        .local = !ch->rx && !ch->size,
        .replica = ch->replica,
        .duplex = ch->duplex
    };
}

/* The source of what this task receives next from h. */
static struct source incoming(int64_t h) {
    const struct task* me = current;
    if (me->selected) {
        cell_assert(me->selected == h);
        return me->from;
    }
    const struct channel* ch = channel_of(h, RX);
    cell_assert(ch != NULL);
    return source_of(ch);
}

int64_t app_replica_publish(
    const int64_t* tx, uint64_t generation, const uint8_t* name, size_t size) {
    struct channel* ch = channel_of(*tx, TX);
    return cell_replica_publish(ch ? ch->tx : 0, generation, name, size);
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

/* The oldest operation at this end. Taking it removes every other case of
 * its select before the peer can run again. Closure (word == NULL) asks a
 * selector to retry in source order. It leaves a send that Bedrock has
 * accepted to the TAKEN or CLOSED event that completes it. */
static bool match(struct channel* ch, enum kind kind, uint64_t* word) {
    struct offer* a = (kind == TX ? &ch->senders : &ch->receivers)->first;
    while (!word && a && task_at(a->task)->seq)
        a = a->next;
    if (!a)
        return false;
    struct task* t = task_at(a->task);
    if (word) {
        uint32_t size = ch->size;
        if ((size == SIZED_SIZE || size == PACKED_SIZE) && kind == TX && !*word) {
            if (!buffer_sized(ch, (const void*)(uintptr_t)a->word))
                return false;
        } else if (size == ARRAY_SIZE && a->stride && kind == TX) {
            array_packet((void*)(uintptr_t)*word, (const uint64_t*)(uintptr_t)a->word, a->stride);
        } else if (size) {
            /* The parked frame stays live until the copy finishes.
             * Neither peer can run between this and ready. */
            bool sender = kind == TX;
            copy_value(
                (void*)(uintptr_t)(sender ? *word : a->word),
                (const void*)(uintptr_t)(sender ? a->word : *word),
                size);
        } else if (kind == TX)
            *word = a->word;
        else
            t->word = *word;
        if (kind == RX)
            t->from = source_of(ch);
        t->chosen = (uint32_t)(a - t->offers) + 1;
        t->accepted = true;
    }
    ready(t);
    return true;
}

/* A peer deposits its message before waking the selecting task. Keep
 * the destination stable while registering the other arms. Only the
 * winning arm writes, so even a mixed select needs at most two runs. */
static void* select_buffer(uint32_t size) {
    struct task*       me = current;
    bool               wide = size > SYS_PAGE_SIZE && size < ARRAY_SIZE;
    struct sys_event** slot = wide ? &me->selected_run : &me->selected_page;
    if (!*slot)
        *slot = take_pages(wide);
    if (!*slot)
        fail("select: no RAM for a message\n");
    return *slot;
}

static struct sys_event* batch_pages;
static uint32_t          batch_mask;

static uint32_t reservation(const struct channel* ch) {
    return ((1u << ch->room) - 1) << ch->base;
}

static struct sys_event* queued(const struct channel* ch, uint32_t offset) {
    cell_assert(offset < ch->room && ch->base + ch->room <= SYS_CQ_ENTRIES);
    return &batch_pages[ch->base + (ch->first + offset) % ch->room];
}

static void retire(const struct sys_event* e) {
    for (uint32_t i = 0; i < e->ncaps; ++i)
        if ((int64_t)e->caps[i] > 0 && cell_cap_drop((int64_t)e->caps[i]) < 0)
            fail("recv: cannot retire malformed attachment\n");
}

static void deliver(int64_t h, const struct sys_event* e) {
    struct channel* ch = channel_at(index_of(h));
    struct offer*   a = ch->receivers.first;
    if (a) {
        cell_assert(a->h == h);
        struct task*      t = task_at(a->task);
        struct sys_event* dst = t->packet;
        if (t->state == SELECT) {
            dst = t->selected_page;
            cell_assert(a->word == (uintptr_t)dst);
            t->from = source_of(ch);
            t->chosen = (uint32_t)(a - t->offers) + 1;
        }
        cell_assert(dst != NULL);
        memcpy(dst, e, sizeof *e);
        t->accepted = true;
        ready(t);
        return;
    }
    if (ch->stored) {
        *queued(ch, ch->count_in) = *e;
        ch->count_in++;
        return;
    }
    if (!ch->arrived)
        ch->arrived = take_pages(false);
    if (!ch->arrived)
        fail("recv: no RAM for a message\n");
    memcpy(ch->arrived, e, sizeof *e);
    ch->stored = true;
    ++readiness;
}

/* Device channels exist from startup, before any initializer
 * can drain the CQ. Reserve their overflow queues separately from
 * the channel arena. The channel keeps one reference for life. */
struct events {
    int64_t  reader;
    uint8_t* data;
    uint32_t size, capacity, count, head;
};
static struct {
    struct events frames, inputs, changes;
} devices;

static int64_t event_reader(
    struct events* q, uint8_t* data, uint32_t size, uint32_t capacity, bool start) {
    if (!start)
        return app_local_clone(q->reader);
    cell_assert(!q->reader && capacity > 1);
    *q = (struct events){
        .reader = app_channel(0).rx, .data = data, .size = size, .capacity = capacity - 1
    };
    struct channel* ch = channel_of(q->reader, RX);
    ch->events = q;
    ch->shared = ch->record = true;
    return q->reader;
}

int64_t app_display_frames(int64_t start) {
    static uint8_t data[(SYS_CQ_ENTRIES - 1) * 24];
    return event_reader(&devices.frames, data, 24, SYS_CQ_ENTRIES, start);
}

int64_t app_input_events(int64_t start) {
    static uint8_t data[(SYS_INPUT_QUEUE - 1) * sizeof(struct sys_input)];
    return event_reader(&devices.inputs, data, sizeof(struct sys_input), SYS_INPUT_QUEUE, start);
}

int64_t app_instance_changes(int64_t start) {
    /* A second change before the reader runs is coalesced below. */
    return event_reader(&devices.changes, NULL, 1, 2, start);
}

int64_t app_replica_adapt(int64_t h) {
    struct channel* ch = channel_of(h, RX);
    cell_assert(ch != NULL);
    ch->replica = true;
    return h;
}

int64_t app_replica_restrict(int64_t grant, int64_t* result) {
    int64_t h = cell_cap_clone(grant, SYS_RIGHT_SNAPSHOT | SYS_RIGHT_DUPLICATE);
    cell_assert(!cell_cap_drop(grant));
    *result = h > 0 ? h : 0;
    return h > 0;
}

static void advance(struct events* q) {
    cell_assert(q->count > 0);
    memcpy(channel_at(index_of(q->reader))->arrived->payload, q->data + q->head * q->size, q->size);
    q->head = (q->head + 1) % q->capacity;
    --q->count;
}

static void device_event(struct events* q, const struct sys_event* e) {
    if (!q->reader || e->size != q->size || e->ncaps) {
        retire(e);
        return;
    }
    if (!channel_at(index_of(q->reader))->stored) {
        deliver(q->reader, e);
        return;
    }
    /* A slow reader loses the oldest record, as in g_bedrock_deliver. */
    if (q->count == q->capacity)
        advance(q);
    uint32_t slot = (q->head + q->count) % q->capacity;
    memcpy(q->data + slot * q->size, e->payload, q->size);
    ++q->count;
}

/* The last handle of an end is gone, and so is all that the end held. */
static void close_end(int64_t h) {
    enum kind       kind = kind_of(h);
    struct channel* ch = channel_at(index_of(h));
    int64_t*        own = kind == TX ? &ch->tx : &ch->rx;
    if (*own) {
        if (ch->tx != ch->rx && cell_cap_drop(*own) < 0)
            fail("channel: drop\n");
        *own = 0;
        changed(ch);
    } else {
        changed(ch);
        /* Moving out the sole reader leaves the Bedrock sender live.
         * Only its TAKEN or CLOSED event can complete a pending send. */
        if (!(kind == TX ? ch->rx : ch->tx))
            while (match(ch, kind == TX ? RX : TX, NULL)) {}
    }
    channel_free(ch);
}

/* An owner can hold other owners: a channel without readers the ends and
 * tasks in its queue, a dropped task those in its result. Each stays in a
 * list, linked through its own record, until drain has released what it
 * holds, so a chain of any length needs no stack and no memory. */
static void retire_task(struct task* t) {
    cell_assert(t->state == DONE && !t->released);
    t->dropped = true;
    t->outer = retiring;
    retiring = handle(TASK, t->row.id, t->row.generation);
}

/* Drop one local handle. What it owned is left to drain. */
static bool release(int64_t h) {
    enum kind kind = kind_of(h);
    if (kind == TASK) {
        struct task* t = task_of(h);
        if (t)
            cancel(t);
        return true;
    }
    struct channel* ch = channel_of(h, kind);
    if (!ch)
        return false;
    if (kind == TX) {
        if (--ch->writers)
            return true;
    } else {
        if (--ch->readers)
            return true;
        if (ch->record && ch->stored)
            retire(ch->arrived);
        ch->stored = false;
        for (uint32_t i = 0; i < ch->count_in; i++)
            retire(queued(ch, i));
        batch_mask &= ~reservation(ch);
        ch->room = ch->count_in = ch->batch = 0;
        if (!ch->endpoints)
            ch->count = 0;
        if (ch->count) {
            ch->outer = retiring;
            retiring = h;
            return true;
        }
    }
    close_end(h);
    return true;
}

static bool next_queued(struct channel* ch, int64_t* value);

/* Release depth first: all that a value owns before the next value, and an
 * owner's own end or record after its last. No task runs and nothing is
 * allocated until the list is empty, so no record in it is used again. */
static void drain(void) {
    while (retiring) {
        int64_t         h = retiring;
        bool            task = kind_of(h) == TASK;
        struct task*    t = task ? task_at(index_of(h)) : NULL;
        struct channel* ch = task ? NULL : channel_at(index_of(h));
        int64_t         value;
        if (task ? next_result(t, &value) : next_queued(ch, &value)) {
            if (!(value < 0 ? release(value) : app_object_drop(value)))
                fail("drop: invalid owned handle\n");
            continue;
        }
        retiring = task ? t->outer : ch->outer;
        if (task)
            finish_task(t);
        else
            close_end(h);
    }
}

int64_t app_local_drop(int64_t h) {
    cell_assert(!retiring);
    bool held = release(h);
    drain();
    return held;
}

/* The channel of each Bedrock handle that is or was an end, by the handle's
 * index. Bedrock reuses a freed index before it takes a new one, so the
 * table is as short as the most capabilities that the cell has held at once. An entry needs no
 * removal: the channel itself says which handles it has. */
enum { FIRST_ENDS = 8 }; /* log2 */
static uint32_t     first_ends[1 << FIRST_ENDS];
static struct table ends_by_index = {
    .size = sizeof(uint32_t),
    .first = FIRST_ENDS,
    .block = { (uint8_t*)first_ends },
};

static void bind(struct channel* ch, int64_t cap) {
    if (cap <= 0)
        return;
    uint32_t index = (uint32_t)SYS_HANDLE_INDEX((uint64_t)cap);
    if (!table_grow(&ends_by_index, index))
        fail("channel: no RAM for the table of Bedrock Channels\n");
    *(uint32_t*)table_row(&ends_by_index, sizeof(uint32_t), FIRST_ENDS, index) = ch->row.id;
}

/* The channel that may have an end with this handle, or NULL. */
static struct channel* bound(uint64_t cap) {
    uint32_t index = (uint32_t)SYS_HANDLE_INDEX(cap);
    if (!*table_block(&ends_by_index, index))
        return NULL;
    uint32_t id = *(uint32_t*)table_row(&ends_by_index, sizeof(uint32_t), FIRST_ENDS, index);
    return id ? channel_at(id) : NULL;
}

/* The placement pass chooses which pairs need real endpoints. A
 * local clone holds a share of one endpoint. Clone the capability
 * only when a share crosses, and move it when the last share goes. */
struct ends app_wire_channel(int64_t depth) {
    static int64_t  reader;
    struct ends     ends = app_channel(0);
    struct channel* ch = channel_of(ends.tx, TX);
    ch->tx = cell_channel_create(
        depth, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE, &reader);
    if (ch->tx == SYS_E_FULL)
        fail("channel: no room for a Bedrock Channel\n");
    if (ch->tx <= 0 || reader <= 0)
        fail("channel: Bedrock refused to make a Channel\n");
    ch->rx = reader;
    bind(ch, ch->tx);
    bind(ch, ch->rx);
    return ends;
}

/* The one place that leaves a slot in the ring. Whoever pushes rings
 * before anything else can run, so none waits for a later doorbell. */
static volatile struct sys_ring* const ring = (volatile struct sys_ring*)SYS_RING_IPA;

static uint32_t enqueue(uint32_t op, uint32_t flags, uint64_t a, uint64_t b, uint64_t c) {
    uint32_t slot = ring->head;
    hcall_push(op, a, b, c, 0, 0, 0);
    ring->slots[slot].flags = flags; /* Bedrock reads the slot at the doorbell */
    return slot;
}

/* Read the results of the pulls rung with a WAIT. Another handle of this
 * cell can own the credit of the same receiver. Its refusal ends the WAIT
 * at once (cell/sys.h, SYS_OP_WAIT), so such a channel asks before the
 * WAIT from then on, as pulls() does, and the next WAIT sleeps. */
static bool settle(void) {
    bool refused = false;
    for (struct channel* ch; (ch = demands.asked.first);) {
        int64_t r = ring->slots[ch->slot].result;
        if (r == SYS_E_BUSY) {
            ch->credit = false;
            ch->alias = refused = true;
        } else if (r < 0 && r != SYS_E_CLOSED)
            fail("recv: Bedrock refused a pull\n");
        changed(ch);
    }
    return refused;
}

/* As many slots as leave room behind them for a WAIT and a CLOCK. */
enum { SLOTS_MAX = SYS_RING_SLOT_COUNT - 1 - 2 };

/* Before an op among pushed pulls, so that no slot is used again before its
 * result is read. The first of them never rings, so a send and the pull of its
 * reply stay in one doorbell. */
static void take_slot(void) {
    if (demands.asked.first && demands.slots == SLOTS_MAX) {
        hcall_flush();
        (void)settle();
    }
    if (!demands.asked.first)
        demands.slots = 0;
    ++demands.slots;
}

static void push_pull(struct channel* ch, uint32_t flags) {
    take_slot();
    withdraw(ch);
    ch->slot = enqueue(SYS_OP_MSG_RECV, flags, ch->rx, 1, 0);
    ch->credit = true;
    file(ch, &demands.asked, demands.asked.last);
}

/* The cell's last doorbell before it sleeps carries the pulls of all its
 * waiters, which lets Bedrock hand the CPU to the peer it wakes. Returns
 * the time, or 0 if no task has a deadline. */
static int64_t doze(void) {
    uint64_t until = sched.deadlines ? (uint64_t)sched.deadlines->deadline : 0;
    int64_t  now = 0;
    cell_stack_offer_free();
    uint32_t slot = enqueue(SYS_OP_WAIT, 0, until, 0, 0);
    if (until)
        now = hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
    else
        hcall_flush();
    bool    refused = settle();
    int64_t r = ring->slots[slot].result;
    cell_assert((r >= 0 || (refused && r == SYS_E_INVALID)) && now >= 0);
    return now;
}

/* All waiters of a given local end share one pull. Withdraw it when
 * its last waiter leaves, e.g. because another arm of a select won.
 * A message posted before withdrawal is saved for the next receive.
 * A returned alias shares the receiver, not its authority. Retire lost
 * demand before assigning its credit to the oldest waiter.
 * With last, the caller sleeps next, so push the pulls for its WAIT. */
static void pulls(bool last) {
    for (struct channel *ch = demands.unwanted.first, *next; ch; ch = next) {
        next = ch->after;
        int64_t r = hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, ch->rx, 1, 0, 0, 0, 0);
        if (r < 0)
            fail("recv: Bedrock refused to cancel a pull\n");
        /* Zero means a delivery is already in our completion queue. */
        if (r) {
            ch->credit = false;
            changed(ch);
        }
    }
    last = last && demands.wanted.first && awaited(); /* else dispatch reports a deadlock */
    for (struct channel *ch = demands.wanted.first, *next; ch; ch = next) {
        next = ch->after;
        if (last && !ch->alias) {
            push_pull(ch, 0);
            continue;
        }
        if (last)
            take_slot();
        int64_t r = hcall(SYS_OP_MSG_RECV, ch->rx, 1, 0, 0, 0, 0);
        if (r == SYS_E_BUSY)
            continue; /* An earlier alias owns the pull. */
        if (r < 0 && r != SYS_E_CLOSED)
            fail("recv: Bedrock refused a pull\n");
        ch->credit = true;
        changed(ch);
    }
}

static bool malformed(int64_t);

/* Kept out of channel_event, whose frame every dispatch pays for. */
__attribute__((noinline)) static void instance_changed(void) {
    if (channel_at(index_of(devices.changes.reader))->stored)
        return;
    const struct sys_event wake = { .size = 1, .payload = { 1 } };
    deliver(devices.changes.reader, &wake);
}

/* A positive sequence has already entered Bedrock. Only WITHDRAW,
 * TAKEN or CLOSED can complete it. ROOM is solely a retry hint. */
static void channel_event(const struct sys_event* e) {
    if (e->kind == SYS_EVENT_FRAME || e->kind == SYS_EVENT_INPUT) {
        device_event(e->kind == SYS_EVENT_FRAME ? &devices.frames : &devices.inputs, e);
        return;
    }
    uint64_t word = 0;
    if (e->size == sizeof word)
        memcpy(&word, e->payload, sizeof word);
    if (devices.changes.reader
        && (e->kind == SYS_EVENT_CELLS || e->kind == SYS_EVENT_SPACES
            || e->kind == SYS_EVENT_REVISION))
    {
        if (e->kind == SYS_EVENT_REVISION) {
            int64_t handle; /* the generation follows it */
            cell_assert(e->size == 2 * sizeof handle);
            memcpy(&handle, e->payload, sizeof handle);
            if (!cell_replica_revision(handle))
                return;
        }
        instance_changed();
        return;
    }
    if ((e->kind == SYS_EVENT_TAKEN || e->kind == SYS_EVENT_CLOSED) && word) {
        struct task* t = forget(word);
        if (t) {
            cell_assert(t->state == SENDING && t->seq == word);
            t->seq = 0;
            t->accepted = e->kind == SYS_EVENT_TAKEN;
            ready(t);
        }
        return;
    }
    if (e->kind == SYS_EVENT_ROOM) {
        ++readiness;
        if (e->endpoint) {
            struct channel* ch = bound(e->endpoint);
            if (!ch || (uint64_t)ch->tx != e->endpoint)
                return;
            for (struct offer *a = ch->senders.first, *next; a; a = next) {
                struct task* t = task_at(a->task);
                next = a->next;
                while (next && next->task == a->task)
                    next = next->next;
                if (t->seq)
                    continue;
                t->retry = true;
                ready(t);
            }
            return;
        }
        for (struct task *t = sched.blocked.first, *next; t; t = next) {
            next = t->next;
            for (uint32_t j = 0; j < t->count; ++j) {
                const struct offer* a = &t->offers[j];
                if (a->task && a->h < 0 && kind_of(a->h) == TX && channel_at(index_of(a->h))->tx) {
                    t->retry = true;
                    ready(t);
                    break;
                }
            }
        }
        return;
    }
    if (e->kind != SYS_EVENT_MESSAGE && e->kind != SYS_EVENT_CLOSED)
        return;
    if (!e->endpoint)
        fail("recv: unexpected startup message\n");
    struct channel* ch = bound(e->endpoint);
    if (!ch || (uint64_t)ch->rx != e->endpoint) {
        /* Already delivered when the owning handle was dropped. */
        retire(e);
        return;
    }
    int64_t h = handle(RX, ch->row.id, ch->row.generation);
    ch->credit = false;
    if (ch->batch)
        ch->batch--;
    if (e->kind == SYS_EVENT_CLOSED) {
        ch->batch = 0;
        ch->closed = true;
        ++readiness;
        while (match(ch, RX, NULL)) {}
    } else if (ch->record) {
        deliver(h, e);
    } else if (e->size != sizeof word || e->ncaps) {
        retire(e);
        if (malformed(h)) /* A reader watched by valid wakes with None. */
            ++readiness;
    } else if (!match(ch, RX, &word)) {
        cell_assert(!ch->stored);
        ch->saved = word;
        ch->stored = true;
        ++readiness;
    }
    changed(ch);
}

static void consume(struct channel* ch) {
    taken = true;
    if (ch->events && ch->events->count)
        advance(ch->events);
    else if (ch->count_in) {
        *ch->arrived = *queued(ch, 0);
        ch->first = (ch->first + 1) % ch->room;
        ch->count_in--;
    } else {
        ch->stored = false;
        give_pages(false, &ch->arrived);
    }
}

static int wire_recv(struct channel* ch, uint64_t* word) {
    notices();
    pulls(false); /* An earlier waiter receives first. */
    /* Report a malformed word before a poll can bring the next one. A
     * credit from an earlier send or select may have delivered it just now. */
    if (ch->strict && ch->malformed)
        return 0;
    if (ch->rx && !ch->stored && !ch->closed && !ch->credit && !ch->batch) {
        int64_t r = hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_NOW, ch->rx, 1, 0, 0, 0, 0);
        if (r == SYS_E_CLOSED) {
            ch->closed = true;
            changed(ch);
        } else if (r < 0 && r != SYS_E_BUSY)
            fail("recv: Bedrock refused a poll\n");
        notices();
    }
    if (!ch->stored) /* The poll itself can bring a malformed word. */
        return ch->closed || (ch->strict && ch->malformed) ? 0 : -1;
    if (ch->record) {
        struct sys_event* dst = current->selected_page;
        cell_assert(dst && *word == (uintptr_t)dst);
        *dst = *ch->arrived;
    } else
        *word = ch->saved;
    consume(ch);
    return 1;
}

/* As in g_bedrock_choices, an immediate send must retire losing
 * select credits before the next poll. Otherwise leave deliveries
 * queued until dispatch so a canceled reader cannot take a grant.
 * After a send that rode with its reply's pull, the reply may be here
 * already. Leave it to the receive that comes next. Only that sets the
 * channel's record, which says how to keep a message. */
static void choices(void) {
    if (current->then || !sched.selecting || !cell_event_peek(0))
        return;
    notices();
    pulls(false);
}

/* The channel a send to ch can sleep for, or NULL to send at once. The
 * task receives from it next and would sleep there: nothing else can run
 * and nothing has arrived. Both ends cross cells, so another cell can end
 * the WAIT. A credit left after pulls() is another task's. Look for events
 * last, since that also finishes the cell's own work (cell_sync_idle). */
static struct channel* reply_to(const struct channel* ch) {
    int64_t         h = current->then;
    struct channel* reply = h && !sched.runnable.first && ch->shared ? channel_of(h, RX) : NULL;
    if (!reply || !reply->rx || !reply->shared || reply->closed || reply->stored || reply->batch
        || reply->malformed)
        return NULL;
    pulls(false);
    return reply->credit || cell_event_next() ? NULL : reply;
}

/* A blocking send whose task receives next shares one doorbell with that
 * receive's pull and WAIT, as g_bedrock_ride does. Bedrock pulls only behind
 * a send that completed at once and ends the WAIT behind one it refused.
 * A pending send sleeps for its completion or any other event. Attachments
 * go alone, since releasing what moved can wake a task of this cell.
 * The task keeps its then only behind a send that rode. */
static int64_t transmit(
    struct channel*              ch,
    const void*                  bytes,
    uint64_t                     size,
    const struct sys_attachment* caps,
    uint64_t                     count,
    uint32_t                     flags) {
    struct channel* reply = (flags & SYS_MSG_OFFER) && !count ? reply_to(ch) : NULL;
    if (!reply) {
        current->then = 0;
        return cell_msg_send_attached(ch->tx, bytes, size, caps, count, flags);
    }
    cell_assert(!demands.asked.first);
    hcall_flush(); /* the three slots need one doorbell */
    uint32_t slot = enqueue(SYS_OP_MSG_SEND, flags, (uint64_t)ch->tx, (uintptr_t)bytes, size);
    push_pull(reply, SYS_RECV_IF_SENT);
    doze();
    int64_t r = ring->slots[slot].result;
    if (r) {
        reply->credit = false;
        changed(reply);
    }
    return r;
}

static int wire_send(struct channel* ch, uint64_t word, bool select) {
    struct task*    me = current;
    static uint64_t payload;
    payload = word;
    uint32_t flags =
        select ? SYS_MSG_NOW | (me->fallback ? 0 : SYS_MSG_ROOM)
        : me->canceled
            ? SYS_MSG_NOW
            : SYS_MSG_ROOM | SYS_MSG_OFFER;
    int64_t r = transmit(ch, &payload, sizeof payload, NULL, 0, flags);
    if (!r) {
        choices();
        return 1;
    }
    if (r == SYS_E_AGAIN || (r == SYS_E_FULL && (flags & SYS_MSG_NOW)))
        return -1;
    if (r == SYS_E_CLOSED || r == SYS_E_FULL || r == SYS_E_RIGHTS || r == SYS_E_INVALID)
        return 0;
    if (r < 0 || select || me->canceled)
        fail("send: unexpected reply from Bedrock\n");
    me->seq = (uint64_t)r;
    remember(me->seq, me);
    return -1;
}

static void buffer_word(struct channel* ch, uint64_t word) {
    cell_assert(ch->count < ch->capacity);
    uint8_t* slot = slot_at(ch, (ch->head + ch->count) % ch->capacity);
    copy_value(
        slot, ch->size ? (const void*)(uintptr_t)word : &word, ch->size ? ch->size : sizeof word);
    ++ch->count;
}

/* 1 accepted, 0 closed, -1 not ready. */
static int try_send(int64_t tx, uint64_t word, bool select) {
    struct channel* ch = channel_of(tx, TX);
    if (ch && ch->tx)
        return wire_send(ch, word, select);
    if (!ch || !ch->readers)
        return 0;
    if (match(ch, RX, &word))
        return 1;
    if (ch->count == ch->capacity)
        return -1;
    if (ch->size == SIZED_SIZE || ch->size == PACKED_SIZE)
        return buffer_sized(ch, (const void*)(uintptr_t)word) ? 1 : -1;
    buffer_word(ch, word);
    return 1;
}

static int try_recv(int64_t rx, uint64_t* word) {
    struct channel* ch = channel_of(rx, RX);
    if (!ch)
        return 0;
    if (ch->rx || ch->events)
        return wire_recv(ch, word);
    if (ch->count && (ch->size == SIZED_SIZE || ch->size == PACKED_SIZE)) {
        pop_sized(ch, (void*)(uintptr_t)*word);
        uint64_t refill = 0;
        (void)match(ch, TX, &refill);
        return 1;
    }
    if (ch->count) {
        uint8_t* slot = slot_at(ch, ch->head);
        copy_value(
            ch->size ? (void*)(uintptr_t)*word : word, slot, ch->size ? ch->size : sizeof *word);
        ch->head = (ch->head + 1) % ch->capacity;
        --ch->count;
        /* A parked sender implies a full queue. Refill the vacated slot. */
        uint64_t next = (uintptr_t)slot;
        if (match(ch, TX, &next)) {
            if (ch->size)
                ++ch->count;
            else
                buffer_word(ch, next);
        }
        return 1;
    }
    if (match(ch, TX, word))
        return 1;
    return ch->writers ? -1 : 0;
}

/* Out of line, so that an operation which need not wait makes no room. */
__attribute__((noinline)) static bool park(int64_t h, enum state state, uint64_t word) {
    struct task* me = current;
    struct offer only = { .h = h, .word = word };
    if (me->canceled && state != SELECT)
        return false;
    me->waiting = index_of(h);
    me->accepted = false;
    me->deadline = 0;
    me->state = state;
    me->count = 1;
    me->offers = &only;
    join();
    dispatch();
    operation_over(me);
    return me->accepted;
}

static int64_t send_value(int64_t tx, uint64_t word) {
    struct task* me = current;
    do {
        int status = try_send(tx, word, false);
        if (status >= 0)
            return status;
        me->retry = false;
        if (park(tx, SENDING, word))
            return 1;
    } while (me->retry && !me->canceled);
    return 0;
}

/* Word and address offers share a wait queue. Check the channel
 * before accepting an operand as a pointer, including select arms. */
static void check_word(int64_t h, enum kind kind) {
    struct channel* ch = channel_of(h, kind);
    cell_assert(!ch || ch->size == 0);
}

/* In next the compiler names the channel this task receives from right
 * after an accepted send, with nothing between them that another cell can
 * notice (src/sys/compiler/ssa/follow.g), or 0. It is for this send only. */
static int64_t follow(int64_t sent) {
    current->then = 0;
    return sent;
}

int64_t app_send(int64_t tx, uint64_t word, int64_t next) {
    check_word(tx, TX);
    current->then = next;
    return follow(send_value(tx, word));
}

static int64_t app_fixed_send(int64_t tx, const void* src, uint32_t size) {
    struct channel* ch = channel_of(tx, TX);
    cell_assert(ch && size && ch->size == size);
    return send_value(tx, (uintptr_t)src);
}

static int64_t app_fixed_recv(int64_t rx, void* dst, uint32_t size) {
    struct task* me = current;
    bool         none = me->selected && !me->accepted;
    cell_assert(size && (incoming(rx).size == size || none));
    if (me->selected) {
        me->selected = 0;
        /* Both a peer and a buffered sender have already materialized
         * the packed message as a length followed by its bytes. */
        if (me->accepted && size != SIZED_SIZE)
            copy_value(dst, select_buffer(size), size == PACKED_SIZE ? ARRAY_SIZE : size);
        return me->accepted;
    }
    uint64_t target = (uintptr_t)dst;
    int      status = try_recv(rx, &target);
    return status >= 0 ? status : park(rx, RECEIVING, target);
}

int64_t app_recv(int64_t rx, uint64_t* word) {
    check_word(rx, RX);
    taken = false;
    int status = try_recv(rx, word);
    if (status >= 0) {
        turn();
        return status;
    }
    if (!park(rx, RECEIVING, 0))
        return 0;
    *word = current->word;
    return 1;
}

/* Evaluate all operands before registration. The result is 1-based in
 * source order among non-default arms. Zero chooses the default. The
 * caller's frame has room for count offers until app_select_wait ends. */
void app_select_start(int64_t count, int64_t fallback, struct offer* offers) {
    struct task* me = current;
    cell_assert((uint64_t)count <= FN_PARAMS_MAX && !me->offers);
    me->offers = offers;
    me->count = (uint32_t)count;
    me->filled = 0;
    me->fallback = fallback != 0;
    me->chosen = 0;
    me->accepted = false;
}

static void offer(int64_t h, uint64_t word) {
    struct task* me = current;
    cell_assert(me->filled < me->count);
    me->offers[me->filled++] = (struct offer){ .h = h, .word = word };
}

void app_select_send(int64_t h, uint64_t word) {
    check_word(h, TX);
    offer(h, word);
}

void app_select_recv(int64_t h) {
    check_word(h, RX);
    offer(h, 0);
}

void* app_stack(uint64_t place, const uint8_t* name, uint64_t where);

void app_select_typed(int64_t h, int64_t slot, const uint8_t* name, uint64_t where) {
    if (h) {
        struct channel* ch = channel_of(h, RX);
        cell_assert(ch && (ch->size || ch->rx || ch->events));
        if (ch->size == SIZED_SIZE) {
            cell_assert(slot >= 0);
            /* Only the chosen arm writes. Its opt payload starts one
             * word into the receiver's stack and may exceed a page. */
            void* dst = app_stack((uint64_t)slot, name, where);
            offer(h, (uintptr_t)dst + 8);
        } else {
            if (ch->rx)
                ch->record = true;
            offer(h, (uintptr_t)select_buffer(ch->size));
        }
    } else
        offer(DISABLED, 0);
}

/* A private channel of handles stores the handle itself. A wire
 * channel delivers the handle through the message's attachments. */
void app_select_cap(int64_t h) {
    struct channel* ch = channel_of(h, RX);
    if (ch && !ch->rx) {
        cell_assert(!ch->size);
        offer(h, 1);
    } else
        app_select_typed(h, -1, NULL, 0);
}

/* What an arm's receive will demand of a message from another cell.
 * An array has no size and its element's width as its type. */
struct expected {
    uint64_t             lo, hi;
    const uint8_t*       schema;
    const struct layout* table;
    uint32_t             size, len, type, reserved;
};
_Static_assert(sizeof(struct expected) == 48, "expected message ABI");
enum { EXPECT_PACKET = UINT32_MAX };

uint32_t app_holder_size(const struct layout*, uint32_t);

/* Is admissible once an arm has described its receive. A select in a
 * program that describes none then links no schema code. A static pointer
 * would become a direct call, which links it. */
bool (*app_admits)(struct offer, struct source);
static bool admissible(struct offer, struct source);

/* Follows the offer of a typed receive. A message is checked before it
 * chooses the arm, as in g_bedrock_deliver, while every operand is
 * still registered. The description lives in the caller's frame. */
void app_select_expect(
    struct expected*     x,
    uint32_t             size,
    uint64_t             lo,
    uint64_t             hi,
    const uint8_t*       schema,
    uint32_t             len,
    const struct layout* table,
    uint32_t             type) {
    struct task* me = current;
    cell_assert(me->filled > 0);
    struct offer* a = &me->offers[me->filled - 1];
    if (a->h == DISABLED || !channel_of(a->h, RX)->rx)
        return; /* The peer is this program or a device. */
    *x = (struct expected){
        .lo = lo,
        .hi = hi,
        .schema = schema,
        .table = table,
        .size = table ? app_holder_size(table, type) : size,
        .len = len,
        .type = type
    };
    a->stride = MESSAGE_OFFER;
    a->expected = x;
    app_admits = admissible;
}

void app_select_until(int64_t enabled, int64_t deadline) {
    offer(enabled ? UNTIL : DISABLED, (uint64_t)deadline);
}

void app_select_cell(int64_t h) {
    cell_assert(!h || h > UNTIL);
    offer(h, 0);
}

static int64_t stage(int64_t h, uint32_t k, struct channel** moved);

/* Every offered end is consumed, even on default or a losing arm.
 * Stage it once and keep ownership through all ROOM retries. */
void app_select_end(int64_t h, int64_t end, uint32_t role) {
    if (!h) {
        offer(DISABLED, 0);
        return;
    }
    struct channel* ch = channel_of(h, TX);
    cell_assert(ch && !ch->size);
    struct channel* moved;
    int64_t         gift = end;
    if (ch->tx) {
        gift = role == 3 ? end : stage(end, role, &moved);
        if (gift <= 0)
            gift = REFUSED; /* Terminal refusal. No ownership remains. */
    } else
        ch->endpoints = true;
    offer(h, (uint64_t)end);
    struct task* me = current;
    me->offers[me->filled - 1].gift = gift;
}

static int try_end(struct offer a) {
    struct channel* ch = channel_of(a.h, TX);
    if (!ch)
        return 0;
    /* A private queue carries the original handle, including a
     * positive Memory handle. Only a wire queue needs an attachment. */
    if (!ch->tx)
        return try_send(a.h, a.word, true);
    cell_assert(a.gift > 0);
    static uint64_t              payload;
    static struct sys_attachment cap;
    cap = (struct sys_attachment){ (uint64_t)a.gift, SYS_RIGHT_SAME, SYS_CAP_MOVE };
    int64_t r = cell_msg_send_attached(ch->tx, &payload, 8, &cap, 1, SYS_MSG_NOW | SYS_MSG_ROOM);
    if (r == SYS_E_AGAIN || r == SYS_E_FULL)
        return -1;
    if (r < 0)
        return 0;
    cell_assert(!r);
    int64_t end = (int64_t)a.word;
    if (end > 0)
        return 1;
    struct channel* moved = channel_at(index_of(end));
    if (end == handle(kind_of(end), index_of(end), moved->row.generation))
        share(moved);
    return 1;
}

int64_t app_check_array(const uint64_t*, uint32_t, const uint8_t*, uint32_t);

/* The evaluated array lives on the sender's checked data stack.
 * ROOM retries inspect that same value and never re-run the operand. */
int64_t app_select_array(
    int64_t         h,
    const uint64_t* src,
    uint32_t        stride,
    const uint8_t*  shape,
    uint32_t        len,
    struct sized*   pending) {
    if (h && !app_check_array(src, stride, shape, len))
        return -1;
    struct channel* ch = channel_of(h, TX);
    if (ch && ch->size == SIZED_SIZE) {
        *pending = (struct sized){ src, 8 + *src * stride };
        offer(h, (uintptr_t)pending);
        return 0;
    }
    offer(h, (uintptr_t)src);
    struct task* me = current;
    me->offers[me->filled - 1].stride = stride;
    return 0;
}

static int try_bytes(struct offer a) {
    struct channel* ch = channel_of(a.h, TX);
    const uint64_t* src = (const uint64_t*)(uintptr_t)a.word;
    uint32_t        stride = a.stride;
    if (!ch || *src > SYS_MSG_MAX / stride)
        return 0;
    static uint64_t packet[1 + SYS_MSG_MAX / 8];
    array_packet(packet, src, stride);
    if (ch->size == ARRAY_SIZE)
        return try_send(a.h, (uintptr_t)packet, true);
    cell_assert(ch->tx);
    int64_t r = cell_msg_send(
        ch->tx,
        packet[0] ? packet + 1 : NULL,
        packet[0],
        NULL,
        0,
        SYS_MSG_NOW | (current->fallback ? 0 : SYS_MSG_ROOM));
    if (r == SYS_E_FULL || r == SYS_E_AGAIN)
        return -1;
    if (!r) {
        choices();
        return 1;
    }
    return 0;
}

static int  try_record(struct offer);
static void release_record(struct offer);
/* A malformed message is dropped and leaves the arm waiting. Only a
 * reader watched by valid ends with None. */
static int try_message(struct offer a) {
    struct channel* ch = channel_of(a.h, RX);
    for (;;) {
        bool had = ch && ch->stored;
        int  status = try_recv(a.h, &a.word);
        if (status != 1 || app_admits(a, source_of(ch)))
            return status;
        /* This look brought the message in, and it is gone again. Take
         * back what deliver counted for it, and nothing else, so that a
         * peer which sends only these cannot keep the select from
         * sleeping. */
        if (!had)
            --readiness;
        if (malformed(a.h))
            return 0;
        if (!ch->stored)
            return ch->closed ? 0 : -1;
    }
}

static int64_t choose(void) {
    struct task* me = current;
    cell_assert(me->filled == me->count);
    do {
        uint64_t before = readiness;
        me->deadline = 0;
        for (uint32_t j = 0; j < me->count; ++j) {
            struct offer a = me->offers[j];
            if (a.h == DISABLED)
                continue;
            if (a.h == UNTIL) {
                if (app_monotime() >= (int64_t)a.word)
                    return j + 1;
                if (!me->deadline || (int64_t)a.word < me->deadline) {
                    me->deadline = (int64_t)a.word;
                    me->timer = j + 1;
                }
                continue;
            }
            bool typed = a.h < 0 && kind_of(a.h) == RX && a.word;
            int  status;
            taken = false;
            if (a.h > UNTIL)
                status = take_cell((uint64_t)a.h, &me->word);
            else if (a.stride == RECORD_OFFER)
                status = try_record(a);
            else if (a.stride == MESSAGE_OFFER)
                status = try_message(a);
            else if (a.stride)
                status = try_bytes(a);
            else if (a.gift == REFUSED)
                status = 0;
            else if (a.gift)
                status = try_end(a);
            else if (kind_of(a.h) == TX)
                status = try_send(a.h, a.word, true);
            else
                status = try_recv(a.h, typed && a.word != 1 ? &a.word : &me->word);
            if (status >= 0) {
                me->accepted = status == 1;
                if (typed) {
                    me->selected = a.h;
                    /* A reader closed while the select waited gives None. */
                    const struct channel* ch = channel_of(a.h, RX);
                    me->from = ch ? source_of(ch) : (struct source){ 0 };
                }
                if (!me->fallback) /* With a default a select never suspends. */
                    turn();
                return j + 1;
            }
        }
        if (me->fallback)
            return 0;
        /* A later arm can dispatch ROOM, a saved message or a close
         * for an earlier arm before we join the waiters. Check again
         * in source order while the evaluated offers are still live. */
        if (readiness != before)
            continue;
        if (me->deadline) {
            me->left = me->right = NULL;
            sched.deadlines = merge(sched.deadlines, me);
        }
        me->state = SELECT;
        ++sched.selecting;
        join();
        dispatch();
        if (!me->chosen || !me->accepted)
            continue;
        struct offer a = me->offers[me->chosen - 1];
        if (a.stride != MESSAGE_OFFER || app_admits(a, me->from))
            continue;
        me->accepted = false;
        if (!malformed(a.h))
            me->chosen = 0; /* Choose again among the same operands. */
    } while (!me->chosen);
    struct offer choice = me->offers[me->chosen - 1];
    if (choice.h < 0 && kind_of(choice.h) == RX && choice.word)
        me->selected = choice.h;
    return me->chosen;
}

int64_t app_select_wait(void) {
    int64_t      chosen = choose();
    struct task* me = current;
    for (uint32_t j = 0; j < me->count; ++j) {
        if (chosen == j + 1 && me->accepted)
            continue;
        struct offer a = me->offers[j];
        if (a.stride == RECORD_OFFER)
            release_record(a);
        else if (a.stride != MESSAGE_OFFER && a.gift && a.gift != REFUSED)
            cell_assert(app_cap_drop(a.gift));
    }
    operation_over(me);
    return chosen;
}

int64_t app_select_result(uint64_t* word) {
    struct task* me = current;
    if (me->accepted && word)
        *word = me->word;
    return me->accepted;
}

void app_wait_until(int64_t deadline) {
    struct offer only;
    app_select_start(1, 0, &only);
    app_select_until(1, deadline);
    (void)app_select_wait();
}

/* Main announces readiness at ROOT_START, after its initializers.
 * A same-binary child must accept the exact first message for its
 * checked entry before becoming ready. The address is a relocation
 * in the parent binary. No address is sent by CELL_FORK. */
const uint32_t cell_starts_itself = 1;
void           app_call_child(uint64_t entry, const uint64_t args[8]);

int64_t app_is_root(const struct sys_boot_info* boot) {
    if (boot->entry && !child.entry)
        fail("spawn: no such entry\n");
    return !boot->entry;
}

void app_root_ready(const struct sys_boot_info* boot, uint64_t direction) {
    bool root = app_is_root(boot);
    if (root && !direction && boot->boot_cap && cell_cap_drop(boot->boot_cap) < 0)
        fail("drop boot\n");
    cell_ready();
    /* The entry runs after the tasks that global initializers started. */
    if (sched.runnable.first)
        app_yield();
    if (!root) {
        app_call_child(child.entry, child.args);
        cell_exit(0);
    }
}

static int64_t import_end(uint64_t cap, enum kind kind) {
    struct ends     ends = app_channel(0);
    struct channel* ch = channel_of(ends.tx, TX);
    ch->shared = true;
    ch->foreign = true;
    bind(ch, (int64_t)cap);
    if (kind == TX) {
        ch->tx = (int64_t)cap;
        ch->readers = 0;
        return ends.tx;
    }
    ch->rx = (int64_t)cap;
    int64_t kind_id = hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_IDENTIFY, cap, 0, 0, 0, 0, 0);
    ch->closed = kind_id < 0;
    ch->sole = kind_id > 0 && (kind_id & 1);
    ch->writers = 0;
    return ends.rx;
}

/* Only fixed cell memory can receive the second endpoint. The
 * caller's tuple can be on a private coroutine stack. */
void app_clipboard_open(const int64_t* device, int64_t result[4]) {
    static uint64_t rx;
    int64_t tx = hcall(SYS_OP_CLIPBOARD_OPEN, *device, (uint64_t)(uintptr_t)&rx, 0, 0, 0, 0);
    memset(result, 0, 4 * sizeof *result);
    if (tx > 0) {
        result[0] = result[2] = 1;
        result[1] = import_end((uint64_t)tx, TX);
        result[3] = import_end(rx, RX);
    }
}

/* Split consumes one Mailbox. Only the last of its two views
 * drops the underlying capability, even on a receive-only grant. */
struct ends app_split(int64_t cap) {
    struct ends     pair = app_channel(0);
    struct channel* ch = channel_of(pair.tx, TX);
    ch->shared = true;
    ch->duplex = true;
    ch->narrow = true;
    ch->tx = ch->rx = cap;
    bind(ch, cap);
    int64_t kind_id = hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_IDENTIFY, cap, 0, 0, 0, 0, 0);
    ch->closed = kind_id < 0;
    ch->sole = kind_id > 0 && (kind_id & 1);
    return pair;
}

/* A native peer is passed by the launcher. A program child instead
 * consumes a typed first message with an all-zero placeholder. */
int64_t app_argument(const struct sys_boot_info* boot, uint64_t direction) {
    enum kind kind = direction == 1 ? TX : RX;
    uint64_t  cap = boot->boot_cap;
    if (!app_is_root(boot))
        return 0;
    if (direction < 1 || direction > 3)
        fail("entry: unexpected program argument\n");
    if (cap) {
        if (!(boot->boot_rights & (direction * SYS_RIGHT_SEND)))
            fail("entry: wrong native peer\n");
    } else {
        const struct sys_event* e = cell_event_next();
        const uint64_t          zero = 0;
        if (!e || e->kind != SYS_EVENT_MESSAGE || e->endpoint || e->size != sizeof zero
            || memcmp(e->payload, &zero, sizeof zero) || e->ncaps != 1 || (int64_t)e->caps[0] <= 0
            || (direction == 3
                    ? (e->entry_kinds != SYS_ENTRY_WRITER && e->entry_kinds != SYS_ENTRY_READER
                       && e->entry_kinds != SYS_ENTRY_DUPLEX)
                    : e->entry_kinds != (kind == TX ? SYS_ENTRY_WRITER : SYS_ENTRY_READER)))
            fail("entry: invalid program argument\n");
        cap = e->caps[0];
        cell_event_done();
    }
    if (direction == 3)
        return (int64_t)cap;
    int64_t end = import_end(cap, kind);
    channel_of(end, kind)->narrow =
        boot->boot_cap && boot->boot_rights == (SYS_RIGHT_SEND | SYS_RIGHT_RECV);
    return end;
}

int64_t app_check_links(const uint8_t*, const uint8_t*, uint32_t, uint32_t);

/* The low nibble is the number of argument words. Following
 * nibbles give zero for int, a first-event attachment kind, or
 * one of the non-handle argument representations below. */
enum { CHILD_U32 = 12, CHILD_BYTE = 11, CHILD_BOOL = 14, CHILD_AGGREGATE = 15 };
static const uint64_t named = UINT64_C(1) << 36;

/* Five 12-bit fields per word. Every handle is 8-byte aligned:
 * the low three bits carry the role and optional bit. The number
 * of optional fields can exceed SYS_MSG_CAPS, the number present
 * cannot. Check all placeholders before importing any handle. */
enum { MESSAGE_FIELDS = 10 };
_Static_assert(SYS_MSG_MAX <= 4096, "12-bit field offsets");
enum { PROGRAM_FIELD = 4096 };
static int unpack_fields(
    uint16_t       fields[MESSAGE_FIELDS],
    uint64_t       lo,
    uint64_t       hi,
    const uint8_t* bytes,
    uint32_t       size,
    bool           incoming,
    uint32_t       programs) {
    uint32_t n = 0;
    for (uint32_t i = 0; i < MESSAGE_FIELDS; ++i) {
        uint16_t f = ((i < 5 ? lo : hi) >> (12 * (i % 5))) & 4095;
        if (!f)
            break;
        uint32_t off = f & ~7u;
        if (off + 8 > size || !(f & 3))
            return -1;
        if (f & 4) {
            if (off < 8 || bytes[off - 8] > 1)
                return -1;
            if (!bytes[off - 8])
                continue;
        }
        uint64_t value;
        memcpy(&value, bytes + off, sizeof value);
        if (incoming && (value || n == SYS_MSG_CAPS))
            return -1;
        /* Tag the field before compacting away absent options. */
        fields[n++] = f | ((programs & (1u << i)) ? PROGRAM_FIELD : 0);
    }
    return (int)n;
}

static int record_fields(
    uint16_t       fields[MESSAGE_FIELDS],
    uint64_t       lo,
    uint64_t       hi,
    const uint8_t* bytes,
    uint32_t       size,
    bool           incoming) {
    return unpack_fields(fields, lo, hi, bytes, size, incoming, 0);
}

/* The arguments' offsets in the first message. The aggregates come
 * first, in argument order and each rounded up to eight bytes. Word i
 * of sizes, 12 bits wide, has the size of aggregate i. The words follow. */
struct child_message {
    uint32_t at[8], records, size;
};

static bool child_kind(uint64_t shape, uint32_t i, uint32_t kind) {
    return ((shape >> (4 + 4 * i)) & 15) == kind;
}

static struct child_message child_message(uint64_t shape, uint64_t sizes) {
    struct child_message m = { 0 };
    uint32_t             n = shape & 15;
    cell_assert(n <= 8);
    for (uint32_t i = 0; i < n; ++i) {
        if (!child_kind(shape, i, CHILD_AGGREGATE))
            continue;
        cell_assert(sizes & 4095);
        m.at[i] = m.size;
        m.size += ((sizes & 4095) + 7) & ~7u;
        sizes >>= 12;
    }
    cell_assert(!sizes);
    m.records = m.size;
    for (uint32_t i = 0; i < n; ++i) {
        if (child_kind(shape, i, CHILD_AGGREGATE))
            continue;
        m.at[i] = m.size;
        m.size += 8;
    }
    cell_assert(m.size <= SYS_MSG_MAX);
    return m;
}

/* Compute the positions of all active attachments before moving
 * or importing any of them. */
struct child_field {
    uint32_t offset, kind;
};

/* The kind of a handle that is no channel end. Four bits of objects
 * have it for each field of lo and hi. */
static uint32_t object_kind(uint16_t slot, uint64_t lo, uint64_t hi, uint64_t objects) {
    for (uint32_t i = 0; i < MESSAGE_FIELDS; ++i)
        if ((((i < 5 ? lo : hi) >> (12 * (i % 5))) & 4095) == slot)
            return (objects >> (4 * i)) & 15;
    return 0;
}

static uint32_t child_fields(
    struct child_field          fields[SYS_MSG_CAPS],
    uint64_t                    shape,
    const struct child_message* m,
    uint64_t                    lo,
    uint64_t                    hi,
    uint64_t                    objects,
    uint8_t*                    bytes,
    bool                        incoming) {
    uint32_t count = 0;
    uint16_t slots[MESSAGE_FIELDS];
    int      n = record_fields(slots, lo, hi, bytes, m->records, incoming);
    if (n < 0 || n > SYS_MSG_CAPS)
        fail("spawn: invalid record attachments\n");
    for (int j = 0; j < n; ++j) {
        uint32_t role = slots[j] & 3;
        uint32_t kind =
            role == 1   ? SYS_ENTRY_WRITER
            : role == 2 ? SYS_ENTRY_READER
                        : object_kind(slots[j], lo, hi, objects);
        cell_assert(kind);
        fields[count++] = (struct child_field){ slots[j] & ~7u, kind };
    }
    for (uint32_t i = 0; i < (shape & 15); ++i) {
        uint32_t k = (shape >> (4 + 4 * i)) & 15;
        uint32_t off = m->at[i];
        if (!k || k == CHILD_AGGREGATE)
            continue;
        if (k == CHILD_U32 || k == CHILD_BYTE || k == CHILD_BOOL) {
            uint32_t width = k == CHILD_U32 ? 4 : 1;
            if (!incoming)
                memset(bytes + off + width, 0, 8 - width);
            uint64_t flag;
            memcpy(&flag, bytes + off, 8);
            if (flag > (k == CHILD_BOOL ? 1 : k == CHILD_BYTE ? UINT8_MAX : UINT32_MAX))
                fail("spawn: invalid narrow argument\n");
            continue;
        }
        if (count == SYS_MSG_CAPS)
            fail("spawn: too many attachments\n");
        fields[count++] = (struct child_field){ off, k };
    }
    return count;
}

/* The first event is consumed before opening any persistent root.
 * Imported handles remain local until the entry's snapshot is ready. */
int64_t app_child(
    const struct sys_boot_info* boot,
    uint64_t                    tag,
    uint64_t                    shape,
    uint64_t                    entry,
    const char*                 name,
    const uint8_t*              schema,
    uint64_t                    lengths,
    uint64_t                    sizes,
    uint64_t                    lo,
    uint64_t                    hi,
    uint64_t                    objects) {
    if (boot->entry != tag)
        return 0;
    uint64_t*               args = child.args;
    const struct sys_event* e = cell_event_next();
    if (!e || e->kind != SYS_EVENT_MESSAGE || e->endpoint)
        fail("spawn: the cell has no first message\n");
    uint64_t                   n = shape & 15;
    static _Alignas(8) uint8_t payload[SYS_MSG_MAX];
    const struct child_message m = child_message(shape, sizes);
    if (boot->boot_cap || e->size != m.size)
        fail("spawn: the first message is not the entry's arguments\n");
    memcpy(payload, e->payload, e->size);
    for (uint32_t i = 0; i < n; ++i) {
        if (!child_kind(shape, i, CHILD_AGGREGATE))
            continue;
        if (!app_check_links(payload + m.at[i], schema, lengths & 4095, sizes & 4095))
            fail("spawn: invalid record argument\n");
        schema += lengths & 4095;
        lengths >>= 12;
        sizes >>= 12;
    }
    struct child_field fields[SYS_MSG_CAPS];
    uint32_t           count = child_fields(fields, shape, &m, lo, hi, objects, payload, true);
    if (count != e->ncaps)
        fail("spawn: wrong attachment count\n");
    uint32_t kinds = e->entry_kinds;
    for (uint32_t i = 0; i < count; ++i) {
        uint32_t k = fields[i].kind;
        uint64_t value;
        memcpy(&value, payload + fields[i].offset, 8);
        uint32_t actual = kinds & 15;
        bool     valid =
            k == SYS_OBJ_CHANNEL
                ? actual == SYS_ENTRY_WRITER || actual == SYS_ENTRY_READER
                      || actual == SYS_ENTRY_DUPLEX
                : actual == k;
        if (value || (int64_t)e->caps[i] <= 0 || !valid)
            fail("spawn: wrong capability argument\n");
        kinds >>= 4;
    }
    if (kinds)
        fail("spawn: extra arguments\n");
    for (uint32_t i = 0; i < count; ++i) {
        uint32_t k = fields[i].kind;
        uint64_t cap = e->caps[i];
        if (k == SYS_ENTRY_WRITER || k == SYS_ENTRY_READER)
            cap = (uint64_t)import_end(cap, k == SYS_ENTRY_WRITER ? TX : RX);
        memcpy(payload + fields[i].offset, &cap, 8);
    }
    for (uint32_t i = 0; i < n; ++i) {
        args[i] = (uintptr_t)(payload + m.at[i]);
        if (!child_kind(shape, i, CHILD_AGGREGATE))
            memcpy(&args[i], payload + m.at[i], 8);
    }
    cell_event_done();
    child.entry = entry;
    child.name = name;
    return 1;
}

/* Consume one reference, producing a handle to move or a refusal.
 * Even the last alias must not delegate both halves of a boot cap
 * when the typed end denotes only one direction. */
static int64_t stage(int64_t h, uint32_t k, struct channel** moved) {
    enum kind       kind = k == 1 ? TX : RX;
    struct channel* ch = channel_of(h, kind);
    if (!ch)
        fail("channel: bad transfer argument\n");
    *moved = ch;
    int64_t*  own = k == 1 ? &ch->tx : &ch->rx;
    uint32_t* refs = k == 1 ? &ch->writers : &ch->readers;
    int64_t   cap = *own;
    if (!cap || *refs > 1 || ch->narrow) {
        if (cap > 0)
            cap = cell_cap_clone(
                cap, (k == 1 ? SYS_RIGHT_SEND : SYS_RIGHT_RECV) | SYS_RIGHT_DELEGATE);
        /* Mirror g_out_one: a foreign end can lack its declared
         * direction. Move the original unchanged on a rights refusal.
         * Leave the other aliases closed, and never do this for a
         * duplex capability which needs narrowing before transfer. */
        if (ch->foreign && !ch->narrow && (cap == SYS_E_RIGHTS || cap == SYS_E_INVALID)) {
            cap = *own;
            *own = 0;
            ch->closed = true;
            changed(ch);
        }
        if (!app_local_drop(h))
            fail("channel: cannot release consumed end\n");
    } else {
        *refs = 0;
        *own = 0;
        changed(ch);
        channel_free(ch);
    }
    return cap;
}

static struct sys_attachment stage_end(int64_t h, uint32_t k, struct channel** moved) {
    int64_t cap = stage(h, k, moved);
    if (cap == SYS_E_FULL)
        fail("channel: Bedrock has no room to transfer the channel value\n");
    if (cap <= 0)
        fail("spawn: an argument's channel is closed here and cannot be passed on\n");
    return (struct sys_attachment){ (uint64_t)cap, SYS_RIGHT_SAME, SYS_CAP_MOVE };
}

static int64_t fork_child(
    uint64_t           tag,
    uint32_t           mask,
    uint8_t*           bytes,
    uint32_t           length,
    struct child_field fields[SYS_MSG_CAPS],
    uint32_t           count,
    const uint8_t*     word) {
    static struct sys_attachment caps[SYS_MSG_CAPS];
    struct channel*              moved[SYS_MSG_CAPS] = { 0 };
    for (uint32_t i = 0; i < count; ++i) {
        uint32_t k = fields[i].kind;
        int64_t  h;
        memcpy(&h, bytes + fields[i].offset, 8);
        memset(bytes + fields[i].offset, 0, 8);
        if (k == SYS_ENTRY_WRITER || k == SYS_ENTRY_READER)
            caps[i] = stage_end(h, k == SYS_ENTRY_WRITER ? 1 : 2, &moved[i]);
        else {
            cell_assert(
                h > 0
                && (k == SYS_OBJ_MEMORY || k == SYS_OBJ_CELL || k == SYS_OBJ_SPACE
                    || k == SYS_OBJ_CHANNEL || k == SYS_OBJ_PROGRAM));
            if (k == SYS_OBJ_CELL)
                app_forget_cell((uint64_t)h);
            caps[i] = (struct sys_attachment){ (uint64_t)h, SYS_RIGHT_SAME, SYS_CAP_MOVE };
        }
    }
    int64_t h = hcall_flags(
        SYS_OP_CELL_FORK,
        mask,
        tag,
        length ? (uintptr_t)bytes : 0,
        length,
        count ? (uintptr_t)caps : 0,
        count,
        (uintptr_t)word);
    if (h > 0) {
        for (uint32_t i = 0; i < count; ++i)
            if (moved[i])
                share(moved[i]);
    } else {
        for (uint32_t i = 0; i < count; ++i)
            if (cell_cap_drop((int64_t)caps[i].handle) < 0)
                fail("spawn: drop refused capability\n");
    }
    return h;
}

struct optional_cell {
    uint64_t ok;
    int64_t  h;
};

/* Cancellation cannot withdraw an admitted start before READY. */
static struct optional_cell start_result(int64_t h, const char* name) {
    if (h == SYS_E_BUSY)
        return (struct optional_cell){ 0 };
    if (h <= 0)
        fail(
            "spawn: refused by Bedrock (no free cell slot, or no room in the machine's "
            "memory or in the program's share of it for the cell and its binary's .bss)\n");
    current->child_name = name;
    watch(STARTING, (uint64_t)h);
    return (struct optional_cell){ 1, h };
}

struct optional_cell app_cell_spawn(
    uint64_t        tag,
    uint64_t        shape,
    uint32_t        mask,
    const uint64_t* source,
    const uint8_t*  word,
    uint64_t        size,
    const char*     name,
    uint64_t        sizes,
    uint64_t        lo,
    uint64_t        hi,
    uint64_t        objects) {
    cell_assert(tag > 1 && (shape & 15) <= 8);
    if (shape & named) {
        if (size != SYS_SPAWN_WORD_MAX || !word[0] || word[size - 1])
            fail("spawn: invalid child name\n");
    } else if (word || size || mask)
        fail("spawn: unexpected child name\n");
    static _Alignas(8) uint8_t bytes[SYS_MSG_MAX];
    const struct child_message m = child_message(shape, sizes);
    memset(bytes, 0, m.records);
    for (uint32_t i = 0; i < (shape & 15); ++i) {
        if (child_kind(shape, i, CHILD_AGGREGATE)) {
            memcpy(bytes + m.at[i], (const void*)(uintptr_t)source[i], sizes & 4095);
            sizes >>= 12;
        } else
            memcpy(bytes + m.at[i], &source[i], 8);
    }
    struct child_field fields[SYS_MSG_CAPS];
    uint32_t           count = child_fields(fields, shape, &m, lo, hi, objects, bytes, false);
    int64_t            h = fork_child(tag, mask, bytes, m.size, fields, count, word);
    if (h == SYS_E_INVALID) {
        write_text("spawn cell ");
        write_text(name);
        if (word) {
            write_text(" \"");
            write_text((const char*)word);
            write_text("\"");
        }
        fail(": Bedrock refused the spawn arguments or data spaces (SYS_E_INVALID)\n");
    }
    return start_result(h, name);
}

struct layout;
uint64_t app_pack(const struct layout*, uint32_t, void*, const void*);
int64_t  app_decode(
    const uint8_t*,
    uint32_t,
    const uint8_t*,
    uint64_t,
    void*,
    uint32_t,
    const struct layout*,
    uint32_t);

/* A program's argument as its first message holds it. */
struct argument {
    _Alignas(8) uint8_t payload[SYS_MSG_MAX];
    uint16_t fields[MESSAGE_FIELDS];
    int      count;
    uint64_t size; /* over SYS_MSG_MAX when it does not fit */
};

/* Copy the value before anything can wait: a global's bytes are read in
 * place, and a sibling may assign to it. The attachments stay the caller's. */
static void pack_argument(
    struct argument*     arg,
    uint64_t             value,
    uint64_t             direction,
    uint32_t             size,
    uint64_t             lo,
    uint64_t             hi,
    const struct layout* table,
    uint32_t             type) {
    const uint8_t* src = (const uint8_t*)(uintptr_t)value;
    arg->count = 0;
    arg->size = size;
    if (!direction)
        return;
    if (direction <= 2) {
        arg->size = sizeof value;
        arg->fields[arg->count++] = (uint16_t)direction;
        memcpy(arg->payload, &value, sizeof value);
    } else if (!size) {
        memcpy(&arg->size, src, 8);
        if (arg->size <= sizeof arg->payload)
            memcpy(arg->payload, src + 8, arg->size);
    } else {
        cell_assert(size <= sizeof arg->payload);
        arg->count = record_fields(arg->fields, lo, hi, src, size, false);
        cell_assert(arg->count >= 0);
        memcpy(arg->payload, src, size);
        if (table)
            arg->size = app_pack(table, type, arg->payload, src);
    }
}

/* Move all live fields, including on refusal. Size and the number of
 * active attachments are checked before taking any endpoint. */
static bool move_argument(
    struct sys_cell_spawn* request, struct argument* arg, struct channel** moved) {
    static struct sys_attachment caps[SYS_MSG_CAPS];
    bool                         ok = arg->size <= SYS_MSG_MAX && arg->count <= SYS_MSG_CAPS;
    for (int i = 0; i < arg->count; ++i) {
        int64_t  h;
        uint32_t off = arg->fields[i] & ~7u, kind = arg->fields[i] & 3;
        memcpy(&h, arg->payload + off, 8);
        if (!ok) {
            cell_assert(app_cap_drop(h));
            continue;
        }
        int64_t cap = kind == 3 ? h : stage(h, kind, &moved[i]);
        if (cap <= 0) {
            ok = false;
            continue;
        }
        memset(arg->payload + off, 0, 8);
        caps[request->ncaps++] =
            (struct sys_attachment){ (uint64_t)cap, SYS_RIGHT_SAME, SYS_CAP_MOVE };
    }
    /* Bedrock distinguishes an empty byte argument from no argument by
     * the presence of the payload address. */
    request->payload = (uintptr_t)arg->payload;
    request->bytes = arg->size;
    request->caps = request->ncaps ? (uintptr_t)caps : 0;
    return ok;
}

/* A caller that Bedrock started without a selection can name a program the
 * boot catalog lacks. Init then prepares it and answers with a Program.
 * Zero leaves the choice to CELL_SPAWN: the entry is there, or the caller
 * has a selection, whose absences are final. Siblings run during the wait. */
static int64_t resolve(const uint8_t* code, const uint8_t* boot) {
    static struct sys_program_key key;
    memcpy(key.code, code, sizeof key.code);
    memcpy(key.boot, boot, sizeof key.boot);
    int64_t reply = hcall(SYS_OP_PROGRAM_RESOLVE, (uintptr_t)&key, SYS_OBJ_PROGRAM, 0, 0, 0, 0);
    if (reply <= 0)
        return 0;
    cell_msg_recv(reply, 1);
    hcall_flush(); /* a sibling that only yields rings no doorbell */
    struct task* me = current;
    watch(WAIT_PROGRAM, (uint64_t)reply);
    return me->accepted ? (int64_t)me->word : SYS_E_NO_PROGRAM;
}

/* Admit once against the prepared set. Only a successful admission
 * waits for startup. A borrowed Program selects the exact entry and
 * leaves key.code zero. Both forms check the structural boot hash.
 * A refused start still consumes the supplied endpoint. */
struct optional_cell app_program(
    const uint8_t*       code,
    int64_t              program,
    const uint8_t*       metadata,
    uint64_t             bytes,
    uint64_t             value,
    uint64_t             direction,
    uint32_t             size,
    uint64_t             lo,
    uint64_t             hi,
    const struct layout* table,
    uint32_t             type) {
    static struct sys_cell_spawn request;
    static uint8_t               names[SYS_NAMESPACE_SLOTS * SYS_NAMESPACE_NAME];
    const uint32_t               header = 32 + SYS_SPAWN_WORD_MAX;
    if (bytes < header || bytes - header > sizeof names || (bytes - header) % SYS_NAMESPACE_NAME
        || metadata[header - 1] || direction == 3)
        fail("spawn: malformed program interface\n");
    struct argument arg;
    pack_argument(&arg, value, direction, size, lo, hi, table, type);
    int64_t resolved = code ? resolve(code, metadata) : 0;
    memset(&request, 0, sizeof request);
    if (resolved > 0)
        request.binary = (uint64_t)resolved;
    else if (code)
        memcpy(request.key.code, code, 32);
    else
        request.binary = program;
    memcpy(request.key.boot, metadata, 32);
    memcpy(request.name, metadata + 32, SYS_SPAWN_WORD_MAX);
    request.slot = SYS_CELL_ANY;
    request.names_count = (bytes - header) / SYS_NAMESPACE_NAME;
    if (request.names_count) {
        memcpy(names, metadata + header, bytes - header);
        request.names = (uintptr_t)names;
    }
    struct channel* moved[SYS_MSG_CAPS] = { 0 };
    int64_t         h = SYS_E_INVALID;
    if ((!direction || move_argument(&request, &arg, moved)) && resolved >= 0
        && (code || program > 0))
        h = hcall(SYS_OP_CELL_SPAWN, (uintptr_t)&request, sizeof request, 0, 0, 0, 0);
    const struct sys_attachment* caps = (const void*)(uintptr_t)request.caps;
    for (uint32_t i = 0; i < request.ncaps; ++i) {
        if (h > 0) {
            if (moved[i])
                share(moved[i]);
        } else if (cell_cap_drop((int64_t)caps[i].handle) < 0)
            fail("spawn: drop refused capability\n");
    }
    if (resolved > 0 && cell_cap_drop(resolved) < 0)
        fail("spawn: drop prepared program\n");
    if (h == SYS_E_INVALID || h == SYS_E_RIGHTS || h == SYS_E_FULL || h == SYS_E_NO_PROGRAM)
        return (struct optional_cell){ 0 };
    return start_result(h, NULL);
}

/* Cancellation cannot let the lender resume before RETURNED. */
void app_wait_loan(uint64_t h) {
    for (uint32_t i = 0; i < loans.count; ++i) {
        if (loans.item[i] != h)
            continue;
        watch(WAIT_LOAN, h);
        return;
    }
}

int64_t app_wait_cell(uint64_t h, uint64_t* code) {
    int status = take_cell(h, code);
    if (status >= 0)
        return status;
    struct task* me = current;
    if (me->canceled)
        return 0;
    me->accepted = false;
    watch(WAIT_CELL, h);
    if (me->accepted)
        *code = me->word;
    return me->accepted;
}

/* The compiler supplies either a data stack for arr byte (size 0)
 * or a fixed record with plain fields and optional channel ends.
 * Check all directions before importing the first attachment. */
void app_grants(
    const struct sys_boot_info* boot,
    uint8_t*                    dst,
    const uint8_t*              schema,
    uint32_t                    length,
    uint32_t                    size,
    uint64_t                    lo,
    uint64_t                    hi,
    const struct layout*        table,
    uint32_t                    type,
    uint32_t                    programs) {
    if (!app_is_root(boot))
        return;
    if (boot->boot_cap)
        fail("entry: wrong native peer\n");
    const struct sys_event* e = cell_event_next();
    if (!e || e->kind != SYS_EVENT_MESSAGE || e->endpoint || e->size > SYS_MSG_MAX)
        fail("entry: missing argument\n");
    if (!size) {
        uint64_t n = e->size;
        if (e->ncaps)
            fail("entry: unexpected attachments\n");
        memcpy(dst, &n, sizeof n);
        memcpy(dst + sizeof n, e->payload, n);
        cell_event_done();
        return;
    }
    uint16_t fields[MESSAGE_FIELDS];
    if (!app_decode(schema, length, e->payload, e->size, dst, size, table, type))
        fail("entry: invalid program argument\n");
    int count = unpack_fields(fields, lo, hi, dst, size, true, programs);
    if (count < 0 || (uint32_t)count != e->ncaps)
        fail("entry: invalid program argument\n");
    for (int i = 0; i < count; ++i) {
        uint32_t role = fields[i] & 3;
        uint32_t want =
            role == 1   ? SYS_ENTRY_WRITER
            : role == 2 ? SYS_ENTRY_READER
            : fields[i] & PROGRAM_FIELD
                ? SYS_OBJ_PROGRAM
                : SYS_OBJ_MEMORY;
        if ((int64_t)e->caps[i] <= 0 || ((e->entry_kinds >> (4 * i)) & 15) != want)
            fail("entry: attachment kind or direction mismatch\n");
    }
    for (int i = 0; i < count; ++i) {
        uint32_t role = fields[i] & 3;
        int64_t end = role == 3 ? (int64_t)e->caps[i] : import_end(e->caps[i], role == 1 ? TX : RX);
        memcpy(dst + (fields[i] & ~(7u | PROGRAM_FIELD)), &end, sizeof end);
    }
    cell_event_done();
}

/* Each option has a tag followed by its aligned payload. A start
 * differs from an ordinary send: refusal preserves every caller-owned
 * field. Delay changing endpoint counts until Bedrock accepts. */
struct admission {
    int64_t        instance;
    const void*    label;
    uint64_t       length;
    int64_t        binary, size;
    const int64_t* assets;
    int64_t        budget;
    int64_t*       heap;
    int64_t*       data;
    uint8_t*       argument;
    const uint8_t* expected;
    uint64_t       bytes;
};
_Static_assert(sizeof(struct admission) == 96, "admission frame");

struct independent {
    int64_t              index;
    uint64_t             incarnation;
    struct optional_cell owner;
};

/* Preparing a message cannot change the sender's ownership. Another
 * coroutine can transfer a non-clonable foreign end while this one
 * waits for ROOM. Recheck the handle on every retry. */
struct outgoing {
    struct sys_attachment caps[SYS_MSG_CAPS];
    int64_t               ends[SYS_MSG_CAPS];
    bool                  copied[SYS_MSG_CAPS];
    int                   n;
};

static bool prepare(
    struct outgoing* out, uint8_t* bytes, const uint16_t* fields, int count, bool lend) {
    out->n = 0;
    if (count < 0 || count > SYS_MSG_CAPS)
        return false;
    for (int i = 0; i < count; i++) {
        uint32_t role = fields[i] & 3;
        uint8_t* field = bytes + (fields[i] & ~7u);
        int64_t  h;
        memcpy(&h, field, 8);
        memset(field, 0, 8);
        out->ends[i] = role == 3 ? 0 : h;
        out->copied[i] = false;
        uint32_t disposition = SYS_CAP_MOVE;
        if (role != 3) {
            struct channel* ch = channel_of(h, role == 1 ? TX : RX);
            if (!ch || (role == 2 && ch->duplex))
                return false;
            h = role == 1 ? ch->tx : ch->rx;
            if (h > 0 && (ch->narrow || (role == 1 ? ch->writers : ch->readers) > 1)) {
                uint32_t rights = role == 1 ? SYS_RIGHT_SEND : SYS_RIGHT_RECV;
                int64_t  clone = cell_cap_clone(h, rights | SYS_RIGHT_DELEGATE);
                if (clone > 0) {
                    out->copied[i] = true;
                    h = clone;
                } else if (
                    !ch->foreign || ch->narrow || (clone != SYS_E_RIGHTS && clone != SYS_E_INVALID))
                    return false;
            }
        } else if (lend && h <= -(int64_t)SYS_HANDLE(1, 1)) {
            disposition = SYS_CAP_LEND;
            h = -h;
        }
        if (h <= 0)
            return false;
        out->caps[i] = (struct sys_attachment){ (uint64_t)h, SYS_RIGHT_SAME, disposition };
        out->n++;
    }
    return true;
}

/* On refusal retire only the temporary clones. A start leaves every
 * field with the caller. A send consumes the value on final refusal. */
static void transferred(const struct outgoing* out, bool accepted) {
    for (int i = 0; i < out->n; i++) {
        int64_t h = (int64_t)out->caps[i].handle;
        if (!accepted) {
            if (out->copied[i])
                cell_assert(cell_cap_drop(h) == 0);
        } else if (out->ends[i]) {
            int64_t         end = out->ends[i];
            struct channel* ch = channel_of(end, kind_of(end));
            cell_assert(ch != NULL);
            ch->shared = true;
            if (!out->copied[i]) {
                if (ch->tx == h)
                    ch->tx = 0;
                if (ch->rx == h) {
                    ch->rx = 0;
                    ch->closed = true;
                    ch->credit = false;
                }
            }
            changed(ch);
            cell_assert(app_local_drop(end));
        } else if (out->caps[i].disposition == SYS_CAP_LEND) {
            cell_assert(loans.count < SYS_LOANS_MAX + SYS_CQ_ENTRIES);
            loans.item[loans.count++] = (uint64_t)h;
        } else
            app_forget_cell((uint64_t)h);
    }
}

static int64_t admit(
    struct sys_cell_spawn* request, uint8_t* bytes, uint32_t n, uint64_t lo, uint64_t hi) {
    static struct outgoing out;
    uint16_t               fields[MESSAGE_FIELDS];
    int                    count = record_fields(fields, lo, hi, bytes, n, false);
    int64_t                status = SYS_E_INVALID;
    if (prepare(&out, bytes, fields, count, false)) {
        request->caps = count ? (uintptr_t)out.caps : 0;
        request->ncaps = (uint64_t)count;
        request->payload = (uintptr_t)bytes;
        request->bytes = n;
        status = hcall(SYS_OP_CELL_SPAWN, (uintptr_t)request, sizeof *request, 0, 0, 0, 0);
    }
    transferred(&out, status >= 0);
    return status;
}

void app_instance_start(
    const struct admission* a,
    struct independent*     out,
    int64_t                 size,
    uint64_t                lo,
    uint64_t                hi,
    const struct layout*    table,
    uint32_t                type) {
    static struct sys_cell_spawn request;
    static _Alignas(8) uint8_t   bytes[SYS_MSG_MAX];
    struct sys_program           trailer;
    memset(&request, 0, sizeof request);
    *out = (struct independent){ .index = SYS_E_INVALID };
    if (!*(uint8_t*)a->heap || !*(uint8_t*)a->data || (a->argument && !*a->argument)
        || a->bytes != 32 || a->budget <= 0 || cell_start_label(&request, a->label, a->length) < 0)
        return;
    if (!a->assets) {
        memcpy(request.key.boot, a->expected, 32);
    } else {
        if (a->size < (int64_t)sizeof trailer
            || !cell_mem_copy(
                a->binary,
                a->size - (int64_t)sizeof trailer,
                (uint8_t*)&trailer,
                sizeof trailer,
                SYS_RIGHT_READ)
            || memcmp(trailer.magic, SYS_PROGRAM_MAGIC, 8) || !!trailer.direction != !!a->argument
            || memcmp(trailer.key.boot, a->expected, 32))
            return;
        request.assets = *(const uint8_t*)a->assets ? (uint64_t)a->assets[1] : 0;
        request.size = (uint64_t)a->size;
    }
    request.instance = (uint64_t)a->instance;
    request.binary = (uint64_t)a->binary;
    request.ram_share = (uint64_t)a->budget;
    request.slot = SYS_CELL_ANY;
    request.heap = (uint64_t)a->heap[1];
    request.store = (uint64_t)a->data[1];
    uint64_t n = 0;
    if (a->argument) {
        const uint8_t* src = a->argument + 8;
        if (table)
            n = app_pack(table, type, bytes, src);
        else {
            if (size < 0) {
                memcpy(&n, src, 8);
                src += 8;
            } else
                n = (uint64_t)size;
            if (n <= SYS_MSG_MAX)
                memcpy(bytes, src, n);
        }
        if (n > SYS_MSG_MAX)
            return;
    }
    /* An empty first message still has a payload. Only start0 omits it. */
    int64_t h = admit(&request, a->argument ? bytes : NULL, (uint32_t)n, lo, hi);
    if (h < 0) {
        out->index = h;
        return;
    }
    out->index = (int64_t)request.index;
    out->incarnation = request.incarnation;
    out->owner = (struct optional_cell){ 1, h };
    memset(a->heap, 0, 16);
    memset(a->data, 0, 16);
    if (a->argument)
        memset(a->argument, 0, size < 0 ? 16 : 8 + (size_t)size);
}

/* The handles that a private message holds. Their positions are fixed for
 * the life of the queue. */
static int queued_fields(
    const struct channel* ch, uint16_t fields[MESSAGE_FIELDS], const uint8_t* src) {
    fields[0] = 0;
    int n = ch->size ? record_fields(fields, ch->lo, ch->hi, src, ch->size, false) : 1;
    cell_assert(n >= 0);
    return n;
}

/* A handle that the message owns, or 0. A refused loan remains with its lender. */
static int64_t queued_handle(const uint8_t* src, uint16_t field) {
    int64_t value;
    memcpy(&value, src + (field & ~7u), 8);
    return (field & 3) == 3 && value <= 0 ? 0 : value;
}

/* The next handle in the queue of a channel without readers, or false. The
 * newest message goes first. */
static bool next_queued(struct channel* ch, int64_t* value) {
    uint16_t fields[MESSAGE_FIELDS];
    while (ch->count) {
        const uint8_t* src = slot_at(ch, (ch->head + ch->count - 1) % ch->capacity);
        if (ch->released < (uint32_t)queued_fields(ch, fields, src)) {
            *value = queued_handle(src, fields[ch->released++]);
            return true;
        }
        ch->released = 0;
        --ch->count;
    }
    return false;
}

/* Release what a message holds that was refused before it was queued. */
static void retire_ends(const struct channel* ch, const uint8_t* src) {
    uint16_t fields[MESSAGE_FIELDS];
    int      n = queued_fields(ch, fields, src);
    for (int i = 0; i < n; ++i)
        if (!app_cap_drop(queued_handle(src, fields[i])))
            fail("drop: invalid owned handle\n");
}

static void release_fields(const uint8_t* src, const uint16_t* fields, int count) {
    for (int i = 0; i < count; ++i) {
        int64_t value;
        memcpy(&value, src + (fields[i] & ~7u), 8);
        if ((fields[i] & 3) != 3 || value > 0)
            cell_assert(app_cap_drop(value));
    }
}

enum delivery { BLOCK, CHOICE, POST };

static int64_t send_record(
    enum delivery        mode,
    int64_t              h,
    const uint8_t*       src,
    uint32_t             size,
    uint64_t             lo,
    uint64_t             hi,
    const struct layout* table,
    uint32_t             type) {
    static uint8_t         bytes[SYS_MSG_MAX];
    static struct outgoing out;
    uint16_t               fields[MESSAGE_FIELDS];
    struct channel*        ch = channel_of(h, TX);
    bool                   select = mode == CHOICE;
    if (ch && !ch->tx && !ch->size && size == 8 && lo <= 3 && !hi) {
        uint64_t value;
        memcpy(&value, src, sizeof value);
        if (select)
            return try_send(h, value, true);
        if (!lo)
            return try_send(h, value, true) == 1;
        if (lo == 3 && (int64_t)value <= 0)
            return 0; /* A private queue cannot admit a Memory loan. */
        ch->endpoints = true;
        if (mode == POST ? try_send(h, value, true) == 1 : app_send(h, value, 0))
            return 1;
        if (!app_cap_drop((int64_t)value))
            fail("send: invalid queued endpoint\n");
        return 0;
    }
    if (ch && ch->size) {
        /* Keep the packed snapshot live while an offer is parked.
         * A shared scratch buffer could be overwritten by another task. */
        uint64_t     packed[1 + SYS_MSG_MAX / 8];
        struct sized msg;
        cell_assert(size <= SYS_MSG_MAX || (!table && size == ch->size));
        if (lo) {
            cell_assert(!table && size == ch->size);
            cell_assert(!ch->endpoints || (ch->lo == lo && ch->hi == hi));
            ch->endpoints = true;
            ch->lo = lo;
            ch->hi = hi;
            int count = record_fields(fields, lo, hi, src, size, false);
            cell_assert(count >= 0);
            for (int i = 0; i < count; ++i) {
                int64_t end;
                memcpy(&end, src + (fields[i] & ~7u), 8);
                /* A private queue can hold an owned handle as is.
                 * Only Bedrock can admit a loan and arrange its return. */
                if ((fields[i] & 3) == 3) {
                    if (end > 0)
                        continue;
                    if (!select)
                        retire_ends(ch, src);
                    return 0;
                }
                cell_assert(end < 0);
                if (end == handle(RX, index_of(h), ch->row.generation)) {
                    if (!select)
                        retire_ends(ch, src);
                    return 0;
                }
            }
        }
        if (table) {
            cell_assert(ch->size == PACKED_SIZE || ch->size == ARRAY_SIZE);
            packed[0] = app_pack(table, type, packed + 1, src);
            if (packed[0] > SYS_MSG_MAX)
                return 0;
            msg = (struct sized){ packed + 1, packed[0] };
            size = ch->size;
            src = size == PACKED_SIZE ? (const uint8_t*)&msg : (const uint8_t*)packed;
        }
        cell_assert(size == ch->size);
        int64_t result;
        if (mode != BLOCK) {
            result = try_send(h, (uintptr_t)src, true);
            if (mode == POST)
                result = result == 1;
        } else
            result = app_fixed_send(h, src, size);
        if (lo && !select && result <= 0)
            retire_ends(ch, src);
        return result;
    }
    cell_assert(ch && ch->tx);
    int count = record_fields(fields, lo, hi, src, size, false);
    cell_assert(count >= 0);
    if (size > sizeof bytes) { /* only a private channel takes more */
        cell_assert(!table);
        if (!select)
            release_fields(src, fields, count);
        return 0;
    }
    struct task* me = current;
    for (;;) {
        uint64_t n = size;
        if (table) {
            n = app_pack(table, type, bytes, src);
            if (n > SYS_MSG_MAX)
                break;
        } else
            memcpy(bytes, src, size);
        if (mode == POST)
            notices();
        if (!prepare(&out, bytes, fields, count, true)) {
            transferred(&out, false);
            break;
        }
        int64_t r = transmit(
            ch,
            n ? bytes : NULL,
            (uint32_t)n,
            count ? out.caps : NULL,
            count,
            mode == POST   ? 0
            : select       ? SYS_MSG_NOW | SYS_MSG_ROOM
            : me->canceled ? SYS_MSG_NOW
                           : SYS_MSG_ROOM | SYS_MSG_OFFER);
        transferred(&out, r >= 0);
        if (select && r == SYS_E_AGAIN)
            return -1;
        if (r >= 0) {
            cell_assert(!select || !r);
            if (!r) {
                choices();
                return 1;
            }
            if (mode == POST) {
                remember((uint64_t)r, NULL);
                return 1;
            }
            me->seq = (uint64_t)r;
            remember(me->seq, me);
            return park(h, SENDING, 0);
        }
        if (mode == POST || r != SYS_E_AGAIN || me->canceled)
            break;
        me->retry = false;
        (void)park(h, SENDING, 0);
        if (!me->retry || me->canceled)
            break;
        ch = channel_of(h, TX); /* another task can have dropped it since */
        if (!ch)
            break;
    }
    if (!select)
        release_fields(src, fields, count);
    return 0;
}

struct record_offer {
    const struct layout* table;
    uint64_t             lo, hi;
    uint32_t             size, type;
};
_Static_assert(sizeof(struct record_offer) == 32, "record offer ABI");

static int try_record(struct offer a) {
    const struct record_offer* r = a.record;
    return (int)send_record(
        CHOICE, a.h, (const uint8_t*)a.word, r->size, r->lo, r->hi, r->table, r->type);
}

static void release_record(struct offer a) {
    const struct record_offer* r = a.record;
    uint16_t                   fields[MESSAGE_FIELDS];
    const uint8_t*             src = (const uint8_t*)a.word;
    int                        n = record_fields(fields, r->lo, r->hi, src, r->size, false);
    cell_assert(n >= 0);
    release_fields(src, fields, n);
}

/* Keep the body in the caller's frame. Losing an arm consumes
 * its handles but a retry never reevaluates or consumes them. */
void app_select_record(
    int64_t              h,
    const uint8_t*       src,
    uint32_t             size,
    uint64_t             lo,
    uint64_t             hi,
    const struct layout* table,
    uint32_t             type,
    struct record_offer* pending) {
    struct channel* ch = channel_of(h, TX);
    if (!h) {
        offer(DISABLED, 0);
        return;
    }
    cell_assert(ch != NULL);
    if (table && ch->size) {
        cell_assert(!lo && !hi && (ch->size == ARRAY_SIZE || ch->size == PACKED_SIZE));
        struct sized* msg = (struct sized*)(pending + 1);
        uint64_t*     packed = (uint64_t*)(msg + 1);
        packed[0] = app_pack(table, type, packed + 1, src);
        *msg = (struct sized){ packed + 1, packed[0] };
        offer(h, ch->size == ARRAY_SIZE ? (uintptr_t)packed : (uintptr_t)msg);
        if (packed[0] > SYS_MSG_MAX)
            current->offers[current->filled - 1].gift = REFUSED;
        return;
    }
    offer(h, (uintptr_t)src);
    *pending = (struct record_offer){ table, lo, hi, size, type };
    struct task*  me = current;
    struct offer* a = &me->offers[me->filled - 1];
    a->stride = RECORD_OFFER;
    a->record = pending;
}

int64_t app_send_packed(
    int64_t              h,
    const uint8_t*       src,
    uint32_t             size,
    uint64_t             lo,
    uint64_t             hi,
    const struct layout* table,
    uint32_t             type,
    int64_t              next) {
    current->then = next;
    return follow(send_record(BLOCK, h, src, size, lo, hi, table, type));
}

int64_t app_post_record(int64_t h, const uint8_t* src, uint32_t size, uint64_t lo, uint64_t hi) {
    return send_record(POST, h, src, size, lo, hi, NULL, 0);
}

int64_t app_send_record(
    int64_t h, const uint8_t* src, uint32_t size, uint64_t lo, uint64_t hi, int64_t next) {
    return app_send_packed(h, src, size, lo, hi, NULL, 0, next);
}

int64_t app_mail_valid(int64_t h) {
    struct channel* ch = channel_of(h, RX);
    cell_assert(ch != NULL);
    ch->strict = true;
    bool valid = !ch->malformed;
    ch->malformed = false;
    return valid;
}

/* Whether the receive ends with None. Otherwise it waits for the next. */
static bool malformed(int64_t h) {
    struct channel* ch = channel_of(h, RX);
    if (!ch)
        return true; /* Another task closed the last reader. */
    ch->malformed = true;
    if (!ch->strict)
        return false;
    while (match(ch, RX, NULL)) {}
    return true;
}

static bool receive(int64_t h, struct sys_event* event) {
    struct task* me = current;
    if (me->selected) {
        cell_assert(me->selected == h);
        me->selected = 0;
        if (me->accepted)
            *event = *me->selected_page;
        return me->accepted;
    }
    struct channel* ch = channel_of(h, RX);
    if (ch && ch->closed && !ch->rx)
        return false;
    cell_assert(ch && (ch->rx || ch->events));
    ch->record = true;
    if (ch->strict && ch->malformed)
        return false;
    if (ch->rx && me->canceled && !ch->stored && !ch->closed && !ch->credit && !ch->batch) {
        int64_t r = hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_NOW, ch->rx, 1, 0, 0, 0, 0);
        if (r == SYS_E_CLOSED) {
            ch->closed = true;
            changed(ch);
        } else if (r < 0 && r != SYS_E_BUSY)
            fail("recv: Bedrock refused a poll\n");
        notices();
    }
    if (ch->stored) {
        *event = *ch->arrived;
        consume(ch);
        return true;
    }
    if (ch->closed)
        return false;
    me->packet = event;
    bool ok = park(h, RECEIVING, 0);
    me->packet = NULL;
    return ok;
}

struct packet {
    int64_t             size;
    struct sys_cap_slot gift;
    uint8_t             bytes[SYS_MSG_MAX];
};

static bool packet_fits(struct source from, const struct sys_event* e) {
    return from.duplex && e->size <= SYS_MSG_MAX && e->ncaps <= 1
        && (!e->ncaps || hcall(SYS_OP_MEM_MAP, e->caps[0], 0, 0, 0, 0, 0) >= 0);
}

int64_t app_recv_packet(int64_t h, struct packet* dst) {
    struct source    from = incoming(h);
    struct sys_event e;
    if (from.size) /* sent whole within the cell */
        return app_fixed_recv(h, dst, sizeof *dst);
    memset(dst, 0, sizeof *dst);
    while (receive(h, &e)) {
        if (packet_fits(from, &e)) {
            dst->size = e.size;
            if (e.ncaps) {
                dst->gift.tag = 1;
                dst->gift.handle = e.caps[0];
            }
            memcpy(dst->bytes, e.payload, e.size);
            return 1;
        }
        retire(&e);
        if (malformed(h))
            break;
    }
    return 0;
}

/* KVR sends control words without the G option tags. Expand those
 * exact records before the ordinary attachment and schema checks. */
static void replica_message(struct sys_event* e, uint32_t size) {
    if (size == sizeof(struct sys_boot_message)) {
        if (!e->size && e->ncaps == 2) {
            const struct sys_boot_message boot = { .gpu_recv.tag = 1, .clipboard_grant.tag = 1 };
            memcpy(e->payload, &boot, sizeof boot);
            e->size = sizeof boot;
        }
        return;
    }
    struct {
        uint32_t            kind, reserved;
        uint8_t             body[48];
        struct sys_cap_slot grant, port;
    } msg = { 0 };
    if (size == sizeof msg && e->size <= sizeof(struct kvr_pair)) {
        memcpy(&msg, e->payload, e->size);
        if (e->size == sizeof(struct kvr_select) && e->ncaps == 2 && msg.kind == KVR_SELECT)
            msg.grant.tag = msg.port.tag = 1;
        else if (e->size == sizeof(struct kvr_pair) && e->ncaps == 1 && msg.kind == KVR_PAIR)
            msg.port.tag = 1;
        else if (
            e->size != sizeof(struct kvr_control) || e->ncaps
            || (msg.kind != KVR_END && msg.kind != KVR_RETRY))
        {
            e->size = 0;
            return;
        }
        memcpy(e->payload, &msg, sizeof msg);
        e->size = sizeof msg;
    } else
        e->size = 0;
}

/* The number of attachments, each at its place in the record, or -1.
 * No message is as large as a type over SYS_MSG_MAX. */
static int message_fields(
    uint16_t                fields[MESSAGE_FIELDS],
    const struct sys_event* e,
    uint32_t                size,
    uint64_t                lo,
    uint64_t                hi,
    bool                    packed) {
    if (packed ? e->size < size : e->size != size)
        return -1;
    int count = record_fields(fields, lo, hi, e->payload, size, true);
    for (uint32_t i = 0; i < e->ncaps; ++i)
        if ((int64_t)e->caps[i] <= 0)
            return -1;
    return count >= 0 && (uint32_t)count == e->ncaps ? count : -1;
}

bool app_check(
    const uint8_t*, uint32_t, const uint8_t*, uint64_t, uint32_t, const struct layout*, uint32_t);
bool app_check_items(const uint8_t*, uint64_t, uint32_t, const uint8_t*, uint32_t);

/* Whether the message delivered to a select can choose arm a. Release
 * the attachments of one which cannot. The arm's receive repeats the
 * check as it imports them, so the two must agree. */
static bool admissible(struct offer a, struct source from) {
    const struct expected* x = a.expected;
    struct sys_event*      e = (struct sys_event*)a.word;
    uint16_t               fields[MESSAGE_FIELDS];
    bool                   ok;
    if (x->type == EXPECT_PACKET)
        ok = packet_fits(from, e);
    else if (x->size) {
        if (from.replica)
            replica_message(e, x->size);
        ok = message_fields(fields, e, x->size, x->lo, x->hi, x->table) >= 0
          && (!x->schema
              || app_check(x->schema, x->len, e->payload, e->size, x->size, x->table, x->type));
    } else
        ok = !e->ncaps && e->size % x->type == 0
          && (!x->schema
              || app_check_items(e->payload, e->size / x->type, x->type, x->schema, x->len));
    if (!ok)
        retire(e);
    return ok;
}

static int64_t recv_wire(
    int64_t              h,
    uint8_t*             dst,
    uint32_t             size,
    uint64_t             lo,
    uint64_t             hi,
    const uint8_t*       schema,
    uint32_t             len,
    const struct layout* table,
    uint32_t             type) {
    struct sys_event e;
    uint16_t         fields[MESSAGE_FIELDS];
    struct source    from = incoming(h);
    bool             admitted = current->selected != 0;
    while (receive(h, &e)) {
        if (from.replica && !admitted)
            replica_message(&e, size);
        int count = message_fields(fields, &e, size, lo, hi, table != NULL);
        if (count < 0
            || (schema && !app_decode(schema, len, e.payload, e.size, dst, size, table, type)))
        {
            retire(&e);
            if (malformed(h))
                break;
            continue;
        }
        if (!schema)
            memcpy(dst, e.payload, size);
        for (int i = 0; i < count; ++i) {
            uint32_t k = fields[i] & 3;
            int64_t  value = k == 3 ? (int64_t)e.caps[i] : import_end(e.caps[i], k == 1 ? TX : RX);
            if (from.replica && k == 2)
                app_replica_adapt(value);
            memcpy(dst + (fields[i] & ~7u), &value, sizeof value);
        }
        return 1;
    }
    memset(dst, 0, size);
    return 0;
}

int64_t app_recv_typed(
    int64_t        h,
    uint8_t*       dst,
    uint32_t       size,
    uint64_t       lo,
    uint64_t       hi,
    const uint8_t* schema,
    uint32_t       len) {
    if (incoming(h).size)
        return app_fixed_recv(h, dst, size);
    return recv_wire(h, dst, size, lo, hi, schema, len, NULL, 0);
}

int64_t app_recv_packed(
    int64_t              h,
    void*                dst,
    uint64_t             lo,
    uint64_t             hi,
    const uint8_t*       schema,
    uint32_t             len,
    const struct layout* table,
    uint32_t             type) {
    uint32_t size = app_holder_size(table, type);
    uint32_t local = incoming(h).size;
    cell_assert(table != NULL);
    if (local) {
        cell_assert(!lo && !hi);
        uint64_t data[1 + SYS_MSG_MAX / 8];
        cell_assert(local == PACKED_SIZE || local == ARRAY_SIZE);
        if (!app_fixed_recv(h, data, local))
            return 0;
        cell_assert(
            app_decode(schema, len, (const uint8_t*)(data + 1), data[0], dst, size, table, type));
        return 1;
    }
    return recv_wire(h, dst, size, lo, hi, schema, len, table, type);
}

int64_t app_recv_record(int64_t h, uint8_t* dst, uint32_t size, uint64_t lo, uint64_t hi) {
    if (incoming(h).local && size == 8 && lo >= 1 && lo <= 3 && !hi) {
        struct task* me = current;
        if (!me->selected)
            return app_recv(h, (uint64_t*)dst);
        me->selected = 0;
        if (me->accepted)
            memcpy(dst, &me->word, 8);
        return me->accepted;
    }
    return app_recv_typed(h, dst, size, lo, hi, NULL, 0);
}

/* Ordinary records and variants have no attachments. Apply the
 * same tag and boolean validation as decode before returning Some. */
int64_t app_recv_flat(int64_t h, uint8_t* dst, uint32_t size, const uint8_t* schema, uint32_t len) {
    return app_recv_typed(h, dst, size, 0, 0, schema, len);
}

uint64_t app_extent(const struct layout*, uint32_t, const uint8_t*);

void app_select_sized(
    int64_t h, const void* src, const struct layout* table, uint32_t type, struct sized* pending) {
    if (!h) {
        offer(DISABLED, 0);
        return;
    }
    struct channel* ch = channel_of(h, TX);
    cell_assert(ch && ch->size == SIZED_SIZE);
    *pending = (struct sized){ src, app_extent(table, type, src) };
    offer(h, (uintptr_t)pending);
}

int64_t app_send_sized(int64_t h, const void* src, const struct layout* table, uint32_t type) {
    struct sized msg = { src, app_extent(table, type, src) };
    return app_fixed_send(h, &msg, SIZED_SIZE);
}

int64_t app_recv_sized(int64_t h, void* dst, uint64_t empty) {
    if (app_fixed_recv(h, dst, SIZED_SIZE))
        return 1;
    cell_assert(empty <= SYS_DATA_STACK_SIZE - 8);
    memset(dst, 0, empty);
    return 0;
}

/* Message length is authoritative on the wire. Array length
 * belongs to the receiver's own stack, outside the payload. */
int64_t app_send_bytes(int64_t h, const uint64_t* src, int64_t next) {
    struct channel* ch = channel_of(h, TX);
    if (ch && ch->size == SIZED_SIZE) {
        struct sized msg = { src, 8 + *src };
        return app_fixed_send(h, &msg, SIZED_SIZE);
    }
    if (ch && ch->size == ARRAY_SIZE)
        return *src <= SYS_MSG_MAX && app_fixed_send(h, src, ARRAY_SIZE);
    if (!ch || !ch->tx)
        return 0;
    if (*src > SYS_MSG_MAX)
        return 0;
    return app_send_packed(h, (const uint8_t*)(src + 1), (uint32_t)*src, 0, 0, NULL, 0, next);
}

int64_t app_recv_bytes(int64_t h, uint64_t* dst) {
    uint32_t local = incoming(h).size;
    if (local == SIZED_SIZE)
        return app_recv_sized(h, dst, 8);
    if (local == ARRAY_SIZE) {
        *dst = 0;
        return app_fixed_recv(h, dst, ARRAY_SIZE);
    }
    struct sys_event e;
    while (receive(h, &e)) {
        if (e.ncaps) {
            retire(&e);
            if (malformed(h))
                break;
            continue;
        }
        *dst = e.size;
        memcpy(dst + 1, e.payload, e.size);
        return 1;
    }
    *dst = 0;
    return 0;
}

int64_t app_send_array(
    int64_t h, const uint64_t* src, uint32_t stride, const uint8_t* shape, uint32_t len) {
    if (!app_check_array(src, stride, shape, len))
        return -1;
    struct channel* ch = channel_of(h, TX);
    if (ch && ch->size == SIZED_SIZE) {
        /* A local-only queue holds the array as it is, count and all. */
        struct sized msg = { src, 8 + *src * stride };
        return app_fixed_send(h, &msg, SIZED_SIZE);
    }
    if (*src > SYS_MSG_MAX / stride)
        return 0;
    uint64_t packet[1 + SYS_MSG_MAX / 8];
    array_packet(packet, src, stride);
    return app_send_bytes(h, packet, 0);
}

int64_t app_recv_array(
    int64_t h, uint64_t* dst, uint32_t stride, const uint8_t* shape, uint32_t len) {
    struct channel* ch = channel_of(h, RX);
    if (ch && ch->size == SIZED_SIZE)
        return app_recv_sized(h, dst, 8);
    while (app_recv_bytes(h, dst)) {
        if (*dst % stride == 0) {
            *dst /= stride;
            if (app_check_array(dst, stride, shape, len))
                return 1;
        }
        if (malformed(h))
            break;
    }
    return 0;
}

/* Fire-and-forget sends never park. A positive sequence belongs
 * to the queue until TAKEN or CLOSED arrives. */
static int64_t submit(
    struct channel* ch, const void* data, uint64_t n, const struct sys_attachment* gift) {
    static uint8_t               bytes[SYS_MSG_MAX];
    static struct sys_attachment cap;
    if (n > sizeof bytes)
        return SYS_E_BOUNDS;
    if (n)
        memcpy(bytes, data, n);
    if (gift)
        cap = *gift;
    notices();
    int64_t r = cell_msg_send_attached(
        ch->tx, n ? bytes : NULL, n, gift ? &cap : NULL, gift ? 1 : 0, 0);
    if (r > 0)
        remember((uint64_t)r, NULL);
    return r;
}

/* An identified, nondelegable port can own future credit. Other
 * readers poll only queued bytes so a prefetch cannot consume an
 * alias's next message. A failed poll reserves no queue storage. */
int64_t app_mail_prefetch(int64_t reader, uint64_t n) {
    struct channel* ch = channel_of(reader, RX);
    if (!ch || !ch->rx || ch->closed || (ch->strict && ch->malformed) || !n || n > SYS_CQ_ENTRIES)
        return 0;
    if (ch->credit || ch->batch || ch->stored)
        return 1;
    _Static_assert(
        SYS_CQ_ENTRIES < 32 && sizeof(struct sys_event) == SYS_PAGE_SIZE,
        "the prefetch window has one bit per page");
    if (!batch_pages)
        batch_pages = cell_pool_run(SYS_CQ_ENTRIES);
    if (!batch_pages)
        return 0;
    uint32_t used = batch_mask & ~reservation(ch);
    uint32_t room = ch->room < n ? (uint32_t)n : ch->room;
    uint32_t mask = (1u << room) - 1, base = 0;
    while (used & (mask << base)) {
        if (++base + room > SYS_CQ_ENTRIES)
            return 0;
    }
    int64_t got = hcall_flags(SYS_OP_MSG_RECV, ch->sole ? 0 : SYS_RECV_NOW, ch->rx, n, 0, 0, 0, 0);
    if (got < 0)
        return 0;
    batch_mask = used | (mask << base);
    ch->base = (uint8_t)base;
    ch->room = (uint8_t)room;
    ch->first = 0;
    ch->batch = (uint8_t)(ch->sole ? n : (uint64_t)got);
    ch->record = true;
    changed(ch);
    return 1;
}

int64_t app_mail_submit(int64_t h, const void* data, uint64_t n) {
    return submit(channel_of(h, TX), data, n, NULL);
}

int64_t app_mail_share(int64_t h, const void* data, uint64_t n, int64_t memory) {
    int64_t copy = cell_cap_clone(memory, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);
    if (copy <= 0)
        return copy;
    struct sys_attachment gift = { (uint64_t)copy, SYS_RIGHT_READ, SYS_CAP_MOVE };
    int64_t               result = submit(channel_of(h, TX), data, n, &gift);
    if (result < 0 && cell_cap_drop(copy) < 0)
        fail("share: cannot retire refused clone\n");
    return result;
}

/* One ring submission, with the results in source order. Before
 * publishing the slot addresses, copy the bytes into cell RAM. */
int64_t app_mail_many(
    int64_t h, const void* src, uint64_t n, uint64_t width, int64_t* out, uint64_t count) {
    struct channel* ch = channel_of(h, TX);
    if (!ch || !ch->tx || !count || count > SYS_CHANNEL_DEPTH || !width || width > SYS_MSG_MAX
        || n != count * width)
        return 0;
    static uint8_t bytes[SYS_CHANNEL_DEPTH * SYS_MSG_MAX];
    memcpy(bytes, src, n);
    _Static_assert(SYS_CHANNEL_DEPTH < SYS_RING_SLOT_COUNT, "a batch fits an empty ring");
    notices();
    hcall_flush();
    uint32_t first = ring->head;
    for (uint64_t i = 0; i < count; ++i)
        hcall_push(SYS_OP_MSG_SEND, ch->tx, (uintptr_t)(bytes + i * width), width, 0, 0, 0);
    hcall_flush();
    for (uint64_t i = 0; i < count; ++i) {
        int64_t r = ring->slots[(first + i) % SYS_RING_SLOT_COUNT].result;
        out[i] = r;
        if (r > 0)
            remember((uint64_t)r, NULL);
    }
    return 1;
}

/* Transfer only the peer end. A failed submit moves neither handle. */
int64_t app_mail_offer(int64_t control, const void* bytes, uint64_t size) {
    struct channel* ch = channel_of(control, TX);
    if (!ch || (!ch->tx && !ch->shared) || size > SYS_MSG_MAX)
        return SYS_E_INVALID;
    if (!ch->tx)
        return SYS_E_CLOSED;
    const uint32_t duplex = SYS_RIGHT_SEND | SYS_RIGHT_RECV;
    static int64_t peer;
    int64_t        port = cell_channel_create(
        SYS_CHANNEL_DEPTH, duplex, duplex | SYS_RIGHT_TRANSFER, &peer);
    if (port < 0)
        return port;
    struct sys_attachment gift = { (uint64_t)peer, duplex, SYS_CAP_MOVE };
    int64_t               r = submit(ch, bytes, size, &gift);
    if (r >= 0)
        return port;
    cell_assert(cell_cap_drop(peer) == 0);
    cell_assert(cell_cap_drop(port) == 0);
    return r;
}

/* how 0 keeps the mapped Memory and sends a read-only clone.
 * how 1 moves the clone supplied by the caller. how 2 consumes
 * a writer, including when Bedrock declines its transfer. */
int64_t app_sendraw(int64_t h, int64_t gift, const void* data, uint64_t n, uint64_t how) {
    struct channel* ch = channel_of(h, TX);
    if (!ch || !ch->tx)
        fail("sendraw: the channel does not cross cells\n");
    if (n > SYS_MSG_MAX)
        fail("sendraw: a message larger than SYS_MSG_MAX\n");
    struct channel* moved = NULL;
    uint32_t        rights = SYS_RIGHT_SAME;
    if (how == 2) {
        gift = stage(gift, 1, &moved);
        if (gift <= 0)
            return 0;
    } else {
        const int64_t* opt = (const void*)(uintptr_t)gift;
        gift = (*(const uint8_t*)opt) ? opt[1] : 0;
        rights = SYS_RIGHT_READ | SYS_RIGHT_DELEGATE;
        if (gift && !how) {
            gift = cell_cap_clone(gift, rights);
            if (gift <= 0)
                fail("sendraw: the gift cannot be cloned\n");
        }
    }
    struct sys_attachment attachment = { (uint64_t)gift, rights, SYS_CAP_MOVE };
    int64_t               r = submit(ch, data, n, gift ? &attachment : NULL);
    if (r >= 0) {
        if (moved)
            share(moved);
        return 1;
    }
    if (gift && cell_cap_drop(gift) < 0)
        fail("sendraw: cannot retire refused attachment\n");
    if (r == SYS_E_FULL || r == SYS_E_CLOSED || r == SYS_E_IO || (!n && r == SYS_E_INVALID)
        || (how == 2 && (r == SYS_E_INVALID || r == SYS_E_RIGHTS)))
        return 0;
    fail("sendraw: refused by Bedrock\n");
}
