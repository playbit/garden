/* lang/crt.c: the runtime of coroutines and channels that lang build
 * generates into a program that uses them (docs/lang.md section 4,
 * docs/lang_plan.md A6): C text written into the declarations after every
 * coroutine root is emitted (lang/cco.c), since it lists them. Nothing
 * here is in cell/: the whole of it is per program, in its .bss.
 *
 *  - The frames. One table of G_COROUTINES_MAX records, each a header and
 *    the union of every root's frame struct: the frames enum of lang.md 4,
 *    at the size of its largest variant, so that every element is the
 *    same size and a slot can hold any coroutine. A slot is taken by go
 *    and freed when its task is awaited or, if the task was dropped, when
 *    the coroutine ends; a generation in the task handle tells a stale
 *    handle from a reused slot.
 *  - The channels. One table of G_CHANNELS_MAX records and one arena of
 *    G_CHANNEL_BYTES_MAX for their buffers, taken at channel and never
 *    freed, since a chan is a capability without a drop inside a cell yet.
 *    Go's semantics (lang.md 4): a recv takes from the buffer, or from the
 *    first waiting sender, or parks; a send hands the value to the first
 *    waiting receiver, or buffers it, or parks; close fails every parked
 *    coroutine of the channel. Each parked case is a node in the
 *    channel's receive or send queue, FIFO, and a select parks on every
 *    case's channel at once; the counterpart that completes a case takes
 *    the node, copies the value through the pointer it holds and wakes
 *    the coroutine with the case's index.
 *  - The scheduler. A run queue of frame indices; the coroutine at its
 *    head runs until it returns, by one switch on its tag; a coroutine
 *    that returns with its status still running has finished. When the
 *    queue is empty: a coroutine waiting on a completion-queue event (none
 *    in A6, which has no construct that waits on one; A7's messages are
 *    the first) means one WAIT, then the events are handed out; otherwise
 *    every coroutine is asleep and the cell ends with a report naming
 *    each and what it waits on, as Go reports its goroutines, with exit
 *    status 2 (Decision). main is the first coroutine and its return ends
 *    the cell with 0, as exit does.
 *
 * Nothing is iterated in address order: queues are indices, and the
 * report walks the table from 1. Decisions are marked "Decision:". */
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include "lang/emit.h"

static void dput(struct emitter* em, const char* s) {
    ebuf_put(&em->decls, s);
}

static void dfmt(struct emitter* em, const char* fmt, ...) {
    char    tmp[2048];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(tmp, sizeof tmp, fmt, ap);
    va_end(ap);
    if (n < 0 || (uint32_t)n >= sizeof tmp) {
        em->decls.overflow = 1;
        return;
    }
    dput(em, tmp);
}

