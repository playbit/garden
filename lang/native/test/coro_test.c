/* lang/native/test/coro_test.c: the native scheduler (lang/native/coro.c) on
 * the host, under ASan and UBSan, with its own assertions. A seed makes a
 * program of tasks that share channels, and a model of Bedrock with another
 * cell behind it. What the program sees becomes one line: how it ended and
 * a digest, or with a third argument all of it.
 *
 *   corotest [FIRST [COUNT [-v]]]
 *
 * Without arguments it runs 0 to 200 and compares them with EXPECTED. A change
 * that should keep what programs see keeps every line. To find the program
 * that differs build this with the scheduler from before the change too
 * (-DCORO='"path"') and compare the two outputs. check_pending needs the
 * table of pending sends that waits in lists came with, so take its CHECK out
 * for a scheduler that is older. */
#include "cell/cell.h"

#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>

static struct sys_ring the_ring;
#undef SYS_RING_IPA
#define SYS_RING_IPA ((uintptr_t)&the_ring)
#ifndef CORO
    #define CORO "lang/native/coro.c"
#endif
#include CORO

/* With -asan-stack=0 there is nothing to do here. ASan's own warns about the
 * stack of a task, which it does not know. */
void __asan_handle_no_return(void);
void __asan_handle_no_return(void) {}

/* ---- What a run prints -------------------------------------------------- */

static uint64_t seed;
static bool     quiet, verbose;
/* Of the programs that run without arguments. The scheduler that searched
 * all tasks and channels gives the same, but for two mistakes: a note of room
 * woke a send whose closed channel's slot was in use again, and closing a
 * channel ended a send that Bedrock still held. Change this with what programs
 * see. */
static const uint64_t EXPECTED = 0xf11ad64518005bb9;
static uint64_t*      together; /* the digests so far, shared with the children */
static uint64_t       digest = 1469598103934665603u;
static uint32_t       lines;

__attribute__((format(printf, 1, 2))) static void say(const char* format, ...) {
    char    line[256];
    va_list args;
    va_start(args, format);
    int n = vsnprintf(line, sizeof line, format, args);
    va_end(args);
    for (int i = 0; i < n; ++i)
        digest = (digest ^ (uint8_t)line[i]) * 1099511628211u;
    ++lines;
    if (verbose)
        puts(line);
}

static _Noreturn void finish(const char* why) {
    say("%s", why);
    *together = (*together ^ digest) * 1099511628211u;
    if (!quiet)
        printf(
            "%llu: %s, %u lines, %016llx\n",
            (unsigned long long)seed,
            why,
            lines,
            (unsigned long long)digest);
    fflush(stdout);
    _Exit(0);
}

static _Noreturn void wrong(const char* what, int line) {
    printf("%llu: coro_test:%d: %s\n", (unsigned long long)seed, line, what);
    fflush(stdout);
    abort();
}
#define CHECK(ok) ((ok) ? (void)0 : wrong(#ok, __LINE__))

struct random {
    uint64_t state;
};
static uint32_t below(struct random* r, uint32_t n) {
    r->state = r->state * 6364136223846793005u + 1442695040888963407u;
    return (uint32_t)((r->state >> 33) % n);
}
static struct random program, outside;

/* ---- A model of Bedrock's Channels (docs/mailbox.md) ---------------------- */

enum { PIPES = 4000, HANDLES = 4000, OWED = 40000, QUEUE = 16 };
enum { WORD, RECORD, READERS, WRITERS }; /* what a pipe's messages are */

struct message {
    uint64_t word, seq, handle; /* seq while a send of ours pends */
    uint32_t size;
    uint32_t tx, rx; /* the pipes of an end that it carries */
};
/* One direction of a Channel. */
struct pipe {
    uint32_t       kind, depth, count;
    struct message queue[QUEUE];
    uint32_t       senders, receivers; /* all, here, outside and in messages */
    bool           sends, receives;    /* the other cell does */
    bool           ready;              /* it waits for a message */
    bool           sole;               /* a port: no reader but one, here */
    uint32_t       credit;
    uint64_t       pull;
};
static struct pipe pipes[PIPES];
static uint32_t    pipe_count;

static struct {
    uint64_t generation;
    uint32_t tx, rx; /* pipes */
    bool     used, room;
    bool     cell, ended, taken;
} handles[HANDLES];
static uint32_t handle_high;
/* As in bedrock/cap.c: the index freed last is the next one used, and a
 * table has one generation for all of them. */
static uint32_t freed[HANDLES], freed_count;
static uint64_t generation;

static struct owed {
    uint32_t kind;
    uint64_t endpoint, word;
} owed[OWED];
static uint32_t         owed_first, owed_last;
static struct sys_event cq[SYS_CQ_ENTRIES];
static uint32_t         cq_head, cq_tail;
static uint64_t         sequence;
static uint32_t         pending_limit;
static bool             cell_wide;
static int64_t          now = 1000;
static uint64_t         next_word;

static uint32_t at(uint64_t h) {
    uint32_t i = (uint32_t)SYS_HANDLE_INDEX(h);
    return i && i <= handle_high && handles[i].used && SYS_HANDLE(handles[i].generation, i) == h
             ? i
             : 0;
}

static uint64_t enter(uint32_t tx, uint32_t rx) {
    uint32_t i = freed_count ? freed[--freed_count] : ++handle_high;
    CHECK(i < HANDLES && !handles[i].used);
    memset(&handles[i], 0, sizeof handles[i]);
    handles[i].generation = ++generation;
    handles[i].used = true;
    handles[i].tx = tx;
    handles[i].rx = rx;
    pipes[tx].senders += tx != 0;
    pipes[rx].receivers += rx != 0;
    return SYS_HANDLE(generation, i);
}

static uint32_t new_pipe(uint32_t kind, uint32_t depth) {
    CHECK(pipe_count + 1 < PIPES);
    struct pipe* p = &pipes[++pipe_count];
    p->kind = kind;
    p->depth = depth;
    return pipe_count;
}

static void owe(uint32_t kind, uint64_t endpoint, uint64_t word) {
    CHECK(owed_last < OWED);
    owed[owed_last++] = (struct owed){ kind, endpoint, word };
}

/* The pending slots in use. A wait for room takes none. */
static uint32_t slots(void) {
    uint32_t n = 0;
    for (uint32_t i = 1; i <= pipe_count; ++i)
        for (uint32_t k = 0; k < pipes[i].count; ++k)
            n += pipes[i].queue[k].seq != 0;
    for (uint32_t i = owed_first; i < owed_last; ++i)
        n += owed[i].kind == SYS_EVENT_TAKEN || owed[i].kind == SYS_EVENT_CLOSED;
    return n;
}

