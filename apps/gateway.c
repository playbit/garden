/* apps/gateway: the agent's body in Garden (docs/m6.md 3). It holds a
 * Channel whose peer is the agent port, the System with READ, the Input
 * with WRITE and a Channel to init, all from messages init sends on its
 * boot endpoint, and serves the records that come over the port: a PING
 * is answered with a PONG, INPUT records go to the Input, the binary
 * cache's records (PUSH, START by hash, PIN, UNPIN, BINARIES, COLLECT), the
 * boot space's (STAGE, ACTIVATE, GOOD, ROOTS) and a STOP are asked of
 * init, a HALT asks init to end the run (cell/init.h), a SOURCE is an
 * operation on the source graph, asked of the source cell (cell/source.h),
 * a thread request (THREADS, THREAD_READ, THREAD_SAY, THREAD_SET) is
 * asked of the root's home and its answer relayed ("The threads"), the
 * home's RUN goes to the port unasked as RUN_ASKED and the port's RAN back
 * to the home as RUN_OUTCOME (run_pass, owe_ran; cell/agent.h, AGENT_RUN),
 * the file records (FS_OPEN, FS_WRITE, FS_CLOSE) put a file of the Mac's
 * into sys.fs through a session of the gateway's own ("Files"),
 * anything else is an ERROR; a cell's end comes back unasked as EXITED. A
 * PUSH's binary goes to init in the gateway's transfer object, and so does a
 * SOURCE's text to the source cell; a BINARIES or ROOTS listing comes back
 * in init's object, and a SOURCE's answers in the source cell's, each made
 * once and mapped once per side for the run (cell/init.h, cell/source.h).
 * The gateway takes the port's
 * messages by pull (docs/mailbox.md 4), one credit at a time and only
 * from its main loop, so that while a request waits for init's reply the
 * port's bytes wait in the port's queue, under sv's pause, as they did
 * when the gateway called CELL_START itself. The port is a
 * byte stream, so records are reassembled from the messages they arrive
 * in, and a record too long to hold is skipped after its ERROR. Nothing
 * on the port is trusted: every size is checked. A root's home is a
 * second requester, on a Channel init gives both ends of, served the same
 * records but those it may not send, a record a message ("The home",
 * below).
 *   ./run.sh agent=1 gateway=0 _build/apps/gateway.bin, then
 *   _build/garden ping */
#include "cell/agent.h"
#include "cell/cell.h"
#include "cell/init.h"
#include "cell/scene.h"
#include "cell/source.h"

#define SAY(s) cell_write(s, sizeof s - 1)

static int64_t                         port;    /* the Channel whose peer is the port, from AGENT */
static int64_t                         system_; /* the System, READ, from SYSTEM */
static int64_t                         init;    /* the Channel to init, from INIT */
static int64_t                         boot_cap;
static int64_t                         input; /* the Input with WRITE, from INPUT */
static struct sys_input                records[SYS_INPUT_WRITE_MAX];
static const struct scene_tree_header* tree; /* the tree object, READ, from TREE; NULL for none */
/* INSPECT's buffer: a page of 64 cells, of 256 spaces or of 341
 * capabilities. */
static uint8_t inspect_buf[16384];
static uint8_t tree_copy[SCENE_PICTURE] __attribute__((aligned(8))); /* the tree, not the picture */
/* The shot kept: INSPECT's header and the rows, and the rectangle they
 * are. 32 MiB that most runs never use, and that the host backs only
 * where a SHOT wrote it: nothing touches .bss at the start
 * (cell/cell.ld). */
static uint8_t shot[sizeof(struct sys_inspect_display) + AGENT_SHOT_MAX]
    __attribute__((aligned(8)));
static struct agent_shot kept_shot; /* rect.h is zero when no shot is available */
static uint8_t           buf[sizeof(struct agent_header) + AGENT_RECORD_MAX];
static uint8_t           message[SYS_MSG_MAX]; /* the port's message being fed */
static uint8_t*          transfer;    /* the gateway's object for a PUSH's binary and a SOURCE's */
                                      /* text, WRITE, made at the first */
static int64_t        transfer_mem;   /* its handle */
static int            transfer_sent;  /* its READ clone went with a PUSH */
static const uint8_t* listing;        /* init's object for BINARIES, READ, from the first reply */
static int64_t        source;         /* the Channel to the source cell, from SOURCE; 0 for none */
static uint32_t       source_index;   /* the source cell's, from SOURCE */
static int            source_ended;   /* its EXITED came: the Channel is dropped */
static int source_transfer;           /* the transfer object's READ clone went to the source cell */
static const uint8_t* source_answers; /* the source cell's reply object, READ, from its first */
                                      /* answer */
_Static_assert(AGENT_RECORD_MAX <= INIT_TRANSFER_SIZE, "a PUSH's binary fits the transfer object");
/* The port's messages sv delivered between AGENT's arrival and the pull
 * that counts the gateway there, while it stood (docs/mailbox.md 4): all
 * of them were on the completion queue at once, so the queue's size bounds
 * them. Fed before the first credit. */
static uint8_t  standing[SYS_CQ_ENTRIES * SYS_MSG_MAX];
static uint32_t standing_len;
static int      standing_wanted; /* AGENT came: take what stood behind it */
static int      credit;          /* a pull of one message is out */
static uint64_t have;            /* bytes of the record being assembled */
static uint64_t skip;            /* bytes of a refused payload still to drop */
static uint64_t records_taken;
static uint64_t errors;
/* INSPECT's cost as the gateway pays it, the exit and the return included,
 * for the halt line (docs/m6.md 8, acceptance 6). */
static uint64_t inspect_calls, inspect_min, inspect_max, inspect_sum;

static int64_t ap_setup; /* SEND only, granted on explicit development boots */

/* The home: a root's home's Channel, from a CLIENT naming it, the clone
 * with SEND and the one with RECV; 0 for none, or once it closed. */
static int64_t  home_send, home_recv;
static int64_t  home_send_was, home_recv_was; /* the two handles of a Channel that closed */
static uint32_t home_index;                   /* the home's cell, whose EXITED closes the Channel */
static int      home_credit;                  /* a pull of one message is out */
static int      home_settled; /* what stood on the queue before the Channel was counted is taken */
static int      to_home;      /* the request being served is the home's: send() goes there */
static uint32_t relay_owed;   /* thread requests ended whose answers the home still owes */
/* The home's messages not served yet: those that stood on the completion
 * queue behind the CLIENT before the gateway counted itself there, and
 * the one a pull brought; at most the queue's entries. */
static uint8_t  home_stash[SYS_CQ_ENTRIES][SYS_MSG_MAX];
static uint32_t home_stash_size[SYS_CQ_ENTRIES];
static uint32_t home_stash_first, home_stashed;
static uint8_t  home_msg[SYS_MSG_MAX]; /* the one being served */
/* A record of the home's longer than a message, a SOURCE with a long text
 * (std.gateway, operation): its first message holds the header and what
 * fits, and the messages after it the rest, in order, with nothing of the
 * home's between them. It is assembled here and then served as one, up to
 * a SOURCE's request with HOME_TEXT_MAX bytes of text, the G model's
 * longest put (src/sys/home/llm.g). */
#define HOME_TEXT_MAX (64u << 10)
static uint8_t
    home_long[sizeof(struct agent_header) + sizeof(struct source_request) + HOME_TEXT_MAX];
static uint32_t home_long_have, home_long_want; /* want is 0 while none is being assembled */
/* The answers to the home, a record a message, from home_out_head to
 * home_out_tail, sent as the home takes them; a record that does not fit
 * is dropped and the request's DONE says SYS_E_FULL. Two of the source
 * cell's reply objects, so that one answer of the longest fits. */
#define HOME_OUT_SIZE (2 * SOURCE_REPLY_SIZE)
static uint8_t  home_out[HOME_OUT_SIZE];
static uint32_t home_out_head, home_out_tail;
static int      home_overflow; /* a record of the answer being made was dropped */
/* The events the home is owed (cell/agent.h, AGENT_CELLS_CHANGED): each
 * put into home_out by home_tell once what was sent before is all taken,
 * two of a kind owed being one; and how many were told and folded. */
static int                         home_owes_cells, home_owes_source, home_owes_share;
static struct agent_source_changed home_owed_source;
static uint64_t                    home_told, home_folded;
/* Home's Run (cell/agent.h, AGENT_RUN): the last id given, the id of the
 * run passed to the port whose RAN has not come, 0 for none, and the RAN
 * owed to the home as a RUN_OUTCOME, the latest one, its struct and text. */
static uint32_t run_id;
static uint32_t run_out;
static int      home_owes_ran;
static uint8_t  home_owed_ran[sizeof(struct agent_ran) + AGENT_RAN_TEXT_MAX];
static uint32_t home_owed_ran_size;
_Static_assert(sizeof home_owed_source.where == SOURCE_WORD_SIZE, "a request's word is an event's");
/* A record to the home is one message: its payload at most this. */
#define HOME_RECORD_MAX (SYS_MSG_MAX - (uint32_t)sizeof(struct agent_header))