/* The tables and the names, per program. */
static void rt_tables(struct emitter* em) {
    char rn[CX_MAX];
    char name[40];
    dfmt(
        em,
        "\n/* ---- coroutines and channels (docs/lang.md 4): the generated runtime ---- */\n"
        "#define G_COROUTINES_MAX %u\n"
        "#define G_CHANNELS_MAX %u\n"
        "#define G_CHANNEL_BYTES_MAX %u\n"
        "#define G_WAIT_MAX %u\n"
        "\n",
        CO_FRAMES_MAX,
        CO_CHANNELS_MAX,
        CO_CHANNEL_BYTES_MAX,
        em->co->select_max);
    dput(
        em,
        "/* The operations the program's code calls: some programs use only a few. */\n"
        "#define G_RT static __attribute__((unused))\n"
        "\n"
        "enum { G_FREE, G_READY, G_RUNNING, G_WAIT_CHAN, G_WAIT_SELECT, G_WAIT_TASK, "
        "G_WAIT_EVENT, G_DONE };\n"
        "\n"
        "/* One case a coroutine waits on: a node of a channel's queue, numbered\n"
        " * co * G_WAIT_MAX + k; 0 ends a queue, since coroutine 0 is none. */\n"
        "struct g_wait {\n"
        "    int64_t ch;\n"
        "    void*   data;    /* recv: where the value goes; send: where it is */\n"
        "    int32_t next;\n"
        "    uint8_t is_send;\n"
        "};\n"
        "\n"
        "struct g_co {\n"
        "    uint8_t  fn;       /* the coroutine: the tag of the frames enum */\n"
        "    uint8_t  status;\n"
        "    uint8_t  canceled; /* its task was dropped: it never waits again */\n"
        "    uint8_t  dropped;  /* nothing will await it: freed when it ends */\n"
        "    uint32_t state;    /* the resume point */\n"
        "    uint32_t gen;      /* bumped when the slot is freed: part of the task handle */\n"
        "    int32_t  next;     /* the run queue, or the free list */\n"
        "    int32_t  awaiter;  /* the coroutine awaiting this one, or 0 */\n"
        "    int32_t  fired;    /* the case completed while parked: -1 none, -2 a close */\n"
        "    int64_t  task;     /* G_WAIT_TASK: the handle awaited */\n"
        "    uint32_t nwait;    /* the cases registered */\n"
        "    struct g_wait w[G_WAIT_MAX];\n"
        "    union {\n");
    for (uint32_t k = 1; k <= em->co_count; k++) {
        root_name(em, em->co_roots[k], rn);
        dfmt(em, "        struct g_fr_%s fr_%s;\n", rn, rn);
    }
    dput(
        em,
        "    } u;\n"
        "};\n"
        "\n"
        "struct g_chan {\n"
        "    int64_t  elem;   /* bytes per value */\n"
        "    int64_t  cap;    /* values the buffer holds; 0 unbuffered */\n"
        "    int64_t  count;  /* values in it, from head */\n"
        "    int64_t  head;\n"
        "    uint8_t* buf;\n"
        "    uint8_t  closed;\n"
        "    int32_t  recvq;  /* the parked receivers, FIFO: nodes */\n"
        "    int32_t  recvq_tail;\n"
        "    int32_t  sendq;\n"
        "    int32_t  sendq_tail;\n"
        "};\n"
        "\n"
        "static struct g_co   g_cos[G_COROUTINES_MAX + 1]; /* index 0 is none */\n"
        "static struct g_chan g_chans[G_CHANNELS_MAX + 1];\n"
        "static uint8_t       g_chan_bytes[G_CHANNEL_BYTES_MAX];\n"
        "static uint32_t      g_chan_count;\n"
        "static uint32_t      g_chan_used; /* bytes of the arena taken */\n"
        "static uint32_t      g_co_count;  /* slots ever taken */\n"
        "static int32_t       g_co_free;   /* the free list */\n"
        "static int32_t       g_runq;\n"
        "static int32_t       g_runq_tail;\n"
        "static int32_t       g_current;       /* the coroutine running, 0 between */\n"
        "static uint32_t      g_event_waiters; /* in G_WAIT_EVENT: none in A6 */\n"
        "static const char* const g_co_names[] = {\n    \"?\",\n");
    for (uint32_t k = 1; k <= em->co_count; k++) {
        uint32_t d = em->ck->gnodes[em->co_roots[k]].def;
        dfmt(em, "    \"%s\",\n", tok_cstr(em, em->ck->defs[d].tok, name));
    }
    dput(em, "};\n\n");
}