static bool room_owed(uint64_t h) {
    for (uint32_t i = owed_first; i < owed_last; ++i)
        if (owed[i].kind == SYS_EVENT_ROOM && owed[i].endpoint == h)
            return true;
    return false;
}

static void tell_room(uint32_t pipe) {
    for (uint32_t i = 1; i <= handle_high; ++i)
        if (handles[i].used && handles[i].room && handles[i].tx == pipe) {
            handles[i].room = false;
            owe(SYS_EVENT_ROOM, SYS_HANDLE(handles[i].generation, i), 0);
        }
}

static void let_go(uint32_t tx, uint32_t rx);

static void discard(struct pipe* p) {
    while (p->count) {
        struct message m = p->queue[--p->count];
        if (m.seq)
            owe(SYS_EVENT_CLOSED, at(m.handle) ? m.handle : 0, m.seq);
        let_go(m.tx, m.rx);
    }
}

static void let_go(uint32_t tx, uint32_t rx) {
    if (tx) {
        CHECK(pipes[tx].senders);
        --pipes[tx].senders;
    }
    if (rx) {
        CHECK(pipes[rx].receivers);
        if (!--pipes[rx].receivers) {
            discard(&pipes[rx]);
            tell_room(rx);
        }
    }
}

static struct message take(struct pipe* p) {
    struct message m = p->queue[0];
    memmove(p->queue, p->queue + 1, --p->count * sizeof m);
    /* A send is done when its message is in the buffer, or taken if there
     * is none. */
    struct message* in = p->depth ? &p->queue[p->depth - 1] : &m;
    if ((!p->depth || p->count >= p->depth) && in->seq) {
        owe(SYS_EVENT_TAKEN, at(in->handle) ? in->handle : 0, in->seq);
        in->seq = 0;
    }
    if (p->count == QUEUE - 1 || p->count < p->depth)
        tell_room((uint32_t)(p - pipes));
    return m;
}

static struct sys_event* post(uint32_t kind, uint64_t endpoint) {
    struct sys_event* e = &cq[cq_head++ % SYS_CQ_ENTRIES];
    memset(e, 0, sizeof *e);
    e->kind = kind;
    e->endpoint = endpoint;
    return e;
}

static void post_message(struct pipe* p, uint64_t endpoint) {
    struct message    m = take(p);
    struct sys_event* e = post(SYS_EVENT_MESSAGE, endpoint);
    e->size = m.size;
    memcpy(e->payload, &m.word, 8);
    if (m.size == 16)
        memcpy(e->payload + 8, &m.word, 8);
    if (m.tx || m.rx) {
        e->ncaps = 1;
        e->caps[0] = enter(m.tx, m.rx);
        let_go(m.tx, m.rx);
    }
}

/* Puts on the completion queue what there is room for. */
static uint32_t run_delivery(struct pipe* polled, uint64_t handle, uint32_t polls) {
    uint32_t got = 0;
    while (cq_head - cq_tail < SYS_CQ_ENTRIES) {
        if (owed_first == owed_last && cell_wide && slots() < pending_limit) {
            cell_wide = false;
            owe(SYS_EVENT_ROOM, 0, 0);
        }
        if (owed_first < owed_last) {
            struct owed       o = owed[owed_first++];
            struct sys_event* e = post(o.kind, o.endpoint);
            e->size = o.kind == SYS_EVENT_ENDED ? sizeof(struct sys_ended)
                    : o.kind == SYS_EVENT_RETURNED
                        ? 0
                        : 8;
            memcpy(e->payload, &o.word, sizeof o.word);
            continue;
        }
        struct pipe* from = NULL;
        for (uint32_t i = 1; i <= pipe_count && !from; ++i) {
            struct pipe* p = &pipes[i];
            if (p->credit && !p->count)
                tell_room(i); /* a reader waits */
            if (p->credit && p->count)
                from = p;
            else if (p->credit && !p->senders) {
                p->credit = 0;
                post(SYS_EVENT_CLOSED, p->pull)->size = 8;
                from = p;
                break;
            }
        }
        if (from && from->count && from->credit) {
            --from->credit;
            post_message(from, from->pull);
        } else if (!from && polls && polled->count) {
            --polls;
            ++got;
            post_message(polled, handle);
        } else if (!from && owed_first == owed_last)
            break;
    }
    return got;
}

static int64_t op_send(
    uint64_t h, uint64_t word, uint32_t size, uint32_t tx, uint32_t rx, uint32_t flags) {
    uint32_t i = at(h);
    CHECK(i && handles[i].tx);
    struct pipe* p = &pipes[handles[i].tx];
    if (!p->receivers)
        return SYS_E_CLOSED;
    bool room = p->count < p->depth || (!p->count && (p->credit || p->ready));
    bool full = p->count == QUEUE, limit = slots() >= pending_limit;
    if (!room && (flags & SYS_MSG_NOW || full || limit)) {
        if (!(flags & SYS_MSG_ROOM))
            return SYS_E_FULL;
        if (!(flags & SYS_MSG_NOW) && !full)
            cell_wide = true;
        if (!room_owed(h))
            handles[i].room = true;
        return SYS_E_AGAIN;
    }
    struct message m = { .word = word, .size = size, .tx = tx, .rx = rx };
    if (!room) {
        m.seq = ++sequence;
        m.handle = h;
    }
    p->queue[p->count++] = m;
    pipes[tx].senders += tx != 0;
    pipes[rx].receivers += rx != 0;
    if (p->ready) {
        p->ready = false;
        struct message got = take(p);
        say("  peer takes %llu from %td", (unsigned long long)got.word, p - pipes);
        pipes[got.tx].sends |= got.tx != 0;
        pipes[got.rx].receives |= got.rx != 0;
    }
    run_delivery(NULL, 0, 0);
    return (int64_t)m.seq;
}

static int64_t op_recv(uint64_t h, uint64_t n, uint32_t flags, bool sent) {
    uint32_t i = at(h);
    CHECK(i && handles[i].rx);
    struct pipe* p = &pipes[handles[i].rx];
    if (flags == SYS_RECV_CANCEL) {
        if (p->pull != h)
            return 0;
        uint32_t gone = p->credit < n ? p->credit : (uint32_t)n;
        p->credit -= gone;
        return gone;
    }
    if (flags == SYS_RECV_IDENTIFY)
        return !p->count && !p->senders ? SYS_E_CLOSED : (int64_t)handles[i].rx << 1 | p->sole;
    if (flags == SYS_RECV_NOW) {
        uint32_t got = run_delivery(p, h, (uint32_t)n);
        return got                      ? (int64_t)got
             : !p->count && !p->senders ? SYS_E_CLOSED
             : p->credit && p->pull != h
                 ? SYS_E_BUSY
                 : 0;
    }
    if (flags == SYS_RECV_IF_SENT && !sent)
        return 0;
    if (p->credit && p->pull != h)
        return SYS_E_BUSY;
    bool closed = !p->count && !p->senders;
    p->credit += (uint32_t)n;
    CHECK(p->credit <= (p->sole ? SYS_CQ_ENTRIES : 1));
    p->pull = h;
    run_delivery(NULL, 0, 0);
    return closed ? SYS_E_CLOSED : (int64_t)p->credit;
}