static void put_u64(uint64_t v) {
    char     out[20];
    uint64_t i = sizeof out;
    do {
        out[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(out + i, sizeof out - i);
}

static void fail(const char* what) {
    SAY("gateway: FAILED: ");
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    cell_write(what, n);
    SAY("\n");
    cell_exit(1);
}

/* Records to the port are staged and go in messages of SYS_MSG_MAX bytes,
 * which sv writes out in order: flush() after every request's reply and
 * every EXITED, so that nothing waits in the stage. The port is a byte
 * stream, so a record may cross messages. */
static uint8_t  stage[65536];
static uint32_t staged;

static void home_drain(void);
static void home_put(uint32_t type, const void* payload, uint32_t size);

static void flush(void) {
    if (to_home) {
        home_drain();
        return;
    }
    uint32_t at = 0;
    while (at < staged) { /* Bound: the stage */
        uint32_t n = staged - at < SYS_MSG_MAX ? staged - at : SYS_MSG_MAX;
        if (cell_msg_send(port, stage + at, n, NULL, 0, 0) != 0) {
            fail(
                "a send to the port: sv's buffer for it is full, the agent asked faster than it "
                "reads");
        }
        at += n;
    }
    staged = 0;
}

static void put(const void* bytes, uint32_t size) {
    const uint8_t* p = bytes;
    while (size != 0) { /* Bound: size shrinks each turn */
        if (staged == sizeof stage) {
            flush();
        }
        uint32_t n = sizeof stage - staged < size ? (uint32_t)sizeof stage - staged : size;
        memcpy(stage + staged, p, n);
        staged += n;
        p += n;
        size -= n;
    }
}

/* A record: its header, then its payload; to the home when its request is
 * being served. */
static void send(uint32_t type, const void* payload, uint32_t size) {
    if (to_home) {
        home_put(type, payload, size);
        return;
    }
    struct agent_header h = { .type = type, .size = size };
    put(&h, sizeof h);
    put(payload, size);
}

static void error(const struct agent_header* request, uint32_t reason) {
    struct agent_error e;
    memset(&e, 0, sizeof e);
    e.request = *request;
    e.reason = reason;
    errors++;
    send(AGENT_ERROR, &e, sizeof e);
}

/* An event the home is owed ("The home"): the cells changed, or the source
 * graph's ref or session where, a request's field, which the source cell
 * took only NUL-terminated with zeros after it. Two of a kind owed are
 * one; two sources that name two are the source with no name. */
static void owe_cells(void) {
    if (home_send != 0) {
        home_folded += (uint64_t)home_owes_cells;
        home_owes_cells = 1;
    }
}

static void owe_source(const char* where) {
    if (home_send == 0) {
        return;
    }
    if (!home_owes_source) {
        memcpy(home_owed_source.where, where, sizeof home_owed_source.where);
    } else {
        home_folded++;
        if (memcmp(home_owed_source.where, where, sizeof home_owed_source.where) != 0) {
            memset(&home_owed_source, 0, sizeof home_owed_source);
        }
    }
    home_owes_source = 1;
}

/* A RAN from the port, its size checked: owed to the home as a RUN_OUTCOME,
 * in place of one owed before. Nothing in it is the gateway's to trust or
 * to check further: the home reads it as an answer of the port's. */
static void owe_ran(const uint8_t* payload, uint32_t size) {
    if (home_send == 0) {
        return;
    }
    home_folded += (uint64_t)home_owes_ran;
    memcpy(home_owed_ran, payload, size);
    home_owed_ran_size = size;
    home_owes_ran = 1;
}

/* INSPECT of what into the buffer, timed: the records' count, or sv's
 * error. which is the cell for CAPS, the index to start from for CELLS
 * and SPACES; from the slot to start from for CAPS, 0 for the rest. */
static int64_t inspect_call(uint64_t what, uint64_t which, uint64_t from) {
    uint64_t t0 = cell_ticks();
    int64_t  n = hcall(
        SYS_OP_INSPECT,
        (uint64_t)system_,
        (uint64_t)inspect_buf,
        sizeof inspect_buf,
        what,
        which,
        from);
    uint64_t t = cell_ticks() - t0;
    if (inspect_calls == 0 || t < inspect_min) {
        inspect_min = t;
    }
    if (t > inspect_max) {
        inspect_max = t;
    }
    inspect_sum += t;
    inspect_calls++;
    return n;
}

/* The cells, the spaces or a cell's capabilities to the port, every one:
 * a page of INSPECT at a time until a page is empty (docs/m6.md 6), a
 * record of size bytes each, then DONE with the count of all, or with
 * sv's error. The next page starts past the last record's index, or its
 * slot for the capabilities: a slot not in use, or a record of the store
 * given back, is passed. cell is the table's for CAPS. */
static void inspect_list(
    uint32_t request, uint64_t what, uint32_t reply, uint64_t size, uint32_t cell) {
    uint64_t start = 0;
    int64_t  total = 0;
    while (start <= UINT32_MAX) { /* Bound: a page starts past the one before */
        int64_t n = what == SYS_INSPECT_CAPS
                      ? inspect_call(what, cell, start)
                      : inspect_call(what, start, 0);
        if (n <= 0) {
            total = n < 0 ? n : total;
            break;
        }
        for (int64_t i = 0; i < n; i++) { /* Bound: the records that fit the buffer */
            send(reply, inspect_buf + (uint64_t)i * size, (uint32_t)size);
        }
        total += n;
        if (what == SYS_INSPECT_CELLS) {
            struct sys_inspect_cell last;
            memcpy(&last, inspect_buf + (uint64_t)(n - 1) * size, sizeof last);
            start = (uint64_t)last.index + 1;
        } else if (what == SYS_INSPECT_CAPS) {
            struct sys_inspect_cap last;
            memcpy(&last, inspect_buf + (uint64_t)(n - 1) * size, sizeof last);
            start = (uint64_t)last.slot + 1;
        } else {
            struct sys_inspect_space last; /* a record given back is passed */
            memcpy(&last, inspect_buf + (uint64_t)(n - 1) * size, sizeof last);
            start = (uint64_t)last.index + 1;
        }
    }
    struct agent_done d = { .type = request, .reserved = 0, .result = total };
    send(AGENT_DONE, &d, sizeof d);
}

/* The compositor's tree (cell/scene.h): a whole snapshot is one whose
 * frame is the same in the header before, in the trailer, and in the
 * header after; three tries, then SYS_E_FULL. The tries are microseconds
 * apart and a write is tens to hundreds, so a write under way outlasts
 * them: the agent asks again (host/macos/cli/port.swift, tree). A frame
 * of zero on every try is a compositor that has not drawn yet, an empty
 * tree, only with the display's width zero too, the header as init
 * cleared it; with a width it is a write under way. */
static void tree_reply(void) {
    struct agent_done d = { .type = AGENT_TREE, .reserved = 0, .result = SYS_E_INVALID };
    if (tree == NULL) {
        send(AGENT_DONE, &d, sizeof d);
        return;
    }
    d.result = SYS_E_FULL;
    struct scene_tree_header* h = (struct scene_tree_header*)tree_copy;
    uint32_t                  unwritten = 0;
    for (uint32_t try = 0; try < 3 && d.result < 0; try++) { /* Bound: three */
        memcpy(h, tree, sizeof *h);
        __asm__ volatile("dmb ish" ::: "memory");
        if (h->frame == 0) {
            unwritten++;
            continue;
        }
        if (h->count > SCENE_TREE_NODES_MAX) {
            continue;
        }
        uint64_t bytes = (uint64_t)h->count * sizeof(struct scene_tree_node);
        memcpy(tree_copy + sizeof *h, (const uint8_t*)tree + sizeof *h, bytes + sizeof(uint64_t));
        __asm__ volatile("dmb ish" ::: "memory");
        uint64_t trailer;
        memcpy(&trailer, tree_copy + sizeof *h + bytes, sizeof trailer);
        if (trailer == h->frame && tree->frame == h->frame) {
            d.result = h->count;
        }
    }
    if (unwritten == 3 && h->w == 0) {
        memset(h, 0, sizeof *h);
        d.result = 0;
    }
    if (d.result >= 0) {
        send(AGENT_TREE_HEADER, h, sizeof *h);
        for (uint32_t i = 0; i < h->count; i++) { /* Bound: the records */
            send(
                AGENT_NODE,
                tree_copy + sizeof *h + (uint64_t)i * sizeof(struct scene_tree_node),
                sizeof(struct scene_tree_node));
        }
    }
    send(AGENT_DONE, &d, sizeof d);
}

static void boot_message(const struct sys_event* e);
static int  home_event(const struct sys_event* e);
static void thread_relay(const struct agent_header* h, const uint8_t* payload);

/* The port's message that came while a request was served: on the credit
 * the main loop gave, while the request was the home's, or on the credit a
 * thread request's relay gave (thread_relay). Held, and fed by the main
 * loop. */
static uint8_t  port_held[SYS_MSG_MAX];
static uint32_t port_held_size;
static int      port_holds;

/* An event that comes while a request waits for init or the source cell
 * and is not that request's: the home's (home_event), or the port's one
 * message, held: a credit is out for it while the request is the home's,
 * and after a thread request's relay, which gives one and may end with it
 * out. 1 when e is one. */
static int aside(const struct sys_event* e) {
    if (home_event(e)) {
        return 1;
    }
    if (port == 0 || e->kind != SYS_EVENT_MESSAGE || e->endpoint != (uint64_t)port) {
        return 0;
    }
    if (port_holds) {
        fail("bug: a second message from the port on one credit");
    }
    memcpy(port_held, e->payload, e->size);
    port_held_size = e->size;
    port_holds = 1;
    credit = 0; /* the pull is spent */
    return 1;
}

/* init's listing object, the first BINARIES reply's capability: kept when it
 * maps whole, else dropped. */
static void adopt_listing(int64_t cap) {
    struct sys_mem_info info;
    const uint8_t*      p = cell_mem_map(cap, &info);
    if (p == NULL || info.size < INIT_TRANSFER_SIZE) {
        SAY("gateway: init's listing object does not map whole, refused\n");
        if (cell_cap_drop(cap) != 0) {
            fail("CAP_DROP");
        }
        return;
    }
    listing = p;
}

/* A request to init (cell/init.h), with the capability when not 0, which
 * moves; then every event until its reply, into *r: EXITED as it comes.
 * Nothing comes from the port meanwhile: the gateway has no credit out
 * there. The reply's result. */
static int64_t ask_init(const struct init_request* q, int64_t cap, struct init_reply* r) {
    if (init == 0) {
        return SYS_E_INVALID; /* no init to ask */
    }
    if (cell_msg_send(init, q, sizeof *q, cap != 0 ? &cap : NULL, cap != 0 ? 1 : 0, 0) < 0) {
        fail("a request to init");
    }
    for (;;) { /* Bound: init answers every request but HALT, which ends the run */
        const struct sys_event* e = cell_event_wait();
        if (aside(e)) {
            cell_event_done();
            continue;
        }
        if (e->kind != SYS_EVENT_MESSAGE) {
            fail("an event that is not a message");
        }
        if (e->endpoint == (uint64_t)init) {
            if (q->kind == INIT_START && e->size > sizeof *r
                && e->size <= sizeof(struct init_start_error) && !e->ncaps)
            {
                memcpy(r, e->payload, sizeof *r);
                if (r->kind != INIT_START || r->result >= 0)
                    fail("unexpected start diagnostic");
                send(AGENT_SOURCE_ERR, e->payload + sizeof *r, e->size - sizeof *r);
                cell_event_done();
                return r->result;
            }
            if (e->size != sizeof *r || e->ncaps > 1) {
                fail("a reply from init that is not cell/init.h's");
            }
            memcpy(r, e->payload, sizeof *r);
            int lists = q->kind == INIT_BINARIES || q->kind == INIT_ROOTS || q->kind == INIT_STAGE;
            if (e->ncaps == 1 && lists && listing == NULL) {
                adopt_listing((int64_t)e->caps[0]);
            } else if (e->ncaps == 1 && cell_cap_drop((int64_t)e->caps[0]) != 0) {
                fail("CAP_DROP");
            }
            cell_event_done();
            return r->result;
        }
        if (e->endpoint == (uint64_t)boot_cap) {
            boot_message(e);
        } else if (port != 0 && e->endpoint == (uint64_t)port) {
            fail("a message from the port while init answers: no credit was given for it");
        } else {
            fail("a message on an endpoint the gateway does not hold");
        }
        cell_event_done();
    }
}

static int64_t ask(uint32_t kind, uint64_t cell, uint64_t incarnation) {
    struct init_request q;
    struct init_reply   r;
    memset(&q, 0, sizeof q);
    q.kind = kind;
    q.cell = cell;
    q.incarnation = incarnation;
    return ask_init(&q, 0, &r);
}

static void done(uint32_t type, int64_t result) {
    struct agent_done d = { .type = type, .reserved = 0, .result = result };
    send(AGENT_DONE, &d, sizeof d);
}

/* The frame presented last on the Display, the rectangle of it r names
 * or all of it, into the shot in one INSPECT, so that every row is of one
 * frame: the rows, or what INSPECT returned. */
static int64_t shot_display(struct agent_rect* r, struct agent_shot* t) {
    t->format = AGENT_SHOT_XRGB8888;
    int64_t n = hcall(
        SYS_OP_INSPECT,
        (uint64_t)system_,
        (uint64_t)shot,
        sizeof t->display,
        SYS_INSPECT_DISPLAY,
        0,
        0);
    memcpy(&t->display, shot, sizeof t->display);
    if (n == 0 && r->x == 0 && r->y == 0 && r->w == 0 && r->h == 0) {
        if (t->display.w > UINT16_MAX || t->display.h > UINT16_MAX) {
            n = SYS_E_FULL;
        }
        r->w = (uint16_t)t->display.w;
        r->h = (uint16_t)t->display.h;
    }
    if (n == 0 && (uint64_t)r->w * r->h > AGENT_SHOT_PIXELS_MAX) {
        return SYS_E_FULL;
    }
    if (n == 0) {
        n = hcall(
            SYS_OP_INSPECT,
            (uint64_t)system_,
            (uint64_t)shot,
            sizeof t->display + (uint64_t)r->w * r->h * 4,
            SYS_INSPECT_DISPLAY,
            r->x | (uint64_t)r->y << 16 | (uint64_t)r->w << 32 | (uint64_t)r->h << 48,
            0);
    }
    memcpy(&t->display, shot, sizeof t->display);
    t->latest = t->display.frame;
    return n;
}

/* The picture the compositor keeps in the tree object (cell/scene.h, "The
 * picture"), the rectangle of it r names or all of it, into the shot:
 * the rows, once the same frame before them and after says they are of
 * one picture; three tries, then SYS_E_BUSY. A rectangle the picture
 * does not hold and the tree's display does, while the tree is at a
 * later frame or being written, is SYS_E_BUSY too: the desktop grew, and
 * its picture is not taken yet. The compositor is another cell, so what
 * its header says is checked before a row is read. */
static int64_t shot_picture(struct agent_rect* r, struct agent_shot* t) {
    const uint8_t*              base = (const uint8_t*)tree;
    const struct scene_picture* p = (const struct scene_picture*)(base + SCENE_PICTURE);
    struct agent_rect           asked = *r;
    for (uint32_t try = 0; try < 3; try++) { /* Bound: three */
        struct scene_picture h;
        memcpy(&h, p, sizeof h);
        __asm__ volatile("dmb ish" ::: "memory");
        if (h.frame == 0) {
            continue;
        }
        if (h.w == 0 || h.h == 0 || h.w > UINT16_MAX || h.h > UINT16_MAX
            || h.pitch < (uint64_t)h.w * 8 || (uint64_t)h.pitch * h.h > SCENE_PICTURE_MAX)
        {
            return SYS_E_INVALID;
        }
        *r = asked;
        if (r->x == 0 && r->y == 0 && r->w == 0 && r->h == 0) {
            r->w = (uint16_t)h.w;
            r->h = (uint16_t)h.h;
        }
        if (r->w == 0 || r->h == 0 || (uint32_t)r->x + r->w > h.w || (uint32_t)r->y + r->h > h.h) {
            const struct scene_tree_header* d = tree;
            uint64_t                        latest = d->frame;
            int grown = (uint32_t)r->x + r->w <= d->w && (uint32_t)r->y + r->h <= d->h;
            return r->w != 0 && r->h != 0 && grown && (latest == 0 || latest > h.frame)
                     ? SYS_E_BUSY
                     : SYS_E_INVALID;
        }
        uint64_t row = (uint64_t)r->w * 8;
        if (row * r->h > AGENT_SHOT_MAX) {
            return SYS_E_FULL;
        }
        uint8_t*       to = shot + sizeof(struct sys_inspect_display);
        const uint8_t* from =
            base + SCENE_PICTURE_ROWS + (uint64_t)r->y * h.pitch + (uint64_t)r->x * 8;
        for (uint32_t k = 0; k < r->h; k++) { /* Bound: the rectangle's rows */
            memcpy(to + k * row, from + (uint64_t)k * h.pitch, row);
        }
        __asm__ volatile("dmb ish" ::: "memory");
        if (p->frame == h.frame) {
            memset(&t->display, 0, sizeof t->display);
            t->display.w = h.w;
            t->display.h = h.h;
            t->display.frame = h.frame;
            t->format = AGENT_SHOT_RGBA16F;
            memcpy(shot, &t->display, sizeof t->display);
            t->latest = ((const struct scene_tree_header*)tree)->frame;
            return r->h;
        }
    }
    return SYS_E_BUSY;
}

/* SHOT: the rectangle of the desktop's picture when the compositor keeps
 * one, else of the frame presented last on the Display, or all of it. A
 * shot that failed leaves none kept. */
static void shot_take(struct agent_rect r) {
    struct agent_shot t;
    memset(&t, 0, sizeof t);
    kept_shot.rect.h = 0;
    const struct scene_picture* p =
        tree != NULL ? (const struct scene_picture*)((const uint8_t*)tree + SCENE_PICTURE) : NULL;
    int64_t n;
    if (p != NULL && p->w != 0) {
        n = shot_picture(&r, &t);
    } else {
        n = shot_display(&r, &t);
        /* The first compositor picture may have started during INSPECT. */
        __asm__ volatile("dmb ish" ::: "memory");
        if (p != NULL && p->w != 0) {
            n = SYS_E_BUSY;
        }
    }
    if (n < 0) {
        done(AGENT_SHOT, n);
        return;
    }
    t.rect = r;
    t.rect.h = (uint16_t)n;
    kept_shot = t;
    send(AGENT_SHOT_TAKEN, &t, sizeof t);
    done(AGENT_SHOT, n);
}

/* ROWS: rows of the shot kept, as one PIXELS. */
static void shot_rows(struct agent_rows r) {
    uint64_t row = (uint64_t)kept_shot.rect.w * (kept_shot.format == AGENT_SHOT_RGBA16F ? 8 : 4);
    if (r.rows == 0 || r.first >= kept_shot.rect.h || r.rows > kept_shot.rect.h - r.first) {
        done(AGENT_ROWS, SYS_E_INVALID);
        return;
    }
    if (r.rows > AGENT_RECORD_MAX / row) {
        done(AGENT_ROWS, SYS_E_FULL);
        return;
    }
    send(
        AGENT_PIXELS,
        shot + sizeof(struct sys_inspect_display) + r.first * row,
        (uint32_t)(r.rows * row));
    done(AGENT_ROWS, r.rows);
}

/* The transfer object, made and mapped at its first use: 0, or the error
 * of a make or a map that failed, after which it is made again at the
 * next use. */
static int64_t transfer_make(void) {
    if (transfer != NULL) {
        return 0;
    }
    int64_t m = cell_mem_create(INIT_TRANSFER_SIZE);
    transfer = m < 0 ? NULL : cell_mem_map(m, NULL);
    if (transfer == NULL) {
        if (m >= 0 && cell_cap_drop(m) != 0) {
            fail("CAP_DROP");
        }
        return m < 0 ? m : SYS_E_FULL;
    }
    transfer_mem = m;
    return 0;
}

/* PUSH: the bytes into the transfer object, made at the first with its
 * READ clone for init; a BINARY with the hash init answers, then DONE. */
static void push(const uint8_t* payload, uint32_t size) {
    int64_t made = transfer_make();
    if (made < 0) {
        done(AGENT_PUSH, made);
        return;
    }
    memcpy(transfer, payload, size);
    int64_t clone = 0;
    if (!transfer_sent) {
        clone = cell_cap_clone(transfer_mem, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
        if (clone < 0) {
            done(AGENT_PUSH, clone);
            return;
        }
        transfer_sent = 1; /* init keeps it, or says why not and refuses the pushes */
    }
    struct init_request q;
    struct init_reply   r;
    memset(&q, 0, sizeof q);
    q.kind = INIT_PUSH;
    q.size = size;
    int64_t result = ask_init(&q, clone, &r);
    if (result >= 0) {
        struct agent_binary m;
        memset(&m, 0, sizeof m);
        memcpy(m.hash, r.hash, sizeof m.hash);
        m.size = size;
        send(AGENT_BINARY, &m, sizeof m);
    }
    done(AGENT_PUSH, result);
}

/* The records of a source answer, bytes of them from the start of the
 * source cell's reply object, onto the port: 1, or 0 for bytes that are
 * not such records, after which nothing more of them goes. Each header is
 * checked and the copy checked is what goes out, so that what the source
 * cell writes into its object meanwhile changes no header; a payload is
 * the cell's bytes, which no one here reads. */
static int relay(uint32_t bytes) {
    if (bytes > SOURCE_REPLY_SIZE || (bytes != 0 && source_answers == NULL)) {
        return 0;
    }
    uint32_t at = 0;
    while (at < bytes) { /* Bound: every turn moves at past a header and its payload */
        struct agent_header h;
        if (bytes - at < sizeof h) {
            return 0;
        }
        memcpy(&h, source_answers + at, sizeof h);
        uint32_t left = bytes - at - (uint32_t)sizeof h;
        int      ok = h.size <= left
                   && (h.type == AGENT_SOURCE_OUT || h.type == AGENT_SOURCE_ERR
                       || (h.type == AGENT_SOURCE_FILE && h.size > sizeof(struct source_file))
                       || (h.type == AGENT_SOURCE_BASE && h.size == 32));
        if (!ok) {
            return 0;
        }
        send(h.type, source_answers + at + sizeof h, h.size);
        at += (uint32_t)sizeof h + h.size;
    }
    return 1;
}

/* The source cell's reply object, the first answer's capability: kept when
 * it maps whole, else dropped, and the answers then refused. */
static void adopt_answers(int64_t cap) {
    struct sys_mem_info info;
    const uint8_t*      p = cell_mem_map(cap, &info);
    if (p == NULL || info.size < SOURCE_REPLY_SIZE) {
        SAY("gateway: the source cell's reply object does not map whole, refused\n");
        if (cell_cap_drop(cap) != 0) {
            fail("CAP_DROP");
        }
        return;
    }
    source_answers = p;
}

/* A send to the source cell that the Channel refused: closed, its cell
 * gone, which the request is answered with, and the Channel dropped, so
 * that every SOURCE after it is answered as with no source cell; any other
 * refusal is a bug of the gateway's. */
static void source_gone(int64_t r) {
    if (r != SYS_E_CLOSED) {
        fail("a send to the source cell");
    }
    if (cell_cap_drop(source) != 0) {
        fail("CAP_DROP");
    }
    source = 0;
    home_owes_share = home_send != 0;
    done(AGENT_SOURCE, r);
}

/* A source operation that ended well and wrote the graph, the home owed an
 * event naming what it wrote: a MERGE's ref, the session of the writes, an
 * OPEN's and an ABORT's. A COMMIT writes the ref its session was opened
 * on, which the request does not name, and ends the session: the event
 * names nothing, which is the whole graph (owe_source), so that a home
 * showing that ref reads it again and not only one showing the session.
 * The reads write nothing. */
static void source_wrote(const struct source_request* q) {
    static const char anywhere[SOURCE_WORD_SIZE];
    switch (q->kind) {
        case SOURCE_MERGE:       owe_source(q->where); return;
        case SOURCE_OPEN:
        case SOURCE_ABORT:
        case SOURCE_PUT:
        case SOURCE_REPLACE_ALL:
        case SOURCE_DELETE:
        case SOURCE_MOVE:
        case SOURCE_PLACE:
        case SOURCE_IMPORT:      owe_source(q->session); return;
        case SOURCE_COMMIT:      owe_source(anywhere); return;
        default:                 return;
    }
}

/* SOURCE: the request to the source cell, its text in the transfer object
 * with the object's READ clone the first time, then its answers to the
 * port as they come: a PART's records and a TAKEN back, until the DONE,
 * whose status ends the request. Every event meanwhile is handled as
 * ask_init handles it. Answers that are not records are said on the
 * console and refused, the rest of them dropped, the PARTs still taken, so
 * that the two stay in step. */
static void source_ask(const struct source_request* q, const uint8_t* text) {
    source_ended = 0;
    if (source == 0 || q->kind == 0 || q->kind > SOURCE_KINDS) {
        done(AGENT_SOURCE, SYS_E_INVALID); /* no source cell, or no operation's kind */
        return;
    }
    int64_t clone = 0;
    if (q->text != 0) {
        int64_t made = transfer_make();
        if (made < 0) {
            done(AGENT_SOURCE, made);
            return;
        }
        memcpy(transfer, text, q->text);
        if (!source_transfer) {
            clone = cell_cap_clone(transfer_mem, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
            if (clone < 0) {
                done(AGENT_SOURCE, clone);
                return;
            }
            source_transfer = 1; /* the source cell keeps it, or refuses every text */
        }
    }
    int64_t sent = cell_msg_send(
        source, q, sizeof *q, clone != 0 ? &clone : NULL, clone != 0 ? 1 : 0, 0);
    if (sent < 0) {
        if (clone != 0 && cell_cap_drop(clone) != 0) { /* a refused send moves no handle */
            fail("CAP_DROP");
        }
        source_gone(sent);
        return;
    }
    int good = 1;
    for (;;) { /* Bound: the source cell answers every request with a DONE */
        const struct sys_event* e = cell_event_wait();
        if (aside(e)) {
            cell_event_done();
            continue;
        }
        if (e->kind != SYS_EVENT_MESSAGE) {
            fail("an event that is not a message");
        }
        if (e->endpoint == (uint64_t)boot_cap) {
            boot_message(e);
            cell_event_done();
            if (source_ended) {
                flush();
                done(AGENT_SOURCE, SYS_E_CLOSED); /* the source cell ended in the request */
                return;
            }
            continue;
        }
        if (e->endpoint != (uint64_t)source) {
            fail(
                e->endpoint == (uint64_t)port
                    ? "a message from the port while the source cell answers: no credit was given "
                      "for it"
                    : "a message on an endpoint the gateway does not hold");
        }
        struct source_reply a;
        if (e->size != sizeof a || e->ncaps > 1) {
            fail("an answer from the source cell that is not cell/source.h's");
        }
        memcpy(&a, e->payload, sizeof a);
        if (e->ncaps == 1 && source_answers == NULL) {
            adopt_answers((int64_t)e->caps[0]);
        } else if (e->ncaps == 1 && cell_cap_drop((int64_t)e->caps[0]) != 0) {
            fail("CAP_DROP");
        }
        cell_event_done();
        if (a.kind != SOURCE_PART && a.kind != SOURCE_DONE) {
            fail("an answer from the source cell of a kind cell/source.h has not");
        }
        if (good && !relay(a.bytes)) {
            SAY("gateway: the source cell's answer is not records of cell/source.h, refused\n");
            good = 0;
        }
        flush();
        if (a.kind == SOURCE_DONE) {
            if (!to_home && good && (a.status == 0 || a.status == 3)) {
                source_wrote(q); /* the port's write: the home is told */
            }
            done(AGENT_SOURCE, good ? a.status : SYS_E_INVALID);
            return;
        }
        struct source_request taken;
        memset(&taken, 0, sizeof taken);
        taken.kind = SOURCE_TAKEN;
        int64_t r = cell_msg_send(source, &taken, sizeof taken, NULL, 0, 0);
        if (r < 0) {
            source_gone(r);
            return;
        }
    }
}

/* BINARIES: init's listing, checked against its object, as records. */
static void binaries(void) {
    struct init_request q;
    struct init_reply   r;
    memset(&q, 0, sizeof q);
    q.kind = INIT_BINARIES;
    int64_t          result = ask_init(&q, 0, &r);
    struct init_list l = { 0, 0 };
    if (result >= 0 && listing != NULL) {
        memcpy(&l, listing, sizeof l);
    }
    uint64_t bytes = sizeof l + (uint64_t)l.binaries * sizeof(struct init_binary)
                   + (uint64_t)l.pins * sizeof(struct init_pin);
    if (result >= 0 && (listing == NULL || l.binaries != result || bytes > INIT_TRANSFER_SIZE)) {
        SAY("gateway: init's listing does not match its reply, refused\n");
        result = SYS_E_INVALID;
    }
    uint64_t at = sizeof l;
    for (uint32_t i = 0; result >= 0 && i < l.binaries; i++) { /* Bound: checked above */
        struct init_binary m;
        memcpy(&m, listing + at, sizeof m);
        at += sizeof m;
        struct agent_binary a = { .size = m.size, .pins = m.pins, .cells = m.cells };
        memcpy(a.hash, m.hash, sizeof a.hash);
        send(AGENT_BINARY, &a, sizeof a);
    }
    for (uint32_t i = 0; result >= 0 && i < l.pins; i++) {
        struct init_pin p;
        memcpy(&p, listing + at, sizeof p);
        at += sizeof p;
        struct agent_pin a;
        memcpy(a.hash, p.hash, sizeof a.hash);
        memcpy(a.name, p.name, sizeof a.name);
        a.name[sizeof a.name - 1] = 0;
        send(AGENT_PINNED, &a, sizeof a);
    }
    done(AGENT_BINARIES, result);
}

/* The slots in init's listing (struct init_roots) as ROOT records: every
 * one, or the trial alone after a STAGE. The result, or SYS_E_INVALID when
 * there is no listing or it does not match the reply. */
static int64_t roots_send(int64_t result, int trial_only) {
    if (result < 0) {
        return result;
    }
    struct init_roots l;
    if (listing == NULL) {
        SAY("gateway: init's listing is missing, refused\n");
        return SYS_E_INVALID;
    }
    memcpy(&l, listing, sizeof l);
    if (l.booted > INIT_ROOTS_TEST || (!trial_only && result != SYS_BOOT_SLOTS)) {
        SAY("gateway: init's roots do not match its reply, refused\n");
        return SYS_E_INVALID;
    }
    for (uint32_t k = trial_only ? SYS_BOOT_SLOT_TRIAL : 0; k < SYS_BOOT_SLOTS; k++) {
        struct agent_root a;
        memset(&a, 0, sizeof a);
        a.slot = k;
        a.booted = l.booted == k;
        memcpy(&a.header, &l.slots[k], sizeof a.header);
        send(AGENT_ROOT, &a, sizeof a);
    }
    return result;
}

/* The boot space's records, their sizes checked by the caller: STAGE with
 * its line's NUL inside its field, ACTIVATE, GOOD, ROOTS; then DONE. */
static void boot_ask(const struct agent_header* h, const uint8_t* payload) {
    struct init_request q;
    struct init_reply   r;
    memset(&q, 0, sizeof q);
    if (h->type == AGENT_STAGE) {
        struct agent_stage a;
        memcpy(&a, payload, sizeof a);
        uint64_t n = 0;
        while (n < sizeof a.line && a.line[n] != 0) { /* Bound: the line */
            n++;
        }
        if (n == sizeof a.line) {
            done(h->type, SYS_E_INVALID);
            return;
        }
        q.kind = INIT_STAGE;
        memcpy(q.hash, a.sv, sizeof q.hash);
        memcpy(q.init_hash, a.init, sizeof q.init_hash);
        memcpy(q.name, a.line, n);
        done(h->type, roots_send(ask_init(&q, 0, &r), 1));
        return;
    }
    q.kind = h->type == AGENT_ACTIVATE ? INIT_ACTIVATE
           : h->type == AGENT_GOOD
               ? INIT_GOOD
               : INIT_ROOTS;
    if (h->type == AGENT_ACTIVATE) {
        memcpy(q.hash, payload, sizeof q.hash);
    }
    int64_t result = ask_init(&q, 0, &r);
    done(h->type, h->type == AGENT_ROOTS ? roots_send(result, 0) : result);
}

/* START, PIN and UNPIN: the payload checked and asked of init, then DONE. */
static void cache_ask(const struct agent_header* h, const uint8_t* payload) {
    struct init_request q;
    struct init_reply   r;
    memset(&q, 0, sizeof q);
    q.kind = h->type == AGENT_START ? INIT_START
           : h->type == AGENT_PIN   ? INIT_PIN
           : h->type == AGENT_RETIRE
               ? INIT_RETIRE
               : INIT_UNPIN;
    uint64_t n = 0;
    if (h->type == AGENT_START) {
        struct agent_start a;
        memcpy(&a, payload, sizeof a);
        while (n < sizeof a.label && a.label[n] != 0) { /* Bound: the label */
            n++;
        }
        q.size = (uint64_t)a.ram_mib << 20; /* its slot's share of RAM, or 0: sv checks it */
        q.flags = a.flags;
        memcpy(q.hash, a.hash, sizeof q.hash);
        memcpy(q.name, a.label, n < sizeof a.label ? n : 0);
        int64_t cell = ask_init(&q, 0, &r);
        if (cell >= 0) {
            struct agent_target target = { .cell = (uint32_t)cell, .incarnation = r.incarnation };
            send(AGENT_STARTED, &target, sizeof target);
            owe_cells(); /* a cell started: the home is told */
        }
        done(h->type, cell);
        return;
    } else if (h->type == AGENT_PIN) {
        struct agent_pin a;
        memcpy(&a, payload, sizeof a);
        while (n < sizeof a.name && a.name[n] != 0) { /* Bound: the name */
            n++;
        }
        memcpy(q.hash, a.hash, sizeof q.hash);
        memcpy(q.name, a.name, n <= INIT_PIN_NAME_MAX ? n : 0);
    } else {
        while (n < h->size && payload[n] != 0) { /* Bound: 1 to INIT_PIN_NAME_MAX, the caller's */
            n++;
        }
        memcpy(q.name, payload, n == h->size ? n : 0); /* a NUL inside: no name */
    }
    done(h->type, ask_init(&q, 0, &r)); /* init refuses an empty name */
}

/* The binary cache's and the boot space's records, their sizes checked: 1
 * when h is one. */
static int cache_record(const struct agent_header* h, const uint8_t* payload) {
    uint32_t want =
        h->type == AGENT_START ? sizeof(struct agent_start)
        : h->type == AGENT_PIN
            ? sizeof(struct agent_pin)
            : 0;
    int ok = 0;
    switch (h->type) {
        case AGENT_PUSH:     ok = h->size != 0; break;
        case AGENT_START:
        case AGENT_PIN:      ok = h->size == want; break;
        case AGENT_RETIRE:   ok = h->size != 0 && h->size < SYS_BOOT_PATH_MAX; break;
        case AGENT_UNPIN:    ok = h->size != 0 && h->size <= INIT_PIN_NAME_MAX; break;
        case AGENT_BINARIES:
        case AGENT_COLLECT:
        case AGENT_GOOD:
        case AGENT_ROOTS:    ok = h->size == 0; break;
        case AGENT_STAGE:    ok = h->size == sizeof(struct agent_stage); break;
        case AGENT_ACTIVATE: ok = h->size == SHA256_SIZE; break;
        default:             return 0;
    }
    if (!ok) {
        error(h, AGENT_E_SIZE);
        return 1;
    }
    records_taken++;
    if (h->type == AGENT_PUSH) {
        push(payload, h->size);
    } else if (h->type == AGENT_BINARIES) {
        binaries();
    } else if (h->type == AGENT_COLLECT) {
        done(AGENT_COLLECT, ask(INIT_COLLECT, 0, 0));
    } else if (h->type >= AGENT_STAGE && h->type <= AGENT_ROOTS) {
        boot_ask(h, payload);
    } else {
        cache_ask(h, payload);
    }
    return 1;
}

/* One whole record. */
/* The home's RUN, its size checked: to the port, unasked, as RUN_ASKED with
 * the next id, and the home answered with the id; with no port, SYS_E_INVALID,
 * and while the run passed before has had no RAN, SYS_E_FULL: one run is
 * out at a time, so that a home that asks without end fills no queue on
 * the Mac. The program and where are the home's, so each is held to a NUL
 * inside its field, which the Mac reads it to. */
static int terminated(const char* field, uint32_t size) {
    for (uint32_t i = 0; i < size; i++) {
        if (field[i] == 0) {
            return 1;
        }
    }
    return 0;
}

static void run_pass(const uint8_t* payload) {
    struct agent_run r;
    memcpy(&r, payload, sizeof r);
    if (port == 0 || r.reserved != 0 || !terminated(r.program, sizeof r.program)
        || !terminated(r.where, sizeof r.where))
    {
        done(AGENT_RUN, SYS_E_INVALID);
        return;
    }
    if (run_out != 0) {
        done(AGENT_RUN, SYS_E_FULL);
        return;
    }
    r.id = ++run_id;
    run_out = r.id;
    int served = to_home; /* RUN_ASKED is the port's, unasked, as EXITED is */
    to_home = 0;
    send(AGENT_RUN_ASKED, &r, sizeof r);
    flush();
    to_home = served;
    done(AGENT_RUN, r.id);
}

/* One endpoint and trust policy per development boot. Only retain the public
 * prefix and provider suffix. Account enrollment occupies the gap between them.
 * A test cell unwraps its own opaque commands after they cross the gateway. */
static uint8_t  ap_profile[SYS_MSG_MAX];
static uint32_t ap_prefix, ap_suffix;

/* The record's optional private tail is a vault slot, an account ID and a
 * selector. Match sys.ap.profile before a raw record can reserve this boot. */
static int valid_ap_enrollment(const uint8_t* p, uint32_t n) {
    if (n == 0)
        return 1;
    if (n < 18 || n > 271 || (p[0] != 1 && p[0] != 2))
        return 0;
    int addressed = 0;
    for (uint32_t i = 17; i < n; i++) {
        if (p[i] <= 32 || p[i] == 127)
            return 0;
        addressed |= p[i] == '@';
    }
    return addressed;
}

/* The gateway reserves the endpoint before the host deposits an account key.
 * Match the DNS and read-origin grammars in std.quic.x509 and std.http3.base. */
static int ap_dns_name(const uint8_t* s, uint32_t n) {
    if (!n || n > 253)
        return 0;
    uint32_t label = 0;
    for (uint32_t i = 0; i < n; i++) {
        uint8_t c = s[i];
        if (c == '.') {
            if (!label || s[i - 1] == '-')
                return 0;
            label = 0;
            continue;
        }
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
              || (c == '-' && label)))
            return 0;
        if (++label > 63)
            return 0;
    }
    return label && s[n - 1] != '-';
}

static int ap_numeric_label(const uint8_t* s, uint32_t n) {
    int hex = n >= 2 && s[0] == '0' && (s[1] == 'x' || s[1] == 'X');
    for (uint32_t i = hex ? 2 : 0; i < n; i++) {
        uint8_t c = s[i];
        if (!(c >= '0' && c <= '9') && !(hex && ((c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))))
            return 0;
    }
    return 1;
}

static int ap_read_base(const uint8_t* s, uint32_t n) {
    if (n < 9 || n > 1024 || memcmp(s, "https://", 8))
        return 0;
    uint32_t p = 8, last_label = p;
    while (p < n && s[p] != ':' && s[p] != '/') {
        if (s[p] == '.')
            last_label = p + 1;
        p++;
    }
    if (!ap_dns_name(s + 8, p - 8) || ap_numeric_label(s + last_label, p - last_label))
        return 0;
    if (p < n && s[p] == ':') {
        uint32_t port = 0;
        for (p++; p < n && s[p] != '/'; p++) {
            if (s[p] < '0' || s[p] > '9' || port > 6553)
                return 0;
            port = port * 10 + s[p] - '0';
        }
        if (!port || port > 65535)
            return 0;
    }
    if (p - 8 > 260)
        return 0;
    while (p < n) {
        uint32_t start = ++p; /* skip the slash */
        while (p < n && s[p] != '/') {
            uint8_t c = s[p++];
            if (c <= 32 || c >= 127 || c == '#' || c == '%' || c == '?' || c == '\\')
                return 0;
        }
        uint32_t len = p - start;
        if ((len == 1 || len == 2) && s[start] == '.' && s[p - 1] == '.')
            return 0;
    }
    return 1;
}

static int64_t provision_ap(const struct agent_header* h, const uint8_t* p) {
    const uint32_t n = h->size;
    const int      select = h->type == AGENT_AP_SELECT;
    if (!ap_setup)
        return SYS_E_RIGHTS;
    if (!n || p[0] == AGENT_AP_OPAQUE) {
        if (select)
            return SYS_E_INVALID;
        return cell_msg_send(ap_setup, n ? p : NULL, n, NULL, 0, 0);
    }
    uint32_t prefix = 0, suffix = 0;
    if (p[0] == 0) {
        prefix = 1;
    } else if (n >= 16 && n <= 3978 && p[0] == 6) {
        uint32_t ca = (uint32_t)p[8] * 256 + p[9];
        prefix = 10 + p[7] + ca;
        uint32_t base = (uint32_t)p[n - 4] * 256 + p[n - 3];
        if (!ca || !p[7] || p[7] > 253 || !(p[5] || p[6]) || !(p[n - 2] || p[n - 1])
            || prefix > n - 6 || base > 1024 || base > n - 6 - prefix)
            return SYS_E_INVALID;
        uint32_t end = n - 4 - base;
        uint32_t read_ca = (uint32_t)p[end - 2] * 256 + p[end - 1];
        if (read_ca > n - prefix - 6 - base || (read_ca && !base) || !ap_dns_name(p + 10, p[7])
            || (base && !ap_read_base(p + end, base)))
            return SYS_E_INVALID;
        suffix = 6 + base + read_ca;
    }
    if (!prefix || suffix > n - prefix)
        return SYS_E_INVALID;
    uint32_t enrollment = n - prefix - suffix;
    if ((select && enrollment) || !valid_ap_enrollment(p + prefix, enrollment))
        return SYS_E_INVALID;
    if (ap_prefix
        && (prefix != ap_prefix || suffix != ap_suffix || memcmp(ap_profile, p, prefix)
            || memcmp(ap_profile + prefix, p + n - suffix, suffix)))
        return AGENT_AP_RESTART;
    int64_t result = cell_msg_send(ap_setup, select ? NULL : p, select ? 0 : n, NULL, 0, 0);
    if (result >= 0 && !ap_prefix) {
        memcpy(ap_profile, p, prefix);
        memcpy(ap_profile + prefix, p + n - suffix, suffix);
        ap_prefix = prefix;
        ap_suffix = suffix;
    }
    return result;
}

/* ---- Files ---------------------------------------------------------------
 *
 * A file of the Mac's put into the instance's filesystem, sys.fs
 * (cell/agent.h, AGENT_FS_OPEN; docs/m6.md 3, "Files"). The gateway is a
 * client of std.fs (src/std/fs.g) through a session of its own, which it
 * attaches at each OPEN on the filesystem's root init gave it (cell/sys.h,
 * SYS_BOOT_FS) and drops at the put's end, so that sys.fs discards the
 * draft of a put that did not close (src/sys/fs.g, releasehandles). Its
 * records are std.fs's, mirrored as apps/source_assets.h mirrors them: a
 * Request's fixed prefix, with a path of more than 15 bytes after it, and a
 * Reply's prefix through the descriptor. One request is out at a time, and
 * its reply is pulled with one credit, so that the end of sys.fs's side is
 * heard as CLOSED and not waited for. */
struct fs_token {
    uint64_t epoch[2], serial;
};
struct fs_request { /* std.fs.Request */
    int64_t             op;
    struct fs_token     file;
    int64_t             mode, offset, count;
    struct fs_token     expected, destination;
    uint8_t             filesystem[16];
    uint64_t            client, number; /* its RequestId */
    uint8_t             data[256];
    struct sys_cap_slot memory; /* a PUT's bytes */
    uint64_t            path[2];
};
struct fs_reply { /* std.fs.Reply, through info.descriptor */
    uint32_t        status;
    struct fs_token file;
    uint8_t         filesystem[16];
    int64_t         id;
    struct fs_token revision;
    uint8_t         blob[32], descriptor[64];
};
struct fs_attach { /* std.fs.Attach; its rx and tx go beside, in that order */
    int64_t rx, tx;
    uint8_t payload, blob[32], acknowledge, pad[6];
    int64_t scope;
};
_Static_assert(sizeof(struct fs_request) == 424, "std.fs.Request's fixed prefix");
_Static_assert(sizeof(struct fs_reply) == 176, "std.fs.Reply through the descriptor");
_Static_assert(sizeof(struct fs_attach) == 64, "std.fs.Attach");
#define FS_OPEN      1 /* std.fs's ops, */
#define FS_PUT       3
#define FS_CLOSE     5
#define FS_WRITE     2 /* its open modes, */
#define FS_EXCLUSIVE 4
#define FS_SYNC      1 /* and its close flags */
#define FS_TIMELESS  8

static int64_t         fs_root;    /* SEND on sys.fs's root, from FS; 0 with no fs= */
static int64_t         fs_session; /* the put's session, SEND and RECV; 0 with no put */
static struct fs_token fs_file;    /* the put's writer */
static uint64_t        fs_offset;  /* its bytes so far */
static uint8_t*        fs_window;  /* a WRITE's bytes, for sys.fs to read: made at the first */
static int64_t         fs_window_mem;
static uint8_t         fs_wire[sizeof(struct fs_request) + AGENT_FS_PATH_MAX];

/* The put's session dropped, and with it any draft. */
static void fs_end(void) {
    if (fs_session != 0 && cell_cap_drop(fs_session) != 0) {
        fail("CAP_DROP");
    }
    fs_session = 0;
}

/* sys.fs's reply on the session into *r, pulled with one credit given
 * after the request went, every other event handled as ask_init handles
 * it: 0, or SYS_E_CLOSED when sys.fs's side ended, and SYS_E_INVALID for a
 * reply that is not std.fs's. sys.fs is waited for as init is, a role of
 * the root: one that holds a request holds the port until it answers. */
static int64_t fs_wait(struct fs_reply* r) {
    cell_msg_recv(fs_session, 1);
    for (;;) { /* Bound: sys.fs answers every request, or its side closes */
        const struct sys_event* e = cell_event_wait();
        if (aside(e)) {
            cell_event_done();
            continue;
        }
        if (e->endpoint == (uint64_t)fs_session) {
            int64_t result = e->kind == SYS_EVENT_CLOSED ? SYS_E_CLOSED : 0;
            if (result == 0 && (e->kind != SYS_EVENT_MESSAGE || e->size < sizeof *r)) {
                result = SYS_E_INVALID;
            }
            if (result == 0) {
                memcpy(r, e->payload, sizeof *r);
            }
            for (uint32_t j = 0; e->kind == SYS_EVENT_MESSAGE && j < e->ncaps; j++) {
                if (cell_cap_drop((int64_t)e->caps[j]) != 0) { /* none of these replies has one */
                    fail("CAP_DROP");
                }
            }
            cell_event_done();
            return result;
        }
        if (e->kind != SYS_EVENT_MESSAGE) {
            fail("an event that is not a message");
        }
        if (e->endpoint != (uint64_t)boot_cap) {
            fail(
                e->endpoint == (uint64_t)port
                    ? "a message from the port while sys.fs answers: no credit was given for it"
                    : "a message on an endpoint the gateway does not hold");
        }
        boot_message(e);
        cell_event_done();
    }
}

/* A request on the put's session, its path after it and a Memory object's
 * READ clone moved with it when gift is not 0, and sys.fs's reply: 0, or
 * the error that ended the put, its session dropped. */
static int64_t fs_ask(
    struct fs_request* q, const uint8_t* path, uint32_t n, int64_t gift, struct fs_reply* r) {
    uint32_t size = (uint32_t)sizeof *q;
    memset(q->path, 0, sizeof q->path);
    if (n <= 15) { /* a G str: inline, its length in its last byte */
        memcpy(q->path, path, n);
        ((uint8_t*)q->path)[15] = (uint8_t)n;
    } else { /* or after the record, from 16 bytes past the field */
        q->path[0] = sizeof q->path;
        q->path[1] = UINT64_C(0x4000000000000000) | n;
        memcpy(fs_wire + sizeof *q, path, n);
        size += n;
    }
    q->memory.tag = gift != 0;
    memcpy(fs_wire, q, sizeof *q);
    int64_t sent = cell_msg_send(
        fs_session, fs_wire, size, gift != 0 ? &gift : NULL, gift != 0 ? 1 : 0, SYS_MSG_NOW);
    if (sent != 0 && gift != 0 && cell_cap_drop(gift) != 0) { /* a refused send moves none */
        fail("CAP_DROP");
    }
    int64_t result = sent != 0 ? (sent < 0 ? sent : SYS_E_FULL) : fs_wait(r);
    if (result != 0) {
        fs_end();
    }
    return result;
}

/* A session of the gateway's own at the filesystem's root, File ID 1,
 * admitted: 0, the error, or sys.fs's refusal, a std.fs Status. */
static int64_t fs_attach(void) {
    int64_t theirs;
    int64_t mine = cell_channel_create(
        1,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV,
        SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE,
        &theirs);
    if (mine < 0) {
        return mine;
    }
    /* Counted on both ends with no credit, as init's pairs are: nothing is
     * taken here but by a pull, and theirs is dropped below. */
    hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)mine, 0, 0, 0, 0, 0);
    hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)theirs, 0, 0, 0, 0, 0);
    int64_t caps[2] = {
        cell_cap_clone(theirs, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE),
        cell_cap_clone(theirs, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE),
    };
    struct fs_attach a;
    memset(&a, 0, sizeof a);
    a.acknowledge = 1;
    a.scope = 1;
    int64_t sent = caps[0] < 0 ? caps[0] : caps[1];
    if (sent >= 0) {
        sent = cell_msg_send(fs_root, &a, sizeof a, caps, 2, SYS_MSG_NOW);
    }
    for (uint32_t j = 0; sent != 0 && j < 2; j++) { /* a refused send moves none */
        if (caps[j] > 0 && cell_cap_drop(caps[j]) != 0) {
            fail("CAP_DROP");
        }
    }
    if (cell_cap_drop(theirs) != 0) {
        fail("CAP_DROP");
    }
    fs_session = mine;
    if (sent != 0) {
        fs_end();
        return sent < 0 ? sent : SYS_E_FULL;
    }
    struct fs_reply admitted;
    int64_t         result = fs_wait(&admitted);
    if (result == 0 && admitted.status != 0) {
        result = admitted.status;
    }
    if (result != 0) {
        fs_end();
    }
    return result;
}