/* The frames: slots, handles, the run queue. */
static void rt_frames(struct emitter* em) {
    dput(
        em,
        "static void g_runq_push(int32_t i) {\n"
        "    g_cos[i].next = 0;\n"
        "    if (g_runq_tail != 0) {\n"
        "        g_cos[g_runq_tail].next = i;\n"
        "    } else {\n"
        "        g_runq = i;\n"
        "    }\n"
        "    g_runq_tail = i;\n"
        "}\n"
        "\n"
        "static void g_wake(int32_t i) {\n"
        "    if (g_cos[i].status != G_READY && g_cos[i].status != G_RUNNING) {\n"
        "        g_cos[i].status = G_READY;\n"
        "        g_runq_push(i);\n"
        "    }\n"
        "}\n"
        "\n"
        "/* A frame for a coroutine of fn, ready behind the run queue; the caller\n"
        " * fills its parameters before anything else runs. Decision: a child of a\n"
        " * canceled coroutine is born canceled. */\n"
        "static int32_t g_co_new(uint8_t fn) {\n"
        "    int32_t i;\n"
        "    if (g_co_free != 0) {\n"
        "        i = g_co_free;\n"
        "        g_co_free = g_cos[i].next;\n"
        "    } else if (g_co_count < G_COROUTINES_MAX) {\n"
        "        i = (int32_t)++g_co_count;\n"
        "        g_cos[i].gen = 1;\n"
        "    } else {\n"
        "        G_FAIL(\"coroutines: more than G_COROUTINES_MAX live at once\\n\");\n"
        "    }\n"
        "    struct g_co* co = &g_cos[i];\n"
        "    uint32_t     gen = co->gen;\n"
        "    memset(co, 0, sizeof *co);\n"
        "    co->gen = gen;\n"
        "    co->fn = fn;\n"
        "    co->fired = -1;\n"
        "    co->canceled = g_cos[g_current].canceled;\n"
        "    co->status = G_READY;\n"
        "    g_runq_push(i);\n"
        "    return i;\n"
        "}\n"
        "\n"
        "G_RT int64_t g_task_of(int32_t i) {\n"
        "    return (int64_t)(((uint64_t)g_cos[i].gen << 32) | (uint32_t)i);\n"
        "}\n"
        "\n"
        "/* The slot a task handle names, or 0 when it was freed since. */\n"
        "static int32_t g_task_slot(int64_t h) {\n"
        "    uint32_t i = (uint32_t)(uint64_t)h;\n"
        "    uint32_t gen = (uint32_t)((uint64_t)h >> 32);\n"
        "    if (i == 0 || i > g_co_count || g_cos[i].gen != gen || g_cos[i].status == G_FREE) {\n"
        "        return 0;\n"
        "    }\n"
        "    return (int32_t)i;\n"
        "}\n"
        "\n"
        "static void g_co_release(int32_t i) {\n"
        "    g_cos[i].status = G_FREE;\n"
        "    g_cos[i].gen++;\n"
        "    g_cos[i].next = g_co_free;\n"
        "    g_co_free = i;\n"
        "}\n"
        "\n");
}