/* The other cell does one thing, perhaps. */
static bool step(void) {
    now += below(&outside, 3);
    if (!pipe_count)
        return false;
    uint32_t     i = 1 + below(&outside, pipe_count);
    struct pipe* p = &pipes[i];
    uint32_t     what = below(&outside, 40);
    if (p->receives && what < 20) {
        if (!p->count)
            p->ready = true;
        else {
            struct message m = take(p);
            say("  peer takes %llu from %u", (unsigned long long)m.word, i);
            pipes[m.tx].sends |= m.tx != 0;
            pipes[m.rx].receives |= m.rx != 0;
        }
        if (p->ready)
            tell_room(i);
    } else if (p->sends && what < 36) {
        if (p->count < QUEUE && p->receivers) {
            struct message m = { .word = ++next_word, .size = p->kind == RECORD ? 16 : 8 };
            if (p->kind >= READERS && pipe_count < PIPES / 2) {
                uint32_t made = new_pipe(WORD, below(&outside, 3));
                pipes[made].receivers = pipes[made].senders = 1;
                *(p->kind == READERS ? &m.rx : &m.tx) = made;
                *(p->kind == READERS ? &pipes[made].sends : &pipes[made].receives) = true;
                m.word = 0;
            }
            if (!below(&outside, 12)) /* malformed */
                m.size = 12;
            p->queue[p->count++] = m;
        }
    } else if (p->sends && what == 36) {
        p->sends = false;
        let_go(i, 0);
    } else if (p->receives && what == 37) {
        p->receives = p->ready = false;
        let_go(0, i);
    } else if (what == 38) {
        for (uint32_t k = 1; k <= handle_high; ++k)
            if (handles[k].used && handles[k].cell && !handles[k].ended) {
                handles[k].ended = true;
                owe(SYS_EVENT_ENDED, SYS_HANDLE(handles[k].generation, k), 0);
                break;
            }
    } else if (what == 39) {
        static uint64_t back[SYS_LOANS_MAX + SYS_CQ_ENTRIES];
        uint32_t        n = 0;
        for (uint32_t k = 0; k < loans.count; ++k) {
            bool due = false;
            for (uint32_t j = owed_first; j < owed_last; ++j)
                due |= owed[j].kind == SYS_EVENT_RETURNED && owed[j].endpoint == loans.item[k];
            for (uint32_t j = cq_tail; j != cq_head; ++j)
                due |= cq[j % SYS_CQ_ENTRIES].kind == SYS_EVENT_RETURNED
                    && cq[j % SYS_CQ_ENTRIES].endpoint == loans.item[k];
            if (!due)
                back[n++] = loans.item[k];
        }
        if (n)
            owe(SYS_EVENT_RETURNED, back[below(&outside, n)], 0);
    }
    run_delivery(NULL, 0, 0);
    return true;
}

/* The scheduler knows every send that Bedrock accepted until it reads that
 * one's event. */
static void check_pending(void) {
    uint32_t n = 0;
    for (uint32_t i = 1; i <= pipe_count; ++i)
        for (uint32_t k = 0; k < pipes[i].count; ++k)
            n += pipes[i].queue[k].seq != 0;
    for (uint32_t i = owed_first; i < owed_last; ++i)
        n += owed[i].kind != SYS_EVENT_ROOM && owed[i].word;
    for (uint32_t i = cq_tail; i != cq_head; ++i) {
        const struct sys_event* e = &cq[i % SYS_CQ_ENTRIES];
        uint64_t                word = 0;
        if (e->kind == SYS_EVENT_TAKEN || e->kind == SYS_EVENT_CLOSED)
            memcpy(&word, e->payload, sizeof word);
        n += word != 0;
    }
    CHECK(pending.count == n);
}

static int64_t op_wait(uint64_t until) {
    for (uint32_t i = 0; cq_head == cq_tail; ++i) {
        if (until && now >= (int64_t)until)
            return 0;
        if (i == 20000)
            finish("nothing comes");
        step();
        if (until)
            ++now;
    }
    return cq_head - cq_tail;
}

/* The pipe on which the other cell sends as Bedrock refuses one of our pulls,
 * or 0. Its message comes after the scheduler has read its events and before it
 * looks whether to sleep, which random steps seldom do. */
static uint32_t quick;

static void send_quickly(void) {
    struct pipe* p = &pipes[quick];
    if (!p->credit)
        return;
    p->queue[p->count++] = (struct message){ .word = ++next_word, .size = 16 };
    run_delivery(NULL, 0, 0);
}

static void doorbell(void) {
    check_pending();
    bool refused = false, unsent = false, sent = false;
    while (the_ring.tail != the_ring.head) {
        struct sys_slot* s = &the_ring.slots[the_ring.tail];
        the_ring.tail = (the_ring.tail + 1) % SYS_RING_SLOT_COUNT;
        int64_t r = 0;
        switch (s->op) {
            case SYS_OP_MSG_SEND: {
                uint64_t word = 0;
                if (s->b)
                    memcpy(&word, (const void*)(uintptr_t)s->b, 8);
                const struct sys_attachment* a = (const void*)(uintptr_t)s->d;
                uint32_t                     tx = 0, rx = 0;
                if (s->e) {
                    CHECK(s->e == 1 && a->disposition == SYS_CAP_MOVE && at(a->handle));
                    tx = handles[at(a->handle)].tx;
                    rx = handles[at(a->handle)].rx;
                }
                r = op_send(s->a, word, (uint32_t)s->c, tx, rx, s->flags);
                say("  send %llx %llu: %lld",
                    (unsigned long long)s->a,
                    (unsigned long long)word,
                    (long long)r);
                if (r >= 0 && s->e)
                    CHECK(!cell_cap_drop((int64_t)a->handle));
                sent = !r;
                unsent |= r < 0;
                break;
            }
            case SYS_OP_MSG_RECV:
                r = op_recv(s->a, s->b, s->flags, sent);
                if (s->flags != SYS_RECV_CANCEL)
                    say("  pull %llx flags %u: %lld",
                        (unsigned long long)s->a,
                        s->flags,
                        (long long)r);
                if (s->flags != SYS_RECV_CANCEL && s->flags != SYS_RECV_NOW)
                    refused |= r == SYS_E_BUSY;
                break;
            case SYS_OP_MSG_WITHDRAW:
                for (uint32_t i = 1; i <= pipe_count; ++i)
                    for (uint32_t k = 0; k < pipes[i].count; ++k)
                        if (pipes[i].queue[k].seq == s->a) {
                            struct message m = pipes[i].queue[k];
                            memmove(
                                &pipes[i].queue[k],
                                &pipes[i].queue[k + 1],
                                (--pipes[i].count - k) * sizeof m);
                            let_go(m.tx, m.rx);
                            tell_room(i);
                            r = 1;
                        }
                run_delivery(NULL, 0, 0);
                break;
            case SYS_OP_WAIT:
                r = refused ? SYS_E_INVALID : unsent ? (int64_t)(cq_head - cq_tail) : op_wait(s->a);
                break;
            case SYS_OP_CLOCK:     r = now; break;
            case SYS_OP_CELL_TAKE: {
                uint32_t i = at(s->a);
                r = !i                ? SYS_E_INVALID
                  : !handles[i].ended ? SYS_E_AGAIN
                  : handles[i].taken
                      ? SYS_E_CLOSED
                      : 7 - SYS_EXIT_FAULTED;
                if (i && handles[i].ended)
                    handles[i].taken = true;
                break;
            }
            default: wrong("an op the model lacks", __LINE__);
        }
        s->result = r;
        if (quick && r == SYS_E_BUSY)
            send_quickly();
        if (s->op != SYS_OP_MSG_RECV || s->flags != SYS_RECV_CANCEL)
            if (!below(&outside, 3))
                step();
    }
}

