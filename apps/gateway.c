/* apps/gateway: the agent's body in Garden (docs/m6.md 3). It holds a
 * Channel whose peer is the agent port, the System with READ, the Input
 * with WRITE and a Channel to init, all from messages init sends on its
 * boot endpoint, and serves the records that come over the port: a PING
 * is answered with a PONG, INPUT records go to the Input, the binary
 * cache's records (PUSH, START by hash, PIN, UNPIN, BINARIES, COLLECT), the
 * boot space's (STAGE, ACTIVATE, GOOD, ROOTS) and a STOP are asked of
 * init, a HALT asks init to end the run (cell/init.h), a SOURCE is an
 * operation on the source graph, asked of the source cell (cell/source.h),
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
 * on the port is trusted: every size is checked.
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
 * are. 16 MiB that most runs never use, and that the host backs only
 * where a SHOT wrote it: nothing touches .bss at the start
 * (cell/cell.ld). */
static uint8_t shot[sizeof(struct sys_inspect_display) + AGENT_SHOT_MAX]
    __attribute__((aligned(8)));
static struct agent_rect shot_rect; /* h is the rows taken: 0 for none */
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

static void flush(void) {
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

/* A record: its header, then its payload. */
static void send(uint32_t type, const void* payload, uint32_t size) {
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
 * header after; three tries, then SYS_E_FULL. A frame of zero on every
 * try is a compositor that has not drawn yet: an empty tree. */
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
    if (unwritten == 3) {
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
        if (e->kind != SYS_EVENT_MESSAGE) {
            fail("an event that is not a message");
        }
        if (e->endpoint == (uint64_t)init) {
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

static int64_t ask(uint32_t kind, uint64_t cell) {
    struct init_request q;
    struct init_reply   r;
    memset(&q, 0, sizeof q);
    q.kind = kind;
    q.cell = cell;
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
    int64_t n = hcall(
        SYS_OP_INSPECT, (uint64_t)system_, (uint64_t)shot, sizeof shot, SYS_INSPECT_DISPLAY, 0, 0);
    memcpy(&t->display, shot, sizeof t->display);
    if (n == 0 && r->x == 0 && r->y == 0 && r->w == 0 && r->h == 0) {
        if (t->display.w > UINT16_MAX || t->display.h > UINT16_MAX) {
            n = SYS_E_FULL;
        }
        r->w = (uint16_t)t->display.w;
        r->h = (uint16_t)t->display.h;
    }
    if (n == 0) {
        n = hcall(
            SYS_OP_INSPECT,
            (uint64_t)system_,
            (uint64_t)shot,
            sizeof shot,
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
            || h.pitch < (uint64_t)h.w * 4 || (uint64_t)h.pitch * h.h > SCENE_PICTURE_MAX)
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
        uint64_t row = (uint64_t)r->w * 4;
        if (row * r->h > AGENT_SHOT_MAX) {
            return SYS_E_FULL;
        }
        uint8_t*       to = shot + sizeof(struct sys_inspect_display);
        const uint8_t* from =
            base + SCENE_PICTURE_ROWS + (uint64_t)r->y * h.pitch + (uint64_t)r->x * 4;
        for (uint32_t k = 0; k < r->h; k++) { /* Bound: the rectangle's rows */
            memcpy(to + k * row, from + (uint64_t)k * h.pitch, row);
        }
        __asm__ volatile("dmb ish" ::: "memory");
        if (p->frame == h.frame) {
            memset(&t->display, 0, sizeof t->display);
            t->display.w = h.w;
            t->display.h = h.h;
            t->display.frame = h.frame;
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
    shot_rect.h = 0;
    const struct scene_picture* p =
        tree != NULL ? (const struct scene_picture*)((const uint8_t*)tree + SCENE_PICTURE) : NULL;
    int64_t n = p != NULL && p->w != 0 ? shot_picture(&r, &t) : shot_display(&r, &t);
    if (n < 0) {
        done(AGENT_SHOT, n);
        return;
    }
    t.rect = r;
    t.rect.h = (uint16_t)n;
    shot_rect = t.rect;
    send(AGENT_SHOT_TAKEN, &t, sizeof t);
    done(AGENT_SHOT, n);
}

/* ROWS: rows of the shot kept, as one PIXELS. */
static void shot_rows(struct agent_rows r) {
    uint64_t row = (uint64_t)shot_rect.w * 4;
    if (r.rows == 0 || r.first >= shot_rect.h || r.rows > shot_rect.h - r.first) {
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
        clone = cell_cap_clone(transfer_mem, SYS_RIGHT_READ);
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
                       || (h.type == AGENT_SOURCE_BASE && h.size == SHA256_SIZE));
        if (!ok) {
            return 0;
        }
        put(&h, sizeof h);
        put(source_answers + at + sizeof h, h.size);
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
    done(AGENT_SOURCE, r);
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
            clone = cell_cap_clone(transfer_mem, SYS_RIGHT_READ);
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
    q.kind = h->type == AGENT_START ? INIT_START : h->type == AGENT_PIN ? INIT_PIN : INIT_UNPIN;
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
        done(AGENT_COLLECT, ask(INIT_COLLECT, 0));
    } else if (h->type >= AGENT_STAGE && h->type <= AGENT_ROOTS) {
        boot_ask(h, payload);
    } else {
        cache_ask(h, payload);
    }
    return 1;
}

/* One whole record. */
static void record(const struct agent_header* h, const uint8_t* payload) {
    switch (h->type) {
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
        case AGENT_STOP: {
            if (h->size != sizeof(uint32_t)) {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            uint32_t cell;
            memcpy(&cell, payload, sizeof cell);
            done(AGENT_STOP, ask(INIT_STOP, cell));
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
            SAY("\n");
            struct agent_done d = { .type = AGENT_HALT, .reserved = 0, .result = 0 };
            send(AGENT_DONE, &d, sizeof d);
            flush(); /* the DONE reaches the agent before the run ends */
            (void)ask(INIT_HALT, 0);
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
        default:
            if (!cache_record(h, payload)) {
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

static void boot_message(const struct sys_event* e) {
    struct sys_boot_message m;
    if (e->size != sizeof m) {
        fail("a message on the boot endpoint that is not init's: run with gateway=<this cell>");
    }
    memcpy(&m, e->payload, sizeof m);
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
        case SYS_BOOT_SYSTEM: system_ = (int64_t)e->caps[0]; break;
        case SYS_BOOT_INPUT:  input = (int64_t)e->caps[0]; break;
        case SYS_BOOT_INIT:   init = (int64_t)e->caps[0]; return;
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
        case SYS_BOOT_EXITED: {
            struct agent_exited x;
            memset(&x, 0, sizeof x);
            x.cell = m.cell;
            x.flags = ((m.flags & SYS_BOOT_EXITED_FAULT) != 0 ? AGENT_EXITED_FAULT : 0)
                    | ((m.flags & SYS_BOOT_EXITED_START) != 0 ? AGENT_EXITED_START : 0);
            x.code = m.code;
            memcpy(x.name, m.path, sizeof x.name);
            send(AGENT_EXITED, &x, sizeof x);
            flush();
            /* The source cell's end: a standing receiver hears no CLOSED
             * (docs/mailbox.md 2), so this is how a request waiting for
             * its answers learns that none will come. */
            if (source != 0 && m.cell == source_index) {
                if (cell_cap_drop(source) != 0) {
                    fail("CAP_DROP");
                }
                source = 0;
                source_ended = 1;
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
        if (port != 0 && !credit) {
            cell_msg_recv(port, 1); /* ready for the port's next message, pushed with the wait */
            credit = 1;
        }
        const struct sys_event* e = cell_event_wait();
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