/* The channel queues and the completion of a parked case. */
static void rt_queues(struct emitter* em) {
    dput(
        em,
        "static struct g_wait* g_node(int32_t n) {\n"
        "    return &g_cos[n / G_WAIT_MAX].w[n % G_WAIT_MAX];\n"
        "}\n"
        "\n"
        "static void g_q_push(int32_t* head, int32_t* tail, int32_t n) {\n"
        "    g_node(n)->next = 0;\n"
        "    if (*tail != 0) {\n"
        "        g_node(*tail)->next = n;\n"
        "    } else {\n"
        "        *head = n;\n"
        "    }\n"
        "    *tail = n;\n"
        "}\n"
        "\n"
        "static int32_t g_q_pop(int32_t* head, int32_t* tail) {\n"
        "    int32_t n = *head;\n"
        "    if (n != 0) {\n"
        "        *head = g_node(n)->next;\n"
        "        if (*head == 0) {\n"
        "            *tail = 0;\n"
        "        }\n"
        "    }\n"
        "    return n;\n"
        "}\n"
        "\n"
        "/* Bound: the queue holds at most one node per case of every coroutine. */\n"
        "static void g_q_remove(int32_t* head, int32_t* tail, int32_t n) {\n"
        "    int32_t prev = 0;\n"
        "    for (int32_t c = *head; c != 0; prev = c, c = g_node(c)->next) {\n"
        "        if (c != n) {\n"
        "            continue;\n"
        "        }\n"
        "        if (prev != 0) {\n"
        "            g_node(prev)->next = g_node(c)->next;\n"
        "        } else {\n"
        "            *head = g_node(c)->next;\n"
        "        }\n"
        "        if (*tail == c) {\n"
        "            *tail = prev;\n"
        "        }\n"
        "        return;\n"
        "    }\n"
        "}\n"
        "\n"
        "static struct g_chan* g_chan_at(int64_t h) {\n"
        "    if (h <= 0 || h > (int64_t)g_chan_count) {\n"
        "        G_FAIL(\"channel: no such channel\\n\");\n"
        "    }\n"
        "    return &g_chans[h];\n"
        "}\n"
        "\n"
        "/* Every case coroutine i registered leaves its channel's queue. */\n"
        "static void g_unlink(int32_t i) {\n"
        "    struct g_co* co = &g_cos[i];\n"
        "    for (uint32_t k = 0; k < co->nwait; k++) {\n"
        "        struct g_chan* ch = g_chan_at(co->w[k].ch);\n"
        "        if (co->w[k].is_send) {\n"
        "            g_q_remove(&ch->sendq, &ch->sendq_tail, i * (int32_t)G_WAIT_MAX + "
        "(int32_t)k);\n"
        "        } else {\n"
        "            g_q_remove(&ch->recvq, &ch->recvq_tail, i * (int32_t)G_WAIT_MAX + "
        "(int32_t)k);\n"
        "        }\n"
        "    }\n"
        "    co->nwait = 0;\n"
        "}\n"
        "\n"
        "/* Case k of the coroutine whose node n is completed (k = -2: its channel\n"
        " * closed): its other cases leave their queues and it is woken. */\n"
        "static void g_fire(int32_t n, int32_t k) {\n"
        "    int32_t i = n / (int32_t)G_WAIT_MAX;\n"
        "    g_unlink(i);\n"
        "    g_cos[i].fired = k;\n"
        "    g_wake(i);\n"
        "}\n"
        "\n");
}