void hcall_push(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    (void)f;
    uint32_t head = the_ring.head, next = (head + 1) % SYS_RING_SLOT_COUNT;
    if (next == the_ring.tail)
        doorbell();
    the_ring.slots[head] = (struct sys_slot){ .op = op, .a = a, .b = b, .c = c, .d = d, .e = e };
    the_ring.head = next;
}
void hcall_flush(void) {
    doorbell();
}
int64_t hcall_flags(
    uint32_t op,
    uint32_t flags,
    uint64_t a,
    uint64_t b,
    uint64_t c,
    uint64_t d,
    uint64_t e,
    uint64_t f) {
    uint32_t slot = the_ring.head;
    hcall_push(op, a, b, c, d, e, f);
    the_ring.slots[slot].flags = flags;
    doorbell();
    return the_ring.slots[slot].result;
}
int64_t hcall(uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    return hcall_flags(op, 0, a, b, c, d, e, f);
}
int64_t cell_msg_send_attached(
    int64_t                      h,
    const void*                  bytes,
    uint64_t                     size,
    const struct sys_attachment* caps,
    uint64_t                     count,
    uint32_t                     flags) {
    return hcall_flags(
        SYS_OP_MSG_SEND,
        flags,
        (uint64_t)h,
        (uintptr_t)bytes,
        size,
        count ? (uintptr_t)caps : 0,
        count,
        0);
}
int64_t cell_cap_clone(int64_t h, uint32_t rights) {
    uint32_t i = at((uint64_t)h);
    CHECK(i);
    say("  clone %llx", (unsigned long long)h);
    return (int64_t)enter(
        rights & SYS_RIGHT_SEND ? handles[i].tx : 0, rights & SYS_RIGHT_RECV ? handles[i].rx : 0);
}
int64_t cell_cap_drop(int64_t h) {
    if (h < 0)
        return 0;
    uint32_t i = at((uint64_t)h);
    CHECK(i);
    say("  drop %llx", (unsigned long long)h);
    handles[i].used = false;
    freed[freed_count++] = i;
    uint32_t kept = owed_first;
    for (uint32_t k = owed_first; k < owed_last; ++k) { /* its ROOM goes with it */
        struct owed o = owed[k];
        if (o.kind != SYS_EVENT_ENDED && o.endpoint == (uint64_t)h) {
            if (o.kind == SYS_EVENT_ROOM)
                continue;
            o.endpoint = 0;
        }
        owed[kept++] = o;
    }
    owed_last = kept;
    for (uint32_t k = 1; k <= pipe_count; ++k)
        if (pipes[k].pull == (uint64_t)h)
            pipes[k].credit = 0;
    let_go(handles[i].tx, handles[i].rx);
    run_delivery(NULL, 0, 0);
    return 0;
}
static uint32_t made_kind;
int64_t cell_channel_create(uint64_t depth, uint32_t rights0, uint32_t rights1, int64_t* other) {
    (void)rights0;
    (void)rights1;
    uint32_t p = new_pipe(made_kind, (uint32_t)depth);
    int64_t  tx = (int64_t)enter(p, 0);
    *other = (int64_t)enter(0, p);
    return tx;
}
const struct sys_event* cell_event_peek(uint32_t k) {
    return k < cq_head - cq_tail ? &cq[(cq_tail + k) % SYS_CQ_ENTRIES] : NULL;
}
const struct sys_event* cell_event_next(void) {
    return cell_event_peek(0);
}
void cell_event_done(void) {
    CHECK(cq_head != cq_tail);
    memset(&cq[cq_tail++ % SYS_CQ_ENTRIES], 0xa5, sizeof cq[0]);
    run_delivery(NULL, 0, 0);
}
int64_t app_monotime(void) {
    return ++now;
}

/* ---- The rest of the runtime ---------------------------------------------- */

void* cell_pool_run(uint32_t pages) {
    return calloc(pages, SYS_PAGE_SIZE);
}
void cell_exit(int64_t code) {
    say("exit %lld", (long long)code);
    finish("deadlock");
}
void cell_write(const void* p, uint64_t n) {
    say("%.*s", (int)n, (const char*)p);
    if (n > 5 && !memcmp(p, "send:", 5))
        wrong((const char*)p, __LINE__);
}
void app_print_uint(uint64_t x) {
    say("%llu", (unsigned long long)x);
}
void    app_print_flush(void) {}
int64_t app_object_drop(int64_t h) {
    return !cell_cap_drop(h);
}
int64_t app_cap_drop(int64_t h) {
    return h < 0 ? app_local_drop(h) : app_object_drop(h);
}
void     cell_stack_offer_free(void) {}
uint64_t app_stack_kept;
void     app_stack_give(uint64_t set) {
    CHECK(!set);
}