/* OPEN: a new file at the path, WRITE|EXCLUSIVE, in a new session; the
 * put open before, if any, dropped with its draft first. */
static int64_t fs_open(const uint8_t* path, uint32_t n) {
    fs_end();
    if (fs_root == 0) {
        return SYS_E_INVALID; /* no fs= on the line */
    }
    int64_t result = fs_attach();
    if (result != 0) {
        return result;
    }
    struct fs_request q;
    struct fs_reply   r;
    memset(&q, 0, sizeof q);
    q.op = FS_OPEN;
    q.mode = FS_WRITE | FS_EXCLUSIVE;
    result = fs_ask(&q, path, n, 0, &r);
    if (result == 0 && r.status != 0) {
        result = r.status;
        fs_end();
    }
    if (result == 0) {
        fs_file = r.file;
        fs_offset = 0;
    }
    return result;
}

/* WRITE: the bytes at the put's end, through the window's READ clone. */
static int64_t fs_write(const uint8_t* bytes, uint32_t n) {
    if (fs_session == 0) {
        return SYS_E_INVALID; /* no put open */
    }
    if (fs_window == NULL) {
        int64_t m = cell_mem_create(AGENT_RECORD_MAX);
        fs_window = m < 0 ? NULL : cell_mem_map(m, NULL);
        if (fs_window == NULL) {
            if (m >= 0 && cell_cap_drop(m) != 0) {
                fail("CAP_DROP");
            }
            fs_end();
            return m < 0 ? m : SYS_E_FULL;
        }
        fs_window_mem = m;
    }
    memcpy(fs_window, bytes, n);
    int64_t gift = cell_cap_clone(fs_window_mem, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER);
    if (gift < 0) {
        fs_end();
        return gift;
    }
    struct fs_request q;
    struct fs_reply   r;
    memset(&q, 0, sizeof q);
    q.op = FS_PUT;
    q.file = fs_file;
    q.offset = (int64_t)fs_offset;
    q.count = n;
    int64_t result = fs_ask(&q, NULL, 0, gift, &r);
    if (result == 0 && r.status != 0) {
        result = r.status;
        fs_end();
    }
    if (result == 0) {
        fs_offset += n;
    }
    return result;
}