/* The channel operations: what completes now, and the parks. */
static void rt_channels(struct emitter* em) {
    dput(
        em,
        "G_RT int64_t g_chan_new(int64_t elem, uint64_t cap) {\n"
        "    uint64_t bytes = (uint64_t)elem * cap;\n"
        "    if (g_chan_count == G_CHANNELS_MAX) {\n"
        "        G_FAIL(\"channel: more than G_CHANNELS_MAX channels\\n\");\n"
        "    }\n"
        "    if (bytes > G_CHANNEL_BYTES_MAX - g_chan_used) {\n"
        "        G_FAIL(\"channel: the buffers exceed G_CHANNEL_BYTES_MAX bytes\\n\");\n"
        "    }\n"
        "    struct g_chan* ch = &g_chans[++g_chan_count];\n"
        "    memset(ch, 0, sizeof *ch);\n"
        "    ch->elem = elem;\n"
        "    ch->cap = (int64_t)cap;\n"
        "    ch->buf = g_chan_bytes + g_chan_used;\n"
        "    g_chan_used += (uint32_t)bytes;\n"
        "    return (int64_t)g_chan_count;\n"
        "}\n"
        "\n"
        "static uint8_t* g_chan_slot(struct g_chan* ch, int64_t i) {\n"
        "    return ch->buf + (ch->head + i) % ch->cap * ch->elem;\n"
        "}\n"
        "\n"
        "/* A value into dst now: from the buffer, with the first waiting sender's\n"
        " * value moved into the room it leaves so that order holds, or from that\n"
        " * sender directly. 1 took one, 0 nothing now. */\n"
        "static int g_chan_recv_now(struct g_chan* ch, void* dst) {\n"
        "    if (ch->count > 0) {\n"
        "        memcpy(dst, g_chan_slot(ch, 0), (size_t)ch->elem);\n"
        "        ch->head = (ch->head + 1) % ch->cap;\n"
        "        ch->count--;\n"
        "        int32_t n = g_q_pop(&ch->sendq, &ch->sendq_tail);\n"
        "        if (n != 0) {\n"
        "            memcpy(g_chan_slot(ch, ch->count), g_node(n)->data, (size_t)ch->elem);\n"
        "            ch->count++;\n"
        "            g_fire(n, n % (int32_t)G_WAIT_MAX);\n"
        "        }\n"
        "        return 1;\n"
        "    }\n"
        "    int32_t n = g_q_pop(&ch->sendq, &ch->sendq_tail);\n"
        "    if (n != 0) {\n"
        "        memcpy(dst, g_node(n)->data, (size_t)ch->elem);\n"
        "        g_fire(n, n % (int32_t)G_WAIT_MAX);\n"
        "        return 1;\n"
        "    }\n"
        "    return 0;\n"
        "}\n"
        "\n"
        "/* The value at src sent now: to the first waiting receiver, or into the\n"
        " * buffer. 1 sent, 0 nothing now. */\n"
        "static int g_chan_send_now(struct g_chan* ch, const void* src) {\n"
        "    int32_t n = g_q_pop(&ch->recvq, &ch->recvq_tail);\n"
        "    if (n != 0) {\n"
        "        memcpy(g_node(n)->data, src, (size_t)ch->elem);\n"
        "        g_fire(n, n % (int32_t)G_WAIT_MAX);\n"
        "        return 1;\n"
        "    }\n"
        "    if (ch->count < ch->cap) {\n"
        "        memcpy(g_chan_slot(ch, ch->count), src, (size_t)ch->elem);\n"
        "        ch->count++;\n"
        "        return 1;\n"
        "    }\n"
        "    return 0;\n"
        "}\n"
        "\n"
        "/* The running coroutine's case k on channel h, registered but not yet in\n"
        " * the queue. */\n"
        "static void g_register(int64_t h, void* data, uint8_t is_send) {\n"
        "    struct g_co* me = &g_cos[g_current];\n"
        "    struct g_wait* w = &me->w[me->nwait++];\n"
        "    w->ch = h;\n"
        "    w->data = data;\n"
        "    w->is_send = is_send;\n"
        "}\n"
        "\n"
        "static void g_park(uint8_t status) {\n"
        "    struct g_co* me = &g_cos[g_current];\n"
        "    for (uint32_t k = 0; k < me->nwait; k++) {\n"
        "        struct g_chan* ch = g_chan_at(me->w[k].ch);\n"
        "        int32_t        n = g_current * (int32_t)G_WAIT_MAX + (int32_t)k;\n"
        "        if (ch->closed) {\n"
        "            continue; /* never completes: not queued */\n"
        "        }\n"
        "        if (me->w[k].is_send) {\n"
        "            g_q_push(&ch->sendq, &ch->sendq_tail, n);\n"
        "        } else {\n"
        "            g_q_push(&ch->recvq, &ch->recvq_tail, n);\n"
        "        }\n"
        "    }\n"
        "    me->fired = -1;\n"
        "    me->status = status;\n"
        "}\n"
        "\n"
        "/* recv: 1 Some, 0 None, 2 parked. A canceled coroutine gets None where it\n"
        " * would wait (lang.md 4, \"Structured\"). */\n"
        "G_RT int g_recv(int64_t h, void* dst) {\n"
        "    struct g_chan* ch = g_chan_at(h);\n"
        "    if (g_chan_recv_now(ch, dst)) {\n"
        "        return 1;\n"
        "    }\n"
        "    if (ch->closed || g_cos[g_current].canceled) {\n"
        "        return 0;\n"
        "    }\n"
        "    g_cos[g_current].nwait = 0;\n"
        "    g_register(h, dst, 0);\n"
        "    g_park(G_WAIT_CHAN);\n"
        "    return 2;\n"
        "}\n"
        "\n"
        "/* After a park: the case fired (1), or a close or a cancel woke it (0). */\n"
        "static int g_chan_resume(struct g_co* co) {\n"
        "    int32_t f = co->fired;\n"
        "    g_unlink((int32_t)(co - g_cos));\n"
        "    co->fired = -1;\n"
        "    return f == 0;\n"
        "}\n"
        "\n"
        "G_RT int g_recv_resume(struct g_co* co) {\n"
        "    return g_chan_resume(co);\n"
        "}\n"
        "\n"
        "/* send: 1 true, 0 false (closed, or canceled where it would wait), 2 parked. */\n"
        "G_RT int g_send(int64_t h, const void* src) {\n"
        "    struct g_chan* ch = g_chan_at(h);\n"
        "    if (ch->closed) {\n"
        "        return 0;\n"
        "    }\n"
        "    if (g_chan_send_now(ch, src)) {\n"
        "        return 1;\n"
        "    }\n"
        "    if (g_cos[g_current].canceled) {\n"
        "        return 0;\n"
        "    }\n"
        "    g_cos[g_current].nwait = 0;\n"
        "    g_register(h, (void*)(uintptr_t)src, 1);\n"
        "    g_park(G_WAIT_CHAN);\n"
        "    return 2;\n"
        "}\n"
        "\n"
        "G_RT int g_send_resume(struct g_co* co) {\n"
        "    return g_chan_resume(co);\n"
        "}\n"
        "\n"
        "/* close: 1 closed, 0 it was closed already. Every parked receiver and\n"
        " * sender of the channel wakes to None or false; a buffered value stays\n"
        " * for the receivers to drain. */\n"
        "G_RT int g_close(int64_t h) {\n"
        "    struct g_chan* ch = g_chan_at(h);\n"
        "    if (ch->closed) {\n"
        "        return 0;\n"
        "    }\n"
        "    ch->closed = 1;\n"
        "    for (int32_t n = g_q_pop(&ch->recvq, &ch->recvq_tail); n != 0;\n"
        "         n = g_q_pop(&ch->recvq, &ch->recvq_tail)) {\n"
        "        g_fire(n, -2);\n"
        "    }\n"
        "    for (int32_t n = g_q_pop(&ch->sendq, &ch->sendq_tail); n != 0;\n"
        "         n = g_q_pop(&ch->sendq, &ch->sendq_tail)) {\n"
        "        g_fire(n, -2);\n"
        "    }\n"
        "    return 1;\n"
        "}\n"
        "\n"
        "/* select: the cases tried in source order, each registered when it is not\n"
        " * ready; a closed channel makes none ready. Then a park on every case's\n"
        " * channel, and the resume says which fired, or -1 to try again after a\n"
        " * close. Decision: cancellation does not wake a select, which has no\n"
        " * None to return; one nothing completes is reported as asleep. */\n"
        "G_RT void g_sel_begin(void) {\n"
        "    g_cos[g_current].nwait = 0;\n"
        "}\n"
        "\n"
        "G_RT int g_sel_recv(int64_t h, void* dst) {\n"
        "    struct g_chan* ch = g_chan_at(h);\n"
        "    if (g_chan_recv_now(ch, dst)) {\n"
        "        return 1;\n"
        "    }\n"
        "    g_register(h, dst, 0);\n"
        "    return 0;\n"
        "}\n"
        "\n"
        "G_RT int g_sel_send(int64_t h, const void* src) {\n"
        "    struct g_chan* ch = g_chan_at(h);\n"
        "    if (!ch->closed && g_chan_send_now(ch, src)) {\n"
        "        return 1;\n"
        "    }\n"
        "    g_register(h, (void*)(uintptr_t)src, 1);\n"
        "    return 0;\n"
        "}\n"
        "\n"
        "G_RT void g_sel_park(void) {\n"
        "    g_park(G_WAIT_SELECT);\n"
        "}\n"
        "\n"
        "G_RT int64_t g_sel_resume(struct g_co* co) {\n"
        "    int32_t f = co->fired;\n"
        "    g_unlink((int32_t)(co - g_cos));\n"
        "    co->fired = -1;\n"
        "    return f >= 0 ? f : -1;\n"
        "}\n"
        "\n");
}