/* What the programs here do not use. */
#define ABSENT(type, name, ...)          \
    type name(__VA_ARGS__) {             \
        wrong("calls " #name, __LINE__); \
    }
#pragma clang diagnostic ignored "-Wunused-parameter"
#pragma clang diagnostic ignored "-Wmissing-noreturn"
ABSENT(void, app_assign, const struct layout* a, uint32_t b, void* c, const void* d)
ABSENT(void, app_call_child, uint64_t a, const uint64_t b[8])
ABSENT(
    bool,
    app_check,
    const uint8_t*       a,
    uint32_t             b,
    const uint8_t*       c,
    uint64_t             d,
    uint32_t             e,
    const struct layout* f,
    uint32_t             g)
ABSENT(int64_t, app_check_array, const uint64_t* a, uint32_t b, const uint8_t* c, uint32_t d)
ABSENT(
    bool, app_check_items, const uint8_t* a, uint64_t b, uint32_t c, const uint8_t* d, uint32_t e)
ABSENT(int64_t, app_check_links, const uint8_t* a, const uint8_t* b, uint32_t c, uint32_t d)
ABSENT(
    void*,
    app_fill,
    uint64_t       a,
    const int64_t* b,
    int64_t        c,
    int64_t        d,
    int64_t        e,
    const uint8_t* f,
    uint64_t       g)
ABSENT(uint32_t, app_holder_size, const struct layout* a, uint32_t b)
ABSENT(void, app_own, uint64_t a, const void* b)
ABSENT(
    void*,
    app_place,
    const struct layout* a,
    uint32_t             b,
    uint64_t             c,
    const void*          d,
    const uint8_t*       e,
    uint64_t             f)
ABSENT(void*, app_stack, uint64_t a, const uint8_t* b, uint64_t c)
ABSENT(void*, app_stack_copy, int64_t* a, const void* b, int64_t c, int64_t d, int64_t e)
ABSENT(int, cell_mem_copy, int64_t a, int64_t b, uint8_t* c, int64_t d, uint32_t e)
ABSENT(void, cell_msg_recv, int64_t a, uint64_t b)
ABSENT(
    int64_t,
    cell_msg_send,
    int64_t        a,
    const void*    b,
    uint64_t       c,
    const int64_t* d,
    uint64_t       e,
    uint32_t       f)
ABSENT(void, cell_ready, void)
ABSENT(
    int64_t,
    app_decode,
    const uint8_t*       a,
    uint32_t             b,
    const uint8_t*       c,
    uint64_t             d,
    void*                e,
    uint32_t             f,
    const struct layout* g,
    uint32_t             h)
ABSENT(uint64_t, app_pack, const struct layout* a, uint32_t b, void* c, const void* d)
ABSENT(int64_t, cell_replica_publish, int64_t a, uint64_t b, const uint8_t* c, size_t d)
ABSENT(void, cell_stack_claim, const void* a)
ABSENT(int64_t, cell_start_label, struct sys_cell_spawn* a, const void* b, uint64_t c)
ABSENT(uint64_t, app_extent, const struct layout* a, uint32_t b, const uint8_t* c)
ABSENT(bool, cell_replica_revision, int64_t a)
ABSENT(uint8_t, cell_scrub_call, uint8_t (*a)(void*), void* b)
ABSENT(uint8_t, app_private_scrub, uint8_t (*a)(void*), void* b, uintptr_t c, uintptr_t d)

/* lang/native/context.S, for the host's assembler. */
#define TEXT_(x) #x
#define TEXT(x)  TEXT_(x)
#define NAME(x)  TEXT(__USER_LABEL_PREFIX__) x
__asm__(".text\n.p2align 2\n.globl " NAME("app_switch") "\n" NAME(
    "app_switch") ":\n"
                  "stp x19, x20, [x0, #0]\nstp x21, x22, [x0, #16]\nstp x23, x24, [x0, #32]\n"
                  "stp x25, x26, [x0, #48]\nstp x27, x28, [x0, #64]\nstp x29, x30, [x0, #80]\n"
                  "stp d8, d9, [x0, #96]\nstp d10, d11, [x0, #112]\nstp d12, d13, [x0, #128]\n"
                  "stp d14, d15, [x0, #144]\nmov x2, sp\nmrs x3, fpcr\nstp x2, x3, [x0, #160]\n"
                  "ldp x19, x20, [x1, #0]\nldp x21, x22, [x1, #16]\nldp x23, x24, [x1, #32]\n"
                  "ldp x25, x26, [x1, #48]\nldp x27, x28, [x1, #64]\nldp x29, x30, [x1, #80]\n"
                  "ldp d8, d9, [x1, #96]\nldp d10, d11, [x1, #112]\nldp d12, d13, [x1, #128]\n"
                  "ldp d14, d15, [x1, #144]\nldp x2, x3, [x1, #160]\nmov sp, x2\nret\n"
                  ".globl " NAME("app_coro_begin") "\n" NAME(
                      "app_coro_begin") ":\nmov x0, x20\nblr x19\nb " NAME("app_coro_done") "\n");

/* ---- The program ----------------------------------------------------------- */

enum { CHANNELS = 24, TASKS = 48, CELLS = 4, STACK = 0x10000 };
static struct {
    int64_t  tx, rx; /* 0 once the program has none */
    uint32_t kind;
    bool     wire;
} channel[CHANNELS];
static int64_t  task[TASKS], cell[CELLS];
static uint32_t alive, steps, tasks_made;
static uint32_t local_kind[1 << 16]; /* by the record of a channel within the cell */

static bool open_rx(uint32_t i) {
    return channel[i].rx && channel_of(channel[i].rx, RX);
}
static bool open_tx(uint32_t i) {
    return channel[i].tx && channel_of(channel[i].tx, TX);
}

static void make(uint32_t i) {
    if (channel[i].tx || channel[i].rx)
        return;
    uint32_t how = below(&program, 8);
    channel[i].kind = how == 7 ? WRITERS : how == 6 ? READERS : how >= 4 ? RECORD : WORD;
    channel[i].wire = channel[i].kind == RECORD || below(&program, 2);
    struct ends e;
    if (channel[i].kind == RECORD && below(&program, 2)) {
        uint32_t p = new_pipe(RECORD, 16);
        ++pipes[p].senders;
        pipes[p].sends = pipes[p].sole = true;
        channel[i].rx = import_end(enter(0, p), RX);
        say("port %u", i);
        return;
    }
    if (channel[i].wire) {
        made_kind = channel[i].kind;
        uint32_t depth = below(&program, 4);
        e = app_wire_channel(depth);
        /* Most have an end in the other cell from the start. */
        struct channel* ch = channel_at(index_of(e.tx));
        uint32_t        p = pipe_count, to = below(&program, 5);
        if (to >= 1) {
            bool            tx = to >= 3;
            struct outgoing out = { .n = 1 };
            out.caps[0].handle = (uint64_t)(tx ? ch->tx : ch->rx);
            out.ends[0] = tx ? e.tx : e.rx;
            ++*(tx ? &pipes[p].senders : &pipes[p].receivers);
            *(tx ? &pipes[p].sends : &pipes[p].receives) = true;
            CHECK(
                !cell_cap_drop((int64_t)out.caps[0].handle)); /* Bedrock took it with the message */
            transferred(&out, true);
            *(tx ? &e.tx : &e.rx) = 0;
        }
    } else
        e = app_channel(below(&program, 4));
    local_kind[index_of(e.tx ? e.tx : e.rx)] = channel[i].kind;
    channel[i].tx = e.tx;
    channel[i].rx = e.rx;
    say("channel %u kind %u wire %u: %d %d",
        i,
        channel[i].kind,
        channel[i].wire,
        e.tx != 0,
        e.rx != 0);
}

/* A second reader of the same receiver, as one that comes back in a message. */
static void alias(uint32_t i, uint32_t to) {
    if (channel[to].tx || channel[to].rx || !channel[i].wire || !open_rx(i))
        return;
    int64_t rx = channel_of(channel[i].rx, RX)->rx;
    if (!rx || pipes[handles[at((uint64_t)rx)].rx].sole)
        return;
    channel[to].kind = channel[i].kind;
    channel[to].wire = true;
    channel[to].rx = import_end(
        (uint64_t)cell_cap_clone(rx, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE), RX);
    say("alias %u of %u", to, i);
}

static void drop_end(uint32_t i, bool tx) {
    int64_t* h = tx ? &channel[i].tx : &channel[i].rx;
    int64_t  was = *h;
    if (!was)
        return;
    if (!below(&program, 3) && app_local_clone(was)) {
        say("another share of %s %u", tx ? "tx" : "rx", i);
        return;
    }
    if (below(&program, 2) || !channel_of(was, tx ? TX : RX))
        *h = 0; /* else the program goes on with what may be a closed end */
    say("drop %s %u: %lld", tx ? "tx" : "rx", i, (long long)app_local_drop(was));
}

/* An end that came in a message, where there is a place for it. */
static void keep(int64_t h, uint32_t from) {
    bool tx = from == WRITERS;
    for (uint32_t i = 0; i < CHANNELS; ++i)
        if (!channel[i].tx && !channel[i].rx) {
            *(tx ? &channel[i].tx : &channel[i].rx) = h;
            struct channel* ch = channel_of(h, tx ? TX : RX);
            int64_t         cap = ch ? tx ? ch->tx : ch->rx : 0;
            uint32_t        k = at((uint64_t)cap);
            channel[i].wire = cap;
            channel[i].kind =
                cap ? pipes[tx ? handles[k].tx : handles[k].rx].kind : local_kind[index_of(h)];
            say("keeps an end as %u", i);
            return;
        }
    CHECK(app_cap_drop(h));
}

static void receive_one(uint32_t me, uint32_t i) {
    uint64_t r[2] = { 0 };
    int64_t  ok;
    if (channel[i].kind == WORD)
        ok = app_recv(channel[i].rx, r);
    else if (!open_rx(i))
        return;
    else if (channel[i].kind == RECORD)
        ok = app_recv_record(channel[i].rx, (uint8_t*)r, 16, 0, 0);
    else {
        uint32_t kind = channel[i].kind;
        ok = app_recv_record(channel[i].rx, (uint8_t*)r, 8, kind == READERS ? 2 : 1, 0);
        say("%u receives an end from %u: %lld", me, i, (long long)ok);
        if (ok)
            keep((int64_t)r[0], kind);
        return;
    }
    say("%u receives from %u: %lld %llu %llu",
        me,
        i,
        (long long)ok,
        (unsigned long long)r[0],
        (unsigned long long)r[1]);
}

static void send_one(uint32_t me, uint32_t i) {
    uint64_t word = ++next_word, r[2] = { word, word };
    uint32_t j = below(&program, CHANNELS);
    int64_t  then =
        below(&program, 2) && channel[j].kind == WORD && channel[j].wire ? channel[j].rx : 0;
    int64_t ok;
    if (channel[i].kind == WORD)
        ok = app_send(channel[i].tx, r[0], then);
    else if (channel[i].kind == RECORD && open_tx(i)) {
        if (below(&program, 3))
            ok = app_send_record(channel[i].tx, (const uint8_t*)r, 16, 0, 0, then);
        else {
            ok = app_post_record(channel[i].tx, (const uint8_t*)r, 16, 0, 0);
            then = 0;
        }
    } else if (channel[i].kind >= READERS && open_tx(i)) { /* an end, perhaps its own */
        bool     tx = channel[i].kind == WRITERS;
        uint32_t k = tx && !below(&program, 3) ? i : below(&program, CHANNELS);
        /* Or a reader whose writer is closed, perhaps with a send still pending. */
        for (uint32_t m = 0; !tx && m < CHANNELS && open_tx(k); ++m)
            k = (k + 1) % CHANNELS;
        int64_t* end = tx ? &channel[k].tx : &channel[k].rx;
        if ((k != i && channel[k].kind != WORD) || !(tx ? open_tx(k) : open_rx(k)) || *end == then)
            return;
        int64_t h = channel[i].tx;
        r[0] = (uint64_t)*end;
        *end = 0;
        ok = app_send_record(h, (const uint8_t*)r, 8, tx ? 1 : 2, 0, then);
        say("%u sends an end of %u to %u: %lld", me, k, i, (long long)ok);
        if (then && ok && channel[j].rx == then)
            receive_one(me, j);
        return;
    } else
        return;
    say("%u sends %llu to %u: %lld", me, (unsigned long long)r[0], i, (long long)ok);
    if (then && ok && channel[j].rx == then)
        receive_one(me, j);
}

/* The running task has described its cases in this order. */
static void choose_one(uint32_t me) {
    enum { MOST = 8 };
    struct arm {
        uint32_t what, i;
        int64_t  h;
        uint32_t kind; /* of its channel, which can be another by the end */
    } arm[MOST];
    uint32_t n = 1 + below(&program, MOST);
    bool     fallback = !me || !below(&program, 4);
    for (uint32_t k = 0; k < n; ++k) {
        uint32_t i = below(&program, CHANNELS), what = below(&program, 12);
        arm[k] = (struct arm){ 0, i, 0, channel[i].kind };
        if (what < 4 && channel[i].kind == WORD && channel[i].tx)
            arm[k] = (struct arm){ 1, i, channel[i].tx, WORD };
        else if (what < 9 && open_rx(i))
            arm[k] =
                (struct arm){ channel[i].kind == WORD ? 2 : 3, i, channel[i].rx, channel[i].kind };
        else if (what == 9)
            arm[k].what = 4;
        else if (what == 10 && cell[i % CELLS])
            arm[k] = (struct arm){ 5, i, cell[i % CELLS], 0 };
        else if (what == 11) {
            uint32_t j = below(&program, CHANNELS);
            bool     ends = channel[i].kind >= READERS && open_tx(i) && channel[j].kind == WORD
                         && i != j && (channel[i].kind == READERS ? open_rx(j) : open_tx(j));
            for (uint32_t m = 0; m < k; ++m)
                ends = ends && arm[m].i != j && arm[m].what != 6;
            if (ends) {
                arm[k] = (struct arm){ 6, i, channel[i].tx, 0 };
                arm[k].i = i | j << 8;
            }
        }
    }
    /* An arm that gives an end away leaves no other arm with it. */
    for (uint32_t k = 0; k < n; ++k)
        for (uint32_t m = 0; m < n && arm[k].what == 6; ++m)
            if (m != k && arm[m].h
                && (arm[m].h == channel[arm[k].i >> 8].rx || arm[m].h == channel[arm[k].i >> 8].tx))
                arm[m] = (struct arm){ 0 };
    struct offer offers[FN_PARAMS_MAX];
    app_select_start(n, fallback, offers);
    for (uint32_t k = 0; k < n; ++k) {
        switch (arm[k].what) {
            case 0: app_select_recv(0); break;
            case 1: app_select_send(arm[k].h, ++next_word); break;
            case 2: app_select_recv(arm[k].h); break;
            case 3:
                if (channel[arm[k].i].kind >= READERS)
                    app_select_cap(arm[k].h);
                else
                    app_select_typed(arm[k].h, -1, NULL, 0);
                break;
            case 4: app_select_until(1, now + 1 + below(&program, 200)); break;
            case 5: app_select_cell(arm[k].h); break;
            case 6: {
                uint32_t j = arm[k].i >> 8;
                bool     tx = channel[arm[k].i & 255].kind == WRITERS;
                int64_t* from = tx ? &channel[j].tx : &channel[j].rx;
                int64_t  end = *from;
                *from = 0;
                app_select_end(arm[k].h, end, tx ? 1 : 2);
                break;
            }
        }
    }
    int64_t  c = app_select_wait();
    uint64_t word = 0;
    int64_t  ok = app_select_result(&word);
    if (!c) {
        say("%u chooses none of %u", me, n);
        return;
    }
    struct arm a = arm[c - 1];
    say("%u chooses %lld of %u, kind %u: %lld %llu",
        me,
        (long long)c,
        n,
        a.what,
        (long long)ok,
        a.what == 2 && ok ? (unsigned long long)word : 0);
    if (a.what != 3)
        return;
    uint64_t r[2] = { 0 };
    if (channel_at(index_of(a.h))->size || current->selected) {
        bool ends = a.kind >= READERS;
        ok = app_recv_record(a.h, (uint8_t*)r, ends ? 8 : 16, a.kind == READERS ? 2 : ends, 0);
        say("%u has chosen: %lld %llu", me, (long long)ok, ends ? 0 : (unsigned long long)r[0]);
        if (ends && ok)
            keep((int64_t)r[0], a.kind);
    } else if (ok)
        keep((int64_t)word, a.kind);
}

static uint64_t body(uint64_t me);

static void spawn(void) {
    if (alive >= TASKS / 2 + below(&program, TASKS / 2))
        return;
    uint32_t i = below(&program, TASKS);
    if (task[i])
        return;
    ++alive;
    uint64_t me = ++tasks_made;
    task[i] = app_coro_spawn((uint64_t)(uintptr_t)body, 0, NULL, 0, STACK, me);
    say("task %llu in %u", (unsigned long long)me, i);
}

static void act(uint32_t me) {
    if (++steps > 4000) { /* See what still waits when nothing more is done. */
        if (me)
            return;
        say("main waits for nothing");
        for (uint32_t k = 0; k < CHANNELS; ++k) {
            if (below(&program, 2))
                drop_end(k, true);
            if (below(&program, 2))
                drop_end(k, false);
        }
        struct ends e = app_channel(0);
        uint64_t    word;
        app_recv(e.rx, &word);
    }
    uint32_t i = below(&program, CHANNELS), what = below(&program, 64);
    if (!me) {
        static const uint8_t calm[] = {
            30, 31, 45, 47, 48, 49, 50, 50, 51, 53, 54, 55, 56, 57, 58, 59, 62, 63
        };
        what = calm[below(&program, sizeof calm)];
    }
    if (what < 14) {
        if (channel[i].tx)
            send_one(me, i);
    } else if (what < 28) {
        if (channel[i].rx)
            receive_one(me, i);
    } else if (what < 44)
        choose_one(me);
    else if (what < 47)
        app_yield();
    else if (what < 50)
        spawn();
    else if (what < 52) {
        uint32_t k = below(&program, TASKS);
        int64_t  h = task[k];
        if (h && task_of(h) && task_of(h) != current) {
            task[k] = 0;
            if (task_of(h)->state == DONE)
                say("drops a result");
            say("%u cancels %u: %lld", me, k, (long long)app_local_drop(h));
        }
    } else if (what == 52) {
        uint32_t k = below(&program, TASKS);
        int64_t  h = task[k];
        uint64_t r = 0;
        if (h && task_of(h) && task_of(h) != current && !task_of(h)->awaiter) {
            task[k] = 0;
            int64_t ok = app_await(h, &r, 0);
            say("%u awaits: %lld %llu", me, (long long)ok, (unsigned long long)r);
        }
    } else if (what < 55)
        drop_end(i, below(&program, 2));
    else if (what < 58)
        make(i);
    else if (what == 58)
        alias(i, below(&program, CHANNELS));
    else if (what == 59) {
        if (channel[i].kind == RECORD && open_rx(i))
            say("prefetch %u: %lld",
                i,
                (long long)app_mail_prefetch(channel[i].rx, 1 + below(&program, 4)));
    } else if (what == 60) {
        int64_t* c = &cell[i % CELLS];
        if (!*c) {
            *c = (int64_t)enter(0, 0);
            handles[SYS_HANDLE_INDEX((uint64_t)*c)].cell = true;
        } else if (below(&program, 4)) {
            uint64_t code = 0;
            int64_t  ok = app_wait_cell((uint64_t)*c, &code);
            say("%u waits for a cell: %lld %llu", me, (long long)ok, (unsigned long long)code);
        } else {
            int64_t h = *c;
            *c = 0;
            app_forget_cell((uint64_t)h);
            CHECK(!cell_cap_drop(h));
        }
    } else if (what == 61) {
        if (loans.count < SYS_LOANS_MAX) {
            static uint64_t lent = 1000;
            uint64_t        h = SYS_HANDLE(UINT64_C(9), ++lent);
            loans.item[loans.count++] = h;
            app_wait_loan(h);
            say("%u has its loan back", me);
        }
    } else if (what == 62) {
        app_wait_until(now + below(&program, 300));
        say("%u wakes", me);
    } else if (open_rx(i))
        say("valid %u: %lld", i, (long long)app_mail_valid(channel[i].rx));
}

static uint64_t body(uint64_t me) {
    for (uint32_t n = 1 + below(&program, 60); n && !app_canceled(); --n)
        act((uint32_t)me);
    --alive;
    say("task %llu ends", (unsigned long long)me);
    for (uint32_t i = 0; i < TASKS; ++i)
        if (task[i] && task_of(task[i]) == current && below(&program, 2)) {
            int64_t h = task[i];
            task[i] = 0;
            app_local_drop(h); /* its own handle: it leaves no result */
        }
    return me;
}

static uint64_t send_word(uint64_t tx) {
    return (uint64_t)app_send((int64_t)tx, 7, 0);
}
static uint64_t send_itself(uint64_t tx) {
    return (uint64_t)app_send_record((int64_t)tx, (const uint8_t*)&tx, 8, 1, 0, 0);
}
static int64_t start(uint64_t (*entry)(uint64_t), int64_t tx) {
    return app_coro_spawn((uint64_t)(uintptr_t)entry, 0, NULL, 0, STACK, (uint64_t)tx);
}
static bool sent(int64_t sender) {
    uint64_t ok = 0;
    return app_await(sender, &ok, 0) && ok == 1;
}

/* Programs that random ones seldom come to, all in program 0. */

/* A send that Bedrock has accepted outlives its channel. */
static void outlive(void) {
    made_kind = READERS;
    struct ends carrier = app_wire_channel(1);
    ++pipes[pipe_count].receivers;
    pipes[pipe_count].receives = true;
    /* The writer is dropped and the reader goes to the other cell. */
    made_kind = WORD;
    struct ends e = app_wire_channel(0);
    int64_t     sender = start(send_word, e.tx);
    app_yield();
    CHECK(app_local_drop(e.tx));
    CHECK(app_send_record(carrier.tx, (const uint8_t*)&e.rx, 8, 2, 0, 0) == 1);
    CHECK(task_of(sender)->state == SENDING && sent(sender));
    /* The message is the channel's own writer. Another channel then has the
     * record, and its waits stay as they are when the send ends. */
    made_kind = WRITERS;
    e = app_wire_channel(0);
    CHECK(app_send_record(carrier.tx, (const uint8_t*)&e.rx, 8, 2, 0, 0) == 1);
    sender = start(send_itself, e.tx);
    app_yield();
    CHECK(task_of(sender)->state == SENDING && !channel_of(e.tx, TX));
    struct ends next;
    do
        next = app_channel(0);
    while (index_of(next.tx) != index_of(e.tx));
    int64_t one = start(send_word, next.tx), two = start(send_word, next.tx);
    app_yield();
    CHECK(sent(sender));
    uint64_t word;
    CHECK(app_recv(next.rx, &word) && app_recv(next.rx, &word) && sent(one) && sent(two));
    say("outlived");
}

static uint64_t receive_all(uint64_t rx) {
    uint64_t r[2];
    while (app_recv_record((int64_t)rx, (uint8_t*)r, 16, 0, 0)) {}
    return 0;
}

/* Two tasks take turns at two handles of one receiver. Each time one waits,
 * Bedrock refuses its pull and the other's message comes, so the cell never
 * sleeps. After about as many refusals as the ring has slots, a send still goes
 * out in one doorbell with the pull for its reply. */
static void ride(void) {
    uint32_t shared = new_pipe(RECORD, 1), to = new_pipe(WORD, 1), from = new_pipe(WORD, 1);
    ++pipes[shared].senders;
    ++pipes[to].receivers;
    ++pipes[from].senders;
    int64_t rx = import_end(enter(0, shared), RX), other = import_end(enter(0, shared), RX);
    int64_t tx = import_end(enter(to, 0), TX), reply = import_end(enter(0, from), RX);
    start(receive_all, other);
    app_yield();
    for (uint32_t turns = SYS_RING_SLOT_COUNT / 2 - 4; turns <= SYS_RING_SLOT_COUNT / 2; ++turns) {
        quick = shared;
        for (uint32_t i = 0; i < turns; ++i) { /* two refusals each */
            uint64_t r[2];
            CHECK(app_recv_record(rx, (uint8_t*)r, 16, 0, 0) == 1);
        }
        quick = 0;
        pipes[from].queue[pipes[from].count++] = (struct message){ .word = turns, .size = 8 };
        uint64_t word = 0;
        CHECK(app_send(tx, turns, reply) == 1 && app_recv(reply, &word) == 1 && word == turns);
        (void)take(&pipes[to]);
    }
    say("rode");
}

static _Noreturn void run(void) {
    if (!seed) {
        pending_limit = 128;
        outlive();
        ride();
        finish("written out");
    }
    program.state = seed * 2 + 1;
    outside.state = seed * 6 + 5;
    below(&program, 2);
    below(&outside, 2);
    pending_limit = (uint32_t[]){ 2, 5, 128 }[below(&program, 3)];
    for (uint32_t i = 0; i < CHANNELS / 2; ++i)
        make(i);
    for (uint32_t i = 0; i < 12; ++i)
        spawn();
    for (;;) {
        /* Main never waits for a channel alone, so that the program goes on. */
        uint32_t what = below(&program, 12);
        if (what < 4)
            app_wait_until(now + below(&program, 60));
        else if (what < 6)
            app_yield();
        else
            act(0);
    }
}

int main(int argc, char** argv) {
    uint64_t first = argc > 1 ? strtoull(argv[1], NULL, 0) : 0;
    uint64_t count = argc > 2 ? strtoull(argv[2], NULL, 0) : argc > 1 ? 1 : 201;
    quiet = argc == 1;
    verbose = argc > 3;
    together = mmap(NULL, sizeof *together, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANON, -1, 0);
    CHECK(together != MAP_FAILED);
    for (seed = first; seed < first + count; ++seed) {
        fflush(stdout);
        pid_t child = fork(); /* the scheduler starts once in a process */
        if (!child)
            run();
        int status = 0;
        if (child < 0 || waitpid(child, &status, 0) != child || status) {
            printf("%llu: status %x\n", (unsigned long long)seed, status);
            return 1;
        }
    }
    if (!quiet)
        return 0;
    bool same = *together == EXPECTED;
    printf(
        "corotest: %llu programs, %016llx: %s\n",
        (unsigned long long)count,
        (unsigned long long)*together,
        same ? "ok" : "not what they saw before, see the head of coro_test.c");
    return !same;
}