/* CLOSE: the file sealed with zero times and durable, SYNC|TIMELESS, under
 * a random request ID (sys.fs refuses one it has a receipt for), and what
 * was published as a SEALED; the put ends either way. */
static int64_t fs_close(void) {
    if (fs_session == 0) {
        return SYS_E_INVALID;
    }
    struct fs_request q;
    struct fs_reply   r;
    memset(&q, 0, sizeof q);
    q.op = FS_CLOSE;
    q.file = fs_file;
    q.mode = FS_SYNC | FS_TIMELESS;
    int64_t result = hcall(SYS_OP_RANDOM, (uint64_t)&q.client, 2 * sizeof q.client, 0, 0, 0, 0);
    q.client |= 1;
    q.number |= 1; /* both above zero */
    if (result == 0) {
        result = fs_ask(&q, NULL, 0, 0, &r);
    }
    if (result == 0 && r.status != 0) {
        result = r.status;
    }
    if (result == 0) {
        struct agent_fs_sealed s;
        s.file = r.id;
        memcpy(s.blob, r.blob, sizeof s.blob);
        memcpy(s.descriptor, r.descriptor, sizeof s.descriptor);
        send(AGENT_FS_SEALED, &s, sizeof s);
        SAY("gateway: put ");
        put_u64(fs_offset);
        SAY(" bytes into the filesystem, sealed with zero times\n");
    }
    fs_end();
    return result;
}