/* Tasks: await and the drop. */
static void rt_tasks(struct emitter* em) {
    dput(
        em,
        "/* await: 1 Some with size bytes of the result copied to dst, 0 None (a\n"
        " * stale handle, or canceled where it would wait), 2 parked. The result\n"
        " * is the first field of every frame, at the union's start. */\n"
        "G_RT int g_await(int64_t h, void* dst, int64_t size) {\n"
        "    int32_t i = g_task_slot(h);\n"
        "    if (i == 0) {\n"
        "        return 0;\n"
        "    }\n"
        "    struct g_co* t = &g_cos[i];\n"
        "    if (t->status == G_DONE) {\n"
        "        if (size != 0) {\n"
        "            memcpy(dst, &t->u, (size_t)size);\n"
        "        }\n"
        "        g_co_release(i);\n"
        "        return 1;\n"
        "    }\n"
        "    struct g_co* me = &g_cos[g_current];\n"
        "    if (me->canceled) {\n"
        "        return 0;\n"
        "    }\n"
        "    t->awaiter = g_current;\n"
        "    me->task = h;\n"
        "    me->status = G_WAIT_TASK;\n"
        "    return 2;\n"
        "}\n"
        "\n"
        "G_RT int g_await_resume(struct g_co* co, void* dst, int64_t size) {\n"
        "    int32_t i = g_task_slot(co->task);\n"
        "    if (i != 0 && g_cos[i].status == G_DONE) {\n"
        "        if (size != 0) {\n"
        "            memcpy(dst, &g_cos[i].u, (size_t)size);\n"
        "        }\n"
        "        g_co_release(i);\n"
        "        return 1;\n"
        "    }\n"
        "    if (i != 0) {\n"
        "        g_cos[i].awaiter = 0; /* canceled while waiting */\n"
        "    }\n"
        "    return 0;\n"
        "}\n"
        "\n"
        "/* A task dropped at its binding's exit (lang.md 4, \"Structured\"): a\n"
        " * finished coroutine's frame is freed; a running one is canceled, and\n"
        " * woken if it waits, to find None or false; the frame goes when it ends.\n"
        " * A handle to a freed slot is nothing. */\n"
        "G_RT void g_task_drop(int64_t h) {\n"
        "    int32_t i = g_task_slot(h);\n"
        "    if (i == 0) {\n"
        "        return;\n"
        "    }\n"
        "    struct g_co* t = &g_cos[i];\n"
        "    if (t->status == G_DONE) {\n"
        "        g_co_release(i);\n"
        "        return;\n"
        "    }\n"
        "    if (t->dropped) {\n"
        "        return;\n"
        "    }\n"
        "    t->dropped = 1;\n"
        "    t->canceled = 1;\n"
        "    if (t->status == G_WAIT_CHAN || t->status == G_WAIT_TASK) {\n"
        "        g_wake(i);\n"
        "    }\n"
        "}\n"
        "\n");
}

/* The deadlock report and the scheduler loop, with the dispatch. */
static void rt_sched(struct emitter* em) {
    char rn[CX_MAX];
    dput(
        em,
        "static void g_put_u64(uint64_t v) {\n"
        "    char     buf[20];\n"
        "    uint64_t i = sizeof buf;\n"
        "    do {\n"
        "        buf[--i] = (char)('0' + v % 10);\n"
        "        v /= 10;\n"
        "    } while (v != 0);\n"
        "    g_write(buf + i, (int64_t)(sizeof buf - i));\n"
        "}\n"
        "\n"
        "static void g_put_s(const char* s) {\n"
        "    int64_t n = 0;\n"
        "    while (s[n] != 0) {\n"
        "        n++;\n"
        "    }\n"
        "    g_write(s, n);\n"
        "}\n"
        "\n"
        "/* Every coroutine is asleep and none waits on an event: the program is\n"
        " * deadlocked. One line per sleeper and what it waits on, then exit 2. */\n"
        "static void g_deadlock(void) {\n"
        "    g_put_s(\"fatal: every coroutine is asleep\\n\");\n"
        "    for (uint32_t i = 1; i <= g_co_count; i++) {\n"
        "        struct g_co* co = &g_cos[i];\n"
        "        if (co->status != G_WAIT_CHAN && co->status != G_WAIT_SELECT\n"
        "            && co->status != G_WAIT_TASK) {\n"
        "            continue;\n"
        "        }\n"
        "        g_put_s(\"  \");\n"
        "        g_put_s(g_co_names[co->fn]);\n"
        "        if (co->status == G_WAIT_TASK) {\n"
        "            int32_t t = g_task_slot(co->task);\n"
        "            g_put_s(\": await of \");\n"
        "            g_put_s(t != 0 ? g_co_names[g_cos[t].fn] : \"a task\");\n"
        "        } else if (co->status == G_WAIT_SELECT) {\n"
        "            g_put_s(\": select on channel\");\n"
        "            for (uint32_t k = 0; k < co->nwait; k++) {\n"
        "                g_put_s(k == 0 ? \" \" : \", \");\n"
        "                g_put_u64((uint64_t)co->w[k].ch);\n"
        "            }\n"
        "        } else {\n"
        "            g_put_s(co->w[0].is_send ? \": send on channel \" : \": recv on channel \");\n"
        "            g_put_u64((uint64_t)co->w[0].ch);\n"
        "        }\n"
        "        g_put_s(\"\\n\");\n"
        "    }\n"
        "    (void)hcall(SYS_OP_EXIT, 2, 0, 0, 0, 0, 0);\n"
        "    for (;;) {\n"
        "        __asm__ volatile(\"wfi\");\n"
        "    }\n"
        "}\n"
        "\n"
        "/* The scheduler (lang.md 4): the run queue in order, each coroutine by\n"
        " * its tag; a return with the status still running is its end. When\n"
        " * nothing is ready, one WAIT if a coroutine waits on an event (none can\n"
        " * in A6), else the deadlock report. main's return ends the cell. */\n"
        "static void g_sched(int32_t main_co) {\n"
        "    for (;;) {\n"
        "        while (g_runq != 0) {\n"
        "            int32_t i = g_runq;\n"
        "            g_runq = g_cos[i].next;\n"
        "            if (g_runq == 0) {\n"
        "                g_runq_tail = 0;\n"
        "            }\n"
        "            struct g_co* co = &g_cos[i];\n"
        "            co->status = G_RUNNING;\n"
        "            g_current = i;\n"
        "            switch (co->fn) {\n");
    for (uint32_t k = 1; k <= em->co_count; k++) {
        root_name(em, em->co_roots[k], rn);
        dfmt(em, "            case %u: co_%s(co); break;\n", k, rn);
    }
    dput(
        em,
        "            default: G_FAIL(\"coroutines: no such coroutine\\n\");\n"
        "            }\n"
        "            g_current = 0;\n"
        "            if (co->status != G_RUNNING) {\n"
        "                continue; /* parked */\n"
        "            }\n"
        "            if (i == main_co) {\n"
        "                return; /* main ended: the cell exits 0 */\n"
        "            }\n"
        "            if (co->awaiter != 0) {\n"
        "                g_wake(co->awaiter);\n"
        "            }\n"
        "            if (co->dropped) {\n"
        "                g_co_release(i);\n"
        "            } else {\n"
        "                co->status = G_DONE;\n"
        "            }\n"
        "        }\n"
        "        if (g_event_waiters != 0) {\n"
        "            (void)cell_wait(); /* A7: each event to the coroutine waiting on it */\n"
        "            continue;\n"
        "        }\n"
        "        g_deadlock();\n"
        "    }\n"
        "}\n");
}

void emit_runtime(struct emitter* em) {
    rt_tables(em);
    rt_frames(em);
    rt_queues(em);
    rt_channels(em);
    rt_tasks(em);
    rt_sched(em);
}