/* The file records, their sizes checked: 1 when h is one. */
static int fs_record(const struct agent_header* h, const uint8_t* payload) {
    int ok = 0;
    switch (h->type) {
        case AGENT_FS_OPEN:  ok = h->size != 0 && h->size <= AGENT_FS_PATH_MAX; break;
        case AGENT_FS_WRITE: ok = h->size != 0; break; /* AGENT_RECORD_MAX at most, as any */
        case AGENT_FS_CLOSE: ok = h->size == 0; break;
        default:             return 0;
    }
    if (!ok) {
        fs_end(); /* a refused request ends the put (cell/agent.h), an OPEN's too */
        error(h, AGENT_E_SIZE);
        return 1;
    }
    records_taken++;
    int64_t result =
        h->type == AGENT_FS_OPEN ? fs_open(payload, h->size)
        : h->type == AGENT_FS_WRITE
            ? fs_write(payload, h->size)
            : fs_close();
    done(h->type, result);
    return 1;
}

static void record(const struct agent_header* h, const uint8_t* payload) {
    switch (h->type) {
        case AGENT_AP_SELECT:
        case AGENT_AP_SETUP:
            if (h->size > SYS_MSG_MAX) {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            done(h->type, provision_ap(h, payload));
            return;
        case AGENT_PING:
            if (h->size != 8) {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            send(AGENT_PONG, payload, 8);
            return;
        case AGENT_INPUT: {
            uint32_t n = h->size / (uint32_t)sizeof(struct sys_input);
            if (n == 0 || n > SYS_INPUT_WRITE_MAX || n * sizeof(struct sys_input) != h->size) {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            memcpy(records, payload, h->size);
            struct agent_done d = { .type = AGENT_INPUT, .reserved = 0 };
            d.result = hcall(SYS_OP_INPUT_WRITE, (uint64_t)input, (uint64_t)records, n, 0, 0, 0);
            send(AGENT_DONE, &d, sizeof d);
            return;
        }
        case AGENT_STOP:
        case AGENT_PAUSE:
        case AGENT_RESUME: {
            struct agent_target t; /* a uint32_t alone: the slot, any incarnation */
            memset(&t, 0, sizeof t);
            if (h->size != sizeof t.cell && h->size != sizeof t) {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            memcpy(&t, payload, h->size);
            uint32_t kind = INIT_STOP;
            if (h->type != AGENT_STOP) {
                kind = h->type == AGENT_PAUSE ? INIT_PAUSE : INIT_RESUME;
            }
            int64_t r = t.reserved != 0 ? SYS_E_INVALID : ask(kind, t.cell, t.incarnation);
            if (kind != INIT_STOP && r == 0) {
                owe_cells(); /* the home is told; of a stop, by its EXITED */
            }
            done(h->type, r);
            return;
        }
        case AGENT_CELLS:
        case AGENT_SPACES:
        case AGENT_TREE:
            if (h->size != 0) {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            if (h->type == AGENT_CELLS) {
                inspect_list(
                    AGENT_CELLS, SYS_INSPECT_CELLS, AGENT_CELL, sizeof(struct sys_inspect_cell), 0);
            } else if (h->type == AGENT_SPACES) {
                inspect_list(
                    AGENT_SPACES,
                    SYS_INSPECT_SPACES,
                    AGENT_SPACE,
                    sizeof(struct sys_inspect_space),
                    0);
            } else {
                tree_reply();
            }
            return;
        case AGENT_CAPS: {
            if (h->size != sizeof(uint32_t)) {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            uint32_t cell;
            memcpy(&cell, payload, sizeof cell);
            inspect_list(
                AGENT_CAPS, SYS_INSPECT_CAPS, AGENT_CAP, sizeof(struct sys_inspect_cap), cell);
            return;
        }
        case AGENT_SHOT: {
            struct agent_rect r;
            if (h->size != sizeof r) {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            memcpy(&r, payload, sizeof r);
            shot_take(r);
            return;
        }
        case AGENT_ROWS: {
            struct agent_rows r;
            if (h->size != sizeof r) {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            memcpy(&r, payload, sizeof r);
            shot_rows(r);
            return;
        }
        case AGENT_HALT: {
            if (h->size != 0) {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            SAY("gateway: halt: ");
            put_u64(records_taken);
            SAY(" records taken, ");
            put_u64(errors);
            SAY(" refused");
            if (inspect_calls != 0) {
                uint64_t per_us = cell_ticks_per_second() / 1000000;
                SAY("; INSPECT min ");
                put_u64(inspect_min / per_us);
                SAY(", mean ");
                put_u64(inspect_sum / inspect_calls / per_us);
                SAY(", max ");
                put_u64(inspect_max / per_us);
                SAY(" us over ");
                put_u64(inspect_calls);
            }
            if (home_told + home_folded != 0) {
                SAY("; ");
                put_u64(home_told);
                SAY(" events told the home, ");
                put_u64(home_folded);
                SAY(" folded into one owed");
            }
            SAY("\n");
            struct agent_done d = { .type = AGENT_HALT, .reserved = 0, .result = 0 };
            send(AGENT_DONE, &d, sizeof d);
            flush(); /* the DONE reaches the agent before the run ends */
            (void)ask(INIT_HALT, 0, 0);
            fail("init answered a HALT");
        }
        case AGENT_SOURCE: {
            struct source_request q;
            if (h->size < sizeof q) {
                error(h, AGENT_E_SIZE);
                return;
            }
            memcpy(&q, payload, sizeof q);
            if (q.text > SOURCE_TEXT_MAX || h->size != sizeof q + q.text) {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            source_ask(&q, payload + sizeof q);
            return;
        }
        case AGENT_RUN:
            if (!to_home) {
                error(h, AGENT_E_TYPE); /* the home's to ask; the port is who runs it */
                return;
            }
            if (h->size != sizeof(struct agent_run)) {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            run_pass(payload);
            return;
        case AGENT_RAN:
            if (h->size < sizeof(struct agent_ran)
                || h->size - sizeof(struct agent_ran) > AGENT_RAN_TEXT_MAX)
            {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            struct agent_ran ran;
            memcpy(&ran, payload, sizeof ran);
            if (ran.id == run_out) {
                run_out = 0; /* the run is answered: the home may ask for the next */
            }
            owe_ran(payload, h->size);
            done(AGENT_RAN, 0);
            return;
        case AGENT_THREADS:
        case AGENT_THREAD_READ:
        case AGENT_THREAD_SAY:
        case AGENT_THREAD_SET:  {
            uint32_t fixed =
                h->type == AGENT_THREADS       ? 0
                : h->type == AGENT_THREAD_READ ? (uint32_t)sizeof(struct agent_thread_read)
                : h->type == AGENT_THREAD_SAY
                    ? (uint32_t)sizeof(struct agent_thread_say)
                    : (uint32_t)sizeof(struct agent_thread_set);
            uint32_t text = h->size < fixed ? 0 : h->size - fixed;
            /* A SAY has a text, a SET may have none (the agent or an
             * activity cleared, cell/agent.h), the others have none. */
            int bad = h->type == AGENT_THREAD_SAY ? text == 0 || text > AGENT_THREAD_TEXT_MAX
                    : h->type == AGENT_THREAD_SET
                        ? text > AGENT_THREAD_TEXT_MAX
                        : text != 0;
            if (h->size < fixed || bad) {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            thread_relay(h, payload);
            return;
        }
        default:
            if (!cache_record(h, payload) && !fs_record(h, payload)) {
                error(h, AGENT_E_TYPE);
            }
            return;
    }
}

/* n bytes from the port: into the record being assembled, or dropped as
 * the rest of a refused payload; every whole record is served. */
static void feed(const uint8_t* p, uint64_t n) {
    while (n != 0) { /* Bound: every turn takes at least one byte */
        if (skip != 0) {
            uint64_t d = n < skip ? n : skip;
            skip -= d;
            p += d;
            n -= d;
            continue;
        }
        struct agent_header* h = (struct agent_header*)buf;
        uint64_t             want = have < sizeof *h ? sizeof *h : sizeof *h + h->size;
        uint64_t             take = want - have < n ? want - have : n;
        memcpy(buf + have, p, take);
        have += take;
        p += take;
        n -= take;
        if (have == sizeof *h && h->size > AGENT_RECORD_MAX) {
            struct agent_header refused = *h;
            skip = h->size;
            have = 0;
            error(&refused, AGENT_E_SIZE);
            flush(); /* the ERROR now, not after the skipped payload */
            continue;
        }
        if (have >= sizeof *h && have == sizeof *h + h->size) {
            record(h, buf + sizeof *h);
            flush(); /* the reply, whole */
            have = 0;
        }
    }
}

/* ---- The home ----------------------------------------------------------
 *
 * A root's home holds the other end of a Channel init made (apps/init.c,
 * start_gateway), its second requester beside the agent port. Every
 * message from it is one record, a header and its payload, at most
 * SYS_MSG_MAX bytes, but for a SOURCE with a long text, which comes in
 * several (home_serve), and every record back is one message, a SOURCE's
 * output or diagnostics longer than that coming as several records of
 * its type, in order. It is served as the port is, by the same code, but
 * for the records it may not send, which are refused with an ERROR of
 * AGENT_E_HOME: those that move bytes between Garden and the Mac (PUSH,
 * SHOT, ROWS, a SOURCE's EXPORT), the person's input (INPUT), and those
 * that change the boot space, the pins or the run (STAGE, ACTIVATE, GOOD,
 * ROOTS, PIN, UNPIN, COLLECT, HALT), the thread requests, which are the
 * port's to ask of the home ("The threads", below), and a RAN, which is
 * the port's answer to the home's RUN. A RUN the home may send: it starts
 * nothing here, and on the Mac starts a cell from source the person sees
 * in the graph, as the person could with garden run. Nothing the home
 * sends is trusted: a message's size is checked against its header's as a
 * record's is, and an answer to a thread request that comes when none
 * waits for one is dropped with a line.
 *
 * The two requesters take turns a record at a time: the gateway serves one
 * request whole before it takes another, from either, and while it does,
 * the other's waits in its own queue, the port's bytes with no credit
 * out, the home's messages in the Channel with none either. The home has
 * one request in service at most: its next is taken only once every
 * message of the answer before it was sent, into the Channel's buffer or
 * pending behind it, and its requests wait in the Channel's buffer
 * meanwhile, eight of them, so that it may ask again before it reads. Past the buffer each message
 * to the home is a pending send that a TAKEN ends, and what the queue does not hold waits in
 * home_out. A home that stops taking stops only its own answers. When the Channel
 * closes, at the home's end, the gateway drops its end and forgets what
 * was waiting for it.
 *
 * The home is also told, unasked, that the cells changed (a START that
 * started one, an EXITED from init) and that the port's source operation
 * wrote the graph (source_wrote), so that it asks again for what it shows:
 * a CELLS_CHANGED or a SOURCE_CHANGED (cell/agent.h), and what became of
 * a run it asked for, a RUN_OUTCOME, owed until home_out is empty and then
 * put there and sent (home_tell), never inside an answer; two of a kind
 * owed are one, a run's the later. */

/* The home's Channel and what waits for it, dropped. */
static void home_close(void) {
    if (home_send != 0 && cell_cap_drop(home_send) != 0) {
        fail("CAP_DROP");
    }
    if (home_recv != 0 && cell_cap_drop(home_recv) != 0) {
        fail("CAP_DROP");
    }
    home_send_was = home_send;
    home_recv_was = home_recv;
    home_send = home_recv = 0;
    home_credit = 0;
    home_stashed = home_stash_first = 0;
    home_out_head = home_out_tail = 0;
    home_long_have = home_long_want = 0;
    relay_owed = 0;
    home_owes_cells = home_owes_source = home_owes_share = 0;
    SAY("gateway: the home's Channel closed\n");
}

/* What waits in home_out, sent until the Channel's queue is full, which
 * with depth below the queue's slots means that a send of the gateway's is
 * pending there, whose TAKEN sends the rest (home_event). */
static void home_drain(void) {
    while (home_send != 0 && home_out_head < home_out_tail) {
        struct agent_header h; /* Bound: home_out_tail; each turn moves the head past a record */
        memcpy(&h, home_out + home_out_head, sizeof h);
        uint32_t n = (uint32_t)sizeof h + h.size;
        int64_t  r = cell_msg_send(home_send, home_out + home_out_head, n, NULL, 0, 0);
        if (r == SYS_E_CLOSED) {
            home_close();
            return;
        }
        if (r == SYS_E_FULL) {
            return; /* a TAKEN sends the rest */
        }
        if (r < 0) {
            fail("a send to the home");
        }
        home_out_head += n; /* in the buffer, taken, or pending until its TAKEN */
    }
    if (home_out_head == home_out_tail) {
        home_out_head = home_out_tail = 0;
    }
}

/* A record of the answer being made into home_out: a SOURCE's output or
 * diagnostics in pieces of HOME_RECORD_MAX, any other record whole. Room
 * is kept for the DONE, which says SYS_E_FULL when a record was dropped. */
static void home_put(uint32_t type, const void* payload, uint32_t size) {
    if (home_send == 0) {
        return; /* the home is gone: nobody to answer */
    }
    struct agent_done d;
    if (type == AGENT_DONE && size == sizeof d && home_overflow) {
        memcpy(&d, payload, sizeof d);
        d.result = SYS_E_FULL;
        payload = &d;
    }
    int            pieces = type == AGENT_SOURCE_OUT || type == AGENT_SOURCE_ERR;
    const uint8_t* p = payload;
    if (size > HOME_RECORD_MAX && !pieces) {
        home_overflow = 1;
        return;
    }
    uint32_t keep = type == AGENT_DONE ? 0 : (uint32_t)(sizeof(struct agent_header) + sizeof d);
    do { /* Bound: size shrinks by a piece each turn */
        uint32_t            n = size < HOME_RECORD_MAX ? size : HOME_RECORD_MAX;
        struct agent_header h = { .type = type, .size = n };
        if ((uint64_t)sizeof h + n + keep > HOME_OUT_SIZE - home_out_tail) {
            home_overflow = 1;
            return;
        }
        memcpy(home_out + home_out_tail, &h, sizeof h);
        memcpy(home_out + home_out_tail + sizeof h, p, n);
        home_out_tail += (uint32_t)sizeof h + n;
        p += n;
        size -= n;
    } while (size != 0);
}

/* Set while a thread request waits for the home's answer ("The threads"):
 * a message of the home's that is an answer's record, its type one of
 * home_answer's, is put in relay_msg and not stashed. */
static int      relaying;
static int      relay_has; /* relay_msg holds a message not yet relayed */
static uint8_t  relay_msg[SYS_MSG_MAX];
static uint32_t relay_size;

/* Whether a record of the home's is of an answer's type, not a request's. */
static int home_answer(uint32_t type) {
    return type == AGENT_THREAD || type == AGENT_THREAD_MESSAGE || type == AGENT_DONE
        || type == AGENT_ERROR;
}

/* Whether the home's message n bytes at m, a header at least, ends an
 * answer: a DONE or an ERROR, whole and of its struct's size. One rule for
 * the three places that ask: the relay's end (relay_answer), what passes
 * the answer's bound (thread_relay) and what ends an answer the home owes
 * (home_event). A DONE or an ERROR of another size ends nothing. */
static int answer_ends(const uint8_t* m, uint32_t n) {
    struct agent_header a;
    memcpy(&a, m, sizeof a);
    return a.size == n - sizeof a
        && ((a.type == AGENT_DONE && a.size == sizeof(struct agent_done))
            || (a.type == AGENT_ERROR && a.size == sizeof(struct agent_error)));
}

/* An event of the home's Channel: 1 when e is one, handled. A message is
 * stashed until the main loop serves it, or, while a thread request is
 * relayed, held in relay_msg when it is an answer's; a TAKEN sends more, a
 * CLOSED closes. A TAKEN or CLOSED naming no handle is one of the home's sends
 * after its Channel was dropped, since no other send of the gateway's
 * waits: init's, the source cell's and the port's take every message at
 * once.
 *
 * Once the Channel closed, events of it may still come, and they are
 * passed over: sv names no handle in those it delivers after the drop
 * (above), but those that were on the completion queue already name the
 * handles the gateway dropped (sv/mailbox.c, sends_forget, changes its own
 * notes and not the queue). A home that ends with several of the
 * gateway's sends pending leaves a CLOSED for each, and a message it sent
 * last may stand behind the first of them. */
static int home_event(const struct sys_event* e) {
    if (source && e->endpoint == (uint64_t)source && e->kind == SYS_EVENT_MESSAGE
        && e->size == sizeof(uint32_t) && e->ncaps == 0)
    {
        uint32_t kind;
        memcpy(&kind, e->payload, sizeof kind);
        if (kind == SOURCE_STATUS_CHANGED) {
            home_owes_share = home_send != 0;
            return 1;
        }
    }
    if (home_send == 0 && home_recv == 0 && e->endpoint != 0
        && (e->endpoint == (uint64_t)home_send_was || e->endpoint == (uint64_t)home_recv_was))
    {
        if (e->kind == SYS_EVENT_MESSAGE) {
            for (uint32_t i = 0; i < e->ncaps && i < SYS_MSG_CAPS; i++) { /* Bound: SYS_MSG_CAPS */
                if (cell_cap_drop((int64_t)e->caps[i]) != 0) {
                    fail("CAP_DROP");
                }
            }
        }
        return 1;
    }
    int stale = e->endpoint == 0 && home_send == 0;
    if ((e->kind == SYS_EVENT_TAKEN || e->kind == SYS_EVENT_CLOSED)
        && (stale || (home_send != 0 && e->endpoint == (uint64_t)home_send)))
    {
        if (stale) {
            return 1;
        }
        if (e->kind == SYS_EVENT_TAKEN) {
            home_drain();
        } else {
            home_close();
        }
        return 1;
    }
    if (home_recv == 0 || e->endpoint != (uint64_t)home_recv) {
        return 0;
    }
    if (e->kind == SYS_EVENT_CLOSED) {
        home_close();
        return 1;
    }
    if (e->kind != SYS_EVENT_MESSAGE) {
        fail("an event of the home's Channel that is none of a Channel's");
    }
    for (uint32_t i = 0; i < e->ncaps && i < SYS_MSG_CAPS; i++) { /* Bound: SYS_MSG_CAPS */
        if (cell_cap_drop((int64_t)e->caps[i]) != 0) {            /* a request carries none */
            fail("CAP_DROP");
        }
    }
    uint32_t type = 0;
    if (e->size >= sizeof(struct agent_header)) {
        memcpy(&type, e->payload, sizeof type);
    }
    if (relay_owed != 0 && home_answer(type)) {
        /* Of the answer to a thread request that was given up ("The
         * threads"): dropped, and the record that ends it is the last of
         * it. type is not 0, so the message is a header at least. */
        if (answer_ends(e->payload, e->size)) {
            relay_owed--;
        }
        home_credit = 0;
        return 1;
    }
    if (relaying && home_answer(type)) {
        if (relay_has) {
            fail("bug: a second answer of the home's before the first was relayed");
        }
        memcpy(relay_msg, e->payload, e->size);
        relay_size = e->size;
        relay_has = 1;
        home_credit = 0;
        return 1;
    }
    if (home_stashed == SYS_CQ_ENTRIES) {
        fail("bug: more of the home's messages than the completion queue holds");
    }
    uint32_t k = (home_stash_first + home_stashed) % SYS_CQ_ENTRIES;
    memcpy(home_stash[k], e->payload, e->size);
    home_stash_size[k] = e->size;
    home_stashed++;
    home_credit = 0; /* a pull's message, or one that stood: either way none is out */
    return 1;
}

/* Whether the home may send h: the records the port has and a home not. */
static int home_may(const struct agent_header* h, const uint8_t* payload) {
    switch (h->type) {
        case AGENT_PING:
        case AGENT_STOP:
        case AGENT_PAUSE:
        case AGENT_RESUME:
        case AGENT_CELLS:
        case AGENT_CAPS:
        case AGENT_TREE:
        case AGENT_SPACES:
        case AGENT_START:
        case AGENT_BINARIES:
        case AGENT_RUN:      return 1; /* passed to the Mac, which builds what a person sees */
        case AGENT_SOURCE:   {
            uint32_t kind = 0; /* the request's first word; a short one is refused by its size */
            if (h->size >= sizeof kind) {
                memcpy(&kind, payload, sizeof kind);
            }
            if (kind == SOURCE_PUBLISH && h->size >= 2 * sizeof(uint32_t)) {
                uint32_t flags;
                memcpy(&flags, payload + sizeof kind, sizeof flags);
                if (flags & SOURCE_EXPORT_PUBLIC)
                    return 0; /* Only the operator port can authorize a public byte export. */
            }
            /* File exports, executable bytes and blobs are Mac transfers. Home's
             * Run continues to use AGENT_RUN and its existing build service. */
            return kind != SOURCE_EXPORT && kind != SOURCE_BUILD && kind != SOURCE_BLOB_PUT
                && kind != SOURCE_BLOB_READ;
        }
        case AGENT_THREADS:     /* the home would be asking itself */
        case AGENT_THREAD_READ:
        case AGENT_THREAD_SAY:
        case AGENT_THREAD_SET:
        default:                return 0;
    }
}

/* The home's message n bytes at msg, a record or a piece of a long one;
 * a whole record served, its answer put into home_out and the first of it
 * sent. A piece that runs past its record ends the record with an ERROR
 * of its size, and the piece is dropped. */
static void home_serve(const uint8_t* msg, uint32_t n) {
    struct agent_header h = { .type = 0, .size = 0 };
    if (home_long_want != 0) {
        uint32_t room = home_long_want - home_long_have;
        if (n > room) {
            memcpy(&h, home_long, sizeof h);
            home_long_want = home_long_have = 0;
            to_home = 1;
            home_overflow = 0;
            SAY("gateway: a message of the home's ran past its long record, dropped with it\n");
            error(&h, AGENT_E_SIZE);
            flush();
            to_home = 0;
            return;
        }
        memcpy(home_long + home_long_have, msg, n);
        home_long_have += n;
        if (home_long_have < home_long_want) {
            return;
        }
        home_long_want = 0;
        msg = home_long;
        n = home_long_have;
    } else if (n >= sizeof h) {
        memcpy(&h, msg, sizeof h);
        if (h.size > n - sizeof h && h.size <= sizeof home_long - sizeof h) {
            memcpy(home_long, msg, n);
            home_long_have = n;
            home_long_want = (uint32_t)sizeof h + h.size;
            return;
        }
    }
    to_home = 1;
    home_overflow = 0;
    if (n >= sizeof h) {
        memcpy(&h, msg, sizeof h);
    }
    if (n < sizeof h || h.size != n - sizeof h) {
        error(&h, AGENT_E_SIZE);
    } else if (home_answer(h.type)) {
        SAY("gateway: the home sent an answer when no thread request waited for one, dropped\n");
    } else if (!home_may(&h, msg + sizeof h)) {
        error(&h, h.type == 0 || h.type > AGENT_RAN ? AGENT_E_TYPE : AGENT_E_HOME);
    } else {
        record(&h, msg + sizeof h);
    }
    flush();
    to_home = 0;
}

/* The events owed, put into home_out and sent when nothing waits there:
 * so never inside an answer, and never past what the Channel's queue
 * holds, since what it does not take stays in home_out and the next event
 * is owed. A home that takes nothing is owed one of each at most, and
 * the gateway neither waits for it nor holds more for it. */
static void home_tell(void) {
    if (home_send == 0 || home_out_head != home_out_tail) {
        return;
    }
    if (home_owes_cells) { /* home_out is empty: room for both */
        struct agent_header h = { .type = AGENT_CELLS_CHANGED, .size = 0 };
        memcpy(home_out + home_out_tail, &h, sizeof h);
        home_out_tail += (uint32_t)sizeof h;
        home_owes_cells = 0;
        home_told++;
    }
    if (home_owes_share) {
        struct agent_header h = { .type = AGENT_SHARE_CHANGED, .size = 0 };
        memcpy(home_out + home_out_tail, &h, sizeof h);
        home_out_tail += (uint32_t)sizeof h;
        home_owes_share = 0;
        home_told++;
    }
    if (home_owes_source) {
        struct agent_header h = { .type = AGENT_SOURCE_CHANGED, .size = sizeof home_owed_source };
        memcpy(home_out + home_out_tail, &h, sizeof h);
        memcpy(home_out + home_out_tail + sizeof h, &home_owed_source, sizeof home_owed_source);
        home_out_tail += (uint32_t)(sizeof h + sizeof home_owed_source);
        home_owes_source = 0;
        home_told++;
    }
    if (home_owes_ran) { /* a message's bytes at most, beside the two above */
        struct agent_header h = { .type = AGENT_RUN_OUTCOME, .size = home_owed_ran_size };
        memcpy(home_out + home_out_tail, &h, sizeof h);
        memcpy(home_out + home_out_tail + sizeof h, home_owed_ran, home_owed_ran_size);
        home_out_tail += (uint32_t)sizeof h + home_owed_ran_size;
        home_owes_ran = 0;
        home_told++;
    }
    home_drain();
}

/* The main loop's turn for the home: the events owed told, a stashed
 * request served when what the one before it answered has all been
 * taken, and then, with nothing stashed, a pull of the next, pushed with
 * the wait. */
static void home_turn(void) {
    home_tell();
    /* Bound: the stash, which nothing fills meanwhile: the home has no
     * credit out while anything is stashed, and stood only once */
    while (home_recv != 0 && home_out_head == home_out_tail && home_stashed != 0) {
        uint32_t k = home_stash_first;
        uint32_t n = home_stash_size[k];
        memcpy(home_msg, home_stash[k], n);
        home_stash_first = (k + 1) % SYS_CQ_ENTRIES;
        home_stashed--;
        home_serve(home_msg, n);
        home_tell(); /* A status change may have arrived while the request was being served. */
    }
    if (home_recv != 0 && home_settled && home_out_head == home_out_tail && home_stashed == 0
        && !home_credit)
    {
        cell_msg_recv(home_recv, 1);
        home_credit = 1;
    }
}

/* The next event for a loop that pulls from the home, or NULL when the
 * loop is to go round again. home_credit says whether a pull is out, and a
 * message of the home's ends it (home_event), which is only true of a
 * message a pull brought: one that stood on the queue before the Channel
 * was counted (boot_message, CLIENT) spends none, and taken while a pull
 * was out it would leave two out, then more messages than the stash
 * holds. So no pull is given until the queue has been seen empty once,
 * which is when nothing stands there any more, since sv adds no message
 * of a counted endpoint without a credit. */
static const struct sys_event* home_next(void) {
    if (home_recv == 0 || home_settled) {
        return cell_event_wait();
    }
    const struct sys_event* e = cell_event_next();
    if (e == NULL) {
        home_settled = 1;
    }
    return e;
}

/* ---- The threads ------------------------------------------------------
 *
 * Home keeps the threads (docs/home.md 3) and the gateway does not: a
 * thread request from the port (THREADS, THREAD_READ, THREAD_SAY,
 * THREAD_SET) is sent to the home on their Channel as it came, after what
 * waits there for the home, and the home's answer is relayed to the port
 * a record at a time until its DONE: a THREAD per thread to a THREADS, a
 * THREAD_MESSAGE per message to a THREAD_READ, then the DONE, whose type
 * the gateway sets to the request's. An ERROR from the home ends the
 * request too, its header set to the request's. The home's messages
 * carry both its answers and its own requests, which it may send at any
 * time, the cells asked while it reads its threads, say: the two are told
 * apart by the record's type, an answer's (home_answer) or a request's,
 * and a request that comes during the relay is stashed and served after
 * the DONE, as one that comes while the port is served is. A record of an
 * answer's type that is not of this request's answer, or whose size is
 * not its type's, is dropped with a line and the relay goes on; it counts
 * against the answer's bound all the same, and a DONE or an ERROR of
 * another size than its struct's is such a record, which ends nothing
 * (answer_ends).
 *
 * The port gets an ERROR of AGENT_E_NOHOME when there is no home, when
 * the home ends or its Channel closes before its DONE, which does not
 * take back the records relayed before, and when the home sends more
 * requests during the relay than the stash holds before it answers.
 *
 * A home must not be able to hold the port: the port is how the Mac ends
 * a cell and halts the run. The gateway has no timer, so the port's
 * client is the clock. While a thread request waits for the home the port
 * has a credit, as it has none while a request waits for init or the
 * source cell, and bytes from the port then mean that its client gave the
 * request up and asks for something else: the relay ends with no answer,
 * since nobody waits for one, and the bytes are served next. So a thread
 * request is answered before the port sends another (cell/agent.h).
 *
 * A home that answers and does not stop holds the port's client as one
 * that is silent would, since the client waits for each record anew: the
 * relay takes at most AGENT_THREAD_ANSWER_MAX records of an answer, a
 * THREAD_READ's at most the max it asked for, and ends the request with
 * an ERROR of AGENT_E_NOHOME at the next.
 *
 * A request given up, cut off, or refused for the stash, is still the home's to
 * answer, and its answer's records would otherwise be taken for the next
 * thread request's. relay_owed counts those requests: while it is not 0
 * a record of an answer's type from the home is dropped, and the record
 * that ends an answer, a whole DONE or ERROR, takes one off. A home that never answers a thread
 * request owes for ever, and no thread request after it is answered: that is a home that does not
 * serve threads, and the port goes on with everything else. */

/* The home's message n bytes at m, of an answer's type, for the request q:
 * relayed to the port, or dropped with a line. 1 when it ends the answer. */
static int relay_answer(const struct agent_header* q, const uint8_t* m, uint32_t n) {
    struct agent_header a;
    memcpy(&a, m, sizeof a); /* home_event took it as an answer's: a header at least */
    const uint8_t* p = m + sizeof a;
    int            whole = a.size == n - sizeof a;
    int            ends = answer_ends(m, n);
    if (ends && a.type == AGENT_DONE) {
        struct agent_done d;
        memcpy(&d, p, sizeof d);
        d.type = q->type;
        d.reserved = 0;
        send(AGENT_DONE, &d, sizeof d);
        return 1;
    }
    if (ends) { /* an ERROR */
        struct agent_error e;
        memcpy(&e, p, sizeof e);
        e.request = *q;
        e.reserved = 0;
        errors++;
        send(AGENT_ERROR, &e, sizeof e);
        return 1;
    }
    uint32_t fixed = (uint32_t)sizeof(struct agent_thread_message);
    int ok = whole
          && ((a.type == AGENT_THREAD && q->type == AGENT_THREADS
               && a.size == sizeof(struct agent_thread))
              || (a.type == AGENT_THREAD_MESSAGE && q->type == AGENT_THREAD_READ && a.size > fixed
                  && a.size - fixed <= AGENT_THREAD_TEXT_MAX));
    if (!ok) {
        SAY("gateway: the home answered a thread request with a record not of its answer, "
            "dropped\n");
        return 0;
    }
    send(a.type, p, a.size);
    return 0;
}

/* A thread request from the port, its size checked: to the home, and the
 * home's answer to the port. Every event meanwhile is handled as ask_init
 * handles it, the home's own requests stashed by home_event. */
static void thread_relay(const struct agent_header* h, const uint8_t* payload) {
    uint32_t n = (uint32_t)sizeof *h + h->size;
    if (home_recv == 0) {
        error(h, AGENT_E_NOHOME);
        return;
    }
    if (port_holds) {
        /* Later bytes of the port's wait already, behind a thread request
         * given up: this one came with that one, against the rule, and
         * could not be given up in its turn. */
        error(h, AGENT_E_NOHOME);
        return;
    }
    if (n > HOME_OUT_SIZE - home_out_tail) {
        done(h->type, SYS_E_FULL); /* the home has not taken what it was sent before */
        return;
    }
    memcpy(home_out + home_out_tail, h, sizeof *h);
    memcpy(home_out + home_out_tail + sizeof *h, payload, h->size);
    home_out_tail += n;
    home_drain();
    relaying = 1;
    relay_has = 0;
    uint32_t most = AGENT_THREAD_ANSWER_MAX;
    if (h->type == AGENT_THREAD_READ) {
        struct agent_thread_read q;
        memcpy(&q, payload, sizeof q); /* record() checked the size */
        if (q.max < most) {
            most = q.max;
        }
    }
    uint32_t taken = 0; /* the answer's records so far, those dropped too */
    /* Bound: the home's DONE, its end, the port's next bytes, or most records (above) */
    for (;;) {
        if (relay_has) {
            relay_has = 0;
            /* Anything but the record that ends the answer counts against
             * the bound, a record that will be dropped too. home_event took
             * the message as an answer's: a header at least. */
            if (!answer_ends(relay_msg, relay_size) && taken >= most) {
                /* One record more than the answer holds: not relayed. */
                SAY("gateway: the home answered a thread request with more records than its "
                    "answer holds, which is cut off\n");
                error(h, AGENT_E_NOHOME);
                relay_owed++;
                break;
            }
            if (relay_answer(h, relay_msg, relay_size)) {
                break;
            }
            taken++;
            continue;
        }
        if (home_recv == 0) {
            SAY("gateway: the home ended before it answered a thread request\n");
            error(h, AGENT_E_NOHOME);
            break;
        }
        if (!home_credit && home_stashed == SYS_CQ_ENTRIES) {
            SAY("gateway: the home asked more than the gateway holds before it answered a thread "
                "request\n");
            error(h, AGENT_E_NOHOME);
            relay_owed++;
            break;
        }
        if (!home_credit && home_settled) {
            cell_msg_recv(home_recv, 1);
            home_credit = 1;
        }
        if (port != 0 && !credit) {
            cell_msg_recv(port, 1); /* to hear the port's client give the request up */
            credit = 1;
        }
        const struct sys_event* e = home_next();
        if (e == NULL) {
            continue; /* nothing stands on the queue any more: a pull, then a wait */
        }
        if (aside(e)) { /* the home's, or the port's bytes, held for the main loop */
            cell_event_done();
            if (port_holds) {
                SAY("gateway: the port asked again before the home answered a thread request, "
                    "which is given up\n");
                relay_owed++;
                break;
            }
            continue;
        }
        if (e->kind != SYS_EVENT_MESSAGE) {
            fail("an event that is not a message");
        }
        if (e->endpoint == (uint64_t)boot_cap) {
            boot_message(e);
        } else {
            fail("a message on an endpoint the gateway does not hold");
        }
        cell_event_done();
    }
    relaying = 0;
    relay_has = 0;
}

static void boot_message(const struct sys_event* e) {
    struct sys_boot_message m;
    if (e->size != sizeof m && e->size != sizeof(struct init_exited)) {
        fail("a message on the boot endpoint that is not init's: run with gateway=<this cell>");
    }
    memcpy(&m, e->payload, sizeof m);
    if ((m.kind == SYS_BOOT_EXITED) != (e->size == sizeof(struct init_exited)))
        fail("unexpected gateway boot record size");
    switch (m.kind) {
        case SYS_BOOT_AGENT:
            port = (int64_t)e->caps[0];
            /* Counted from now, with no credit: what the port sends next
             * waits for the main loop's pull. */
            if (hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)port, 0, 0, 0, 0, 0) != 0) {
                fail("MSG_RECV of the port with SYS_RECV_CANCEL");
            }
            standing_wanted = 1;
            break;
        case SYS_BOOT_AP_SETUP:
            if (ap_setup || e->ncaps != 1)
                fail("invalid AP setup grant");
            ap_setup = (int64_t)e->caps[0];
            return;
        case SYS_BOOT_SYSTEM: system_ = (int64_t)e->caps[0]; break;
        case SYS_BOOT_INPUT:  input = (int64_t)e->caps[0]; break;
        case SYS_BOOT_INIT:   init = (int64_t)e->caps[0]; return;
        case SYS_BOOT_FS:     /* "Files", above */
            if (fs_root != 0 || e->ncaps != 1)
                fail("an FS that is not one root");
            fs_root = (int64_t)e->caps[0];
            return;
        case SYS_BOOT_SOURCE:
            source = (int64_t)e->caps[0];
            source_index = m.cell;
            return;
        case SYS_BOOT_TREE: {
            struct sys_mem_info info;
            tree = cell_mem_map((int64_t)e->caps[0], &info);
            if (tree == NULL || info.size < SYS_TREE_SIZE) {
                fail("MEM_MAP of the tree object, of SYS_TREE_SIZE");
            }
            return;
        }
        case SYS_BOOT_CLIENT: /* a root's home (above, "The home") */
            if (e->ncaps != 2 || home_recv != 0) {
                fail("a CLIENT that is not one home's Channel");
            }
            home_send = (int64_t)e->caps[0];
            home_recv = (int64_t)e->caps[1];
            home_send_was = home_recv_was = 0;
            home_index = m.cell;
            home_settled = 0;
            /* Counted from now, with no credit: what the home sends next
             * waits for a pull; what stood before is on the completion
             * queue behind this message and is stashed as it is taken, and
             * no pull is given until all of it is (home_next). */
            if (hcall_flags(SYS_OP_MSG_RECV, SYS_RECV_CANCEL, (uint64_t)home_recv, 0, 0, 0, 0, 0)
                != 0)
            {
                fail("MSG_RECV of the home's Channel with SYS_RECV_CANCEL");
            }
            return;
        case SYS_BOOT_EXITED: {
            struct agent_exited x;
            memset(&x, 0, sizeof x);
            x.cell = m.cell;
            x.flags = ((m.flags & SYS_BOOT_EXITED_FAULT) != 0 ? AGENT_EXITED_FAULT : 0)
                    | ((m.flags & SYS_BOOT_EXITED_START) != 0 ? AGENT_EXITED_START : 0);
            x.code = m.code;
            memcpy(
                &x.incarnation,
                e->payload + offsetof(struct init_exited, incarnation),
                sizeof x.incarnation);
            memcpy(x.name, m.path, sizeof x.name);
            int served = to_home; /* EXITED is the port's, unasked, whoever is being served */
            to_home = 0;
            send(AGENT_EXITED, &x, sizeof x);
            flush();
            to_home = served;
            owe_cells(); /* a cell ended: the home is told, unless it was the home */
            if (home_recv != 0 && m.cell == home_index) {
                home_close();
            }
            /* The source cell's end: a standing receiver hears no CLOSED
             * (docs/mailbox.md 2), so this is how a request waiting for
             * its answers learns that none will come. */
            if (source != 0 && m.cell == source_index) {
                if (cell_cap_drop(source) != 0) {
                    fail("CAP_DROP");
                }
                source = 0;
                source_ended = 1;
                home_owes_share = home_send != 0;
            }
            return;
        }
        default: fail("a boot message the gateway does not expect");
    }
    if (port != 0 && system_ != 0 && input != 0) {
        SAY("gateway: the agent port, the System and the Input are held\n");
    }
}

/* The port's messages that stood on the completion queue behind AGENT,
 * taken in order with the boot messages among them, then fed. */
static void take_standing(void) {
    const struct sys_event* e = cell_event_next();
    while (e != NULL) { /* Bound: the completion queue's entries, which sv adds no more of */
        if (home_event(e)) {
            cell_event_done();
            e = cell_event_next();
            continue;
        }
        if (e->kind != SYS_EVENT_MESSAGE) {
            fail("an event that is not a message");
        }
        if (e->endpoint == (uint64_t)boot_cap) {
            boot_message(e);
        } else if (e->endpoint == (uint64_t)port) {
            if (e->size > sizeof standing - standing_len) {
                fail("bug: more of the port stood than the completion queue holds");
            }
            memcpy(standing + standing_len, e->payload, e->size);
            standing_len += e->size;
        } else {
            fail("a message on an endpoint the gateway does not hold");
        }
        cell_event_done();
        e = cell_event_next();
    }
    feed(standing, standing_len);
    standing_len = 0;
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = (int64_t)boot->boot_cap;
    if (boot_cap == 0) {
        fail("no boot endpoint: run with gateway=<this cell>");
    }
    for (;;) { /* Bound: HALT ends the run */
        home_turn();
        if (port_holds) { /* it came while home_turn served the home */
            port_holds = 0;
            memcpy(message, port_held, port_held_size);
            feed(message, port_held_size);
            continue;
        }
        if (port != 0 && !credit) {
            cell_msg_recv(port, 1); /* ready for the port's next message, pushed with the wait */
            credit = 1;
        }
        const struct sys_event* e = home_next();
        if (e == NULL) {
            continue; /* nothing stands on the queue any more: home_turn's pull, then a wait */
        }
        if (home_event(e)) {
            cell_event_done();
            continue;
        }
        if (e->kind != SYS_EVENT_MESSAGE) {
            fail("an event that is not a message");
        }
        if (e->endpoint == (uint64_t)boot_cap) {
            boot_message(e);
            cell_event_done();
            if (standing_wanted) {
                standing_wanted = 0;
                take_standing();
            }
        } else if (port != 0 && e->endpoint == (uint64_t)port) {
            credit = 0;           /* the pull is spent: nothing more from the port until the next */
            uint32_t n = e->size; /* a copy: a request to init waits for events after this one */
            memcpy(message, e->payload, n);
            cell_event_done();
            feed(message, n);
        } else {
            fail("a message on an endpoint the gateway does not hold");
        }
    }
}
