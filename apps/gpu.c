/* apps/gpu: the cell gpu= names (docs/m7.md 4; cell/gpu.h). It holds the
 * GPU ring and the GPU port's Channel, and relays: a client's frames onto
 * the ring under the client's stream number, vzrun's frames to the client
 * whose stream they name: the commands of Dawn's wire, the answer to a
 * stream's opening with the surface it was given, that surface's size
 * when it changes, and the screen's ticks
 * a client asks for. It reads no command: what a GPU_WIRE frame holds
 * is the client's and Dawn's business. So a client never learns whether
 * the GPU is behind a ring on a Mac or in the same machine.
 *
 * Init sends the ring, then the port's Channel with the number of clients,
 * then a CLIENT message per client with this cell's end of a Channel to it,
 * and a GONE when a client has ended. Init names a client by its cell's
 * index, which is a key here and no place: the client gets a place in
 * the table of GPU_STREAMS_MAX and its stream is the place plus one
 * (client_place). It asks for its queues in a
 * GPU_NOTE_QUEUE and gets both back, its own to write and this cell's to
 * read; from then on frames go through the two queues and the Channel
 * carries the notes that say how far each was written and read
 * (cell/gpu.h, "A client and the gpu cell").
 *
 * A client is held for untrusted, as vzrun is. A client whose note, index
 * or frame is not one loses its stream: vzrun is told GPU_CLOSE, the
 * client GPU_GONE when its queue has room, or in a note when it has no
 * queue yet, and nothing more of its is taken. The others go on. A place
 * stays reserved until init reports the end and the host echoes GPU_CLOSE.
 * Earlier frames have then all been drained. If every place is held, a
 * new client is refused with a line: a note says so to a client that waits
 * already, and one that has not sent yet finds the Channel closed
 * (client_named).
 *
 * A client init named may vouch for a cell init did not name here, as
 * the compositor does for a client of its own (cell/gpu.h,
 * GPU_NOTE_MINT): this cell makes the Channel, takes a place for its end
 * and sends the other where the note says (mint). Such a client is one
 * as any from then on, with two differences: it cannot vouch, and init
 * says nothing of its end, so this cell hears it as the Channel's close
 * (event), and its place is free when the host has echoed the close.
 *
 * One limit is stated and not cured here: the ring is one queue, so while
 * a client does not make room for a frame meant for it, the frames behind
 * it wait, whoever they are for; and once the queue from vzrun is nearly
 * full behind it and the ring toward vzrun has stayed full for STUCK_NS,
 * this cell sleeps until a note, so what other clients have queued for
 * vzrun waits as well. A client that takes what it is sent while it waits
 * for room, as cell/gpu.h asks, never causes it for long.
 *
 * A desktop GPU stays available between compositor incarnations. On a
 * finite test line it exits when the last expected client is gone, and
 * the last it made at a client's word.
 *   ./run.sh gpu=0 _build/apps/gpu.bin _build/tests/gpuclient.bin */
#include "cell/gpu.h"
#include "cell/cell.h"

#define SAY(s) cell_write(s, sizeof s - 1)
/* The credits this cell keeps out on the Channel of a client it made at
 * another's word (event): the notes of that client's it can be given
 * before its turn comes. One is enough to hear the Channel close, and
 * more bought nothing: with the credit asked again at each turn's end
 * (renew), a draw with its read back took as long with one, two and
 * eight, each inside the others' spread
 * (docs/measurements/ui-gpu-stream.md). */
#define MINT_CREDITS 1u
_Static_assert(MINT_CREDITS >= 1 && MINT_CREDITS <= SYS_CQ_ENTRIES, "a pull sv takes");
_Static_assert(GPU_STREAMS_MAX < SYS_CQ_ENTRIES, "a turn's pulls and a mint's fit one doorbell");

struct client {
    int64_t        send;       /* this cell's end of the Channel to it, SEND */
    int64_t        recv;       /* the same end, RECV, which its messages name */
    int64_t        their_mem;  /* its queue's handle, READ */
    int64_t        our_mem;    /* this cell's queue's handle */
    const uint8_t* theirs;     /* its queue; NULL until its GPU_NOTE_QUEUE */
    uint8_t*       ours;       /* this cell's queue toward it */
    uint32_t       their_head; /* its queue: written up to here, as it said */
    uint32_t       their_tail; /* read up to here */
    uint32_t       our_head;   /* ours: written up to here */
    uint32_t       our_tail;   /* read up to here, as it said */
    uint32_t       told_head;  /* what the last note to it said */
    uint32_t       told_tail;
    uint64_t       pending; /* the seq of a note it has not taken yet, or 0 */
    uint64_t       asked;   /* when a frame of its went onto the ring with none of */
                            /* vzrun's for it since, in ticks, or 0               */
    uint64_t answers;       /* frames of vzrun's for it that came after one of its */
    uint64_t waited;        /* and the ticks from that frame to each              */
    uint32_t cell;          /* its cell's index, as init names it */
    uint32_t name;          /* what its voucher calls it (GPU_NOTE_MINT), or 0 */
    uint8_t  voucher;       /* its voucher's place plus one: 0 for none or one that is gone */
    uint8_t  used;          /* this place is occupied or draining */
    uint8_t  open;          /* vzrun has a wire server for it */
    uint8_t  close_due;     /* a GPU_CLOSE for it waits for room in the ring */
    uint8_t  over;          /* its stream ended: nothing more is taken or given */
    uint8_t  unlisted;      /* init sent GONE, or never named it: not a closed Channel alone */
    uint8_t  close_count;   /* a protocol close and the final fence at most */
    uint8_t  closed;        /* host fence received, no old replies can follow */
    uint8_t  gone;          /* the cell ended, or closed its end */
    uint8_t  minted;        /* made at another client's word: init names it never */
    uint8_t  owed;          /* its notes taken since its credits were last asked for */
};

static struct client    clients[GPU_STREAMS_MAX]; /* by place: a stream's number minus one */
static int64_t          boot_cap, port;
static int64_t          expected = -1; /* clients init said will come */
static uint32_t         seen, ended;   /* clients init named, and those that are gone */
static int              desktop;       /* wait for init to name the next compositor */
static uint32_t         refused;       /* named with no place left: their GONEs are to come */
static uint32_t         mints;         /* clients made at another's word that are not gone */
static struct gpu_ring* ring;
static uint8_t*         to_host;
static const uint8_t*   to_cell;
static int              ready; /* vzrun said hello */
/* A frame taken from the ring that its client has no room for yet. */
static struct gpu_frame held_frame;
static int              held;
static int              waiting; /* it was tried and did not fit: counted once */
static uint8_t          held_payload[GPU_FRAME_MAX];
static uint8_t          payload[GPU_FRAME_MAX]; /* a client's frame on its way to the ring */
/* The ring had no room for a frame at this tail of vzrun's: nothing is
 * read from a client again until vzrun has taken something. */
static int      host_full;
static uint32_t host_full_tail;
static uint64_t frames_out, frames_in, notes, knocks, waits;

static void put_u64(uint64_t v) {
    char     out[20];
    uint64_t i = sizeof out;
    do {
        out[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(out + i, sizeof out - i);
}

static void say_stream(const struct client* c, const char* what) {
    uint64_t n = 0;
    while (what[n] != 0) {
        n++;
    }
    SAY("gpu: stream ");
    put_u64((uint64_t)(c - clients) + 1);
    SAY(": ");
    cell_write(what, n);
    SAY("\n");
}

static uint64_t ns(uint64_t ticks) {
    return ticks * 1000000000ull / cell_ticks_per_second();
}

/* A frame into this cell's queue toward a client: 1, or 0 when the queue
 * has no room for it now. */
static int give(struct client* c, const struct gpu_frame* f, const void* bytes) {
    int      bad;
    uint32_t next = gpu_frame_write(c->ours, c->our_head, c->our_tail, f, bytes, &bad);
    cell_assert(!bad); /* the tail was checked when the client said it */
    if (next == c->our_head) {
        return 0;
    }
    c->our_head = next;
    return 1;
}

/* A note to a client, with the two capabilities and its slots' tags when
 * it is the one that carries the queues (cell/gpu.h). A send that fails
 * means the client's end is closed. */
static void client_gone(struct client* c);
static void send_note(
    struct client* c, uint32_t kind, uint32_t head, const int64_t* caps, uint64_t n) {
    struct gpu_note note = {
        .kind = kind, .head = head, .tail = c->their_tail, .stream = (uint32_t)(c - clients) + 1
    };
    cell_assert(n == 0 || n == 2);
    note.mine.tag = (uint8_t)(n == 2);
    note.theirs.tag = (uint8_t)(n == 2);
    int64_t r = cell_msg_send(c->send, &note, sizeof note, caps, n, 0);
    if (r < 0) {
        for (uint64_t i = 0; i < n; i++) { /* they did not move */
            (void)cell_cap_drop(caps[i]);
        }
        client_gone(c);
        return;
    }
    c->pending = (uint64_t)r;
    notes++;
}

/* The note that says where the two queues stand, if one is due and none
 * is under way (cell/gpu.h). */
static void tell(struct client* c) {
    if (c->gone || c->ours == NULL || c->pending != 0) {
        return;
    }
    if (c->our_head == c->told_head && c->their_tail - c->told_tail < GPU_NOTE_TAIL) {
        return;
    }
    c->told_head = c->our_head;
    c->told_tail = c->their_tail;
    send_note(c, GPU_NOTE_MOVED, c->our_head, NULL, 0);
}

/* A client's stream is over, by this cell's judgement, with the reason
 * the client is told, or by vzrun's or the client's own end, with reason
 * 0: there is nothing to tell. vzrun is told when it has a server for the
 * stream. The client is told in its queue when that has room, or, when it
 * has no queues yet, in a note, the one this cell sends it. Nothing more
 * of the client's is taken. */
static void end_stream(struct client* c, uint32_t reason, const char* why) {
    if (c->over) {
        return;
    }
    c->over = 1;
    c->close_due = c->open;
    c->open = 0;
    say_stream(c, why);
    if (reason == 0 || c->gone) {
        return;
    }
    if (c->ours == NULL) {
        send_note(c, GPU_NOTE_REFUSED, reason, NULL, 0);
        return;
    }
    struct gpu_frame f = {
        .size = sizeof(struct gpu_gone), .kind = GPU_GONE, .stream = (uint16_t)(c - clients + 1)
    };
    struct gpu_gone g = { .reason = reason, .pad = 0 };
    (void)give(c, &f, &g);
}

static void client_gone(struct client* c) {
    if (c->gone) {
        return;
    }
    if (c->answers != 0) { /* the stream's round trips as seen from here */
        SAY("gpu: stream ");
        put_u64((uint64_t)(c - clients) + 1);
        SAY(": ");
        put_u64(c->answers);
        SAY(" of vzrun's frames came after one of its client's, ");
        put_u64(ns(c->waited / c->answers));
        SAY(" ns after it went onto the ring on average\n");
    }
    end_stream(c, 0, "its client is gone");
    c->close_due = 1; /* fence even a stream the host has already closed */
    c->gone = 1;
    for (uint32_t k = 0; k < GPU_STREAMS_MAX; k++) { /* its names go with it: the place */
        if (clients[k].voucher == c - clients + 1) { /* may be another client's next    */
            clients[k].voucher = 0;
        }
    }
    if (c->minted) {
        mints--;
    } else {
        ended++;
    }
    (void)cell_cap_drop(c->send);
    (void)cell_cap_drop(c->recv);
    if (c->ours != NULL) { /* the queues: their mappings go with the handles */
        (void)cell_cap_drop(c->their_mem);
        (void)cell_cap_drop(c->our_mem);
        c->theirs = NULL;
        c->ours = NULL;
    }
}

/* vzrun closed the ring or wrote what is not a frame, or init's messages
 * are not the ones this cell is wired with: every client is told where
 * its queue has room, and this cell ends. */
static _Noreturn void fail(const char* why) {
    uint64_t n = 0;
    while (why[n] != 0) {
        n++;
    }
    SAY("gpu: FAILED: ");
    cell_write(why, n);
    SAY("\n");
    for (uint32_t k = 0; k < GPU_STREAMS_MAX; k++) {
        if (clients[k].used) {
            clients[k].open = 0; /* no GPU_CLOSE: nobody takes it */
            end_stream(&clients[k], GPU_GONE_PROTOCOL, "over with the ring");
            tell(&clients[k]);
        }
    }
    cell_exit(1);
}

/* ---- What arrives on the Channels ---------------------------------------- */

/* A client asked for its queues: this cell makes both, so that their
 * size is its own and not what a client says, maps the client's through
 * a READ clone and its own, and sends the client its queue to write and
 * a READ clone of the other. 0 when there is no memory for them. */
static int make_queues(struct client* c) {
    int64_t        caps[2]; /* the client's, READ and WRITE; this cell's, READ */
    int64_t        own = cell_mem_create(GPU_QUEUE);
    int64_t        mine = -1;
    const uint8_t* q = NULL;
    uint8_t*       o = NULL;
    caps[0] = cell_mem_create(GPU_QUEUE);
    caps[1] = own < 0 ? -1 : cell_cap_clone(own, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    if (caps[0] >= 0 && caps[1] >= 0) {
        mine = cell_cap_clone(caps[0], SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
        q = mine < 0 ? NULL : cell_mem_map(mine, NULL);
        o = q == NULL ? NULL : cell_mem_map(own, NULL);
    }
    if (o == NULL) {
        int64_t made[4] = { own, mine, caps[0], caps[1] };
        for (uint32_t i = 0; i < 4; i++) {
            if (made[i] >= 0) {
                (void)cell_cap_drop(made[i]);
            }
        }
        return 0;
    }
    c->their_mem = mine;
    c->our_mem = own;
    c->theirs = q;
    c->ours = o;
    send_note(c, GPU_NOTE_QUEUE, GPU_DAWN, caps, 2);
    return 1;
}

/* A client that init named vouches for another cell (cell/gpu.h,
 * GPU_NOTE_MINT), which waits on the Channel whose SEND end is reply. A
 * Channel is made as init makes a client's, depth 0 and each end as a
 * SEND and a RECV capability; this cell's end takes the highest free
 * place, so that a client init names later still finds the place of its
 * cell's index (client_place); the other end goes in a grant on reply.
 * The last free place is not taken: it is kept for a client init names.
 * A desktop's next compositor is named while the place of the one
 * before it, and the streams of that one's clients, are still closing,
 * and with every place theirs it would be refused. With no place to
 * take, or nothing to make the Channel from, the grant says so and
 * carries nothing. reply is dropped either way: the one
 * message is all it is for. A grant that did not go, its receiver gone
 * or its queue full, leaves nothing made. A TAKEN for one that is
 * pending names no handle, reply having left this cell's table
 * (cell/sys.h, SYS_EVENT_TAKEN), and event passes it over. The stream
 * is voucher's to show a texture of, under name (cell/gpu.h,
 * GPU_SHARE). */
static void mint(int64_t reply, const struct client* voucher, uint32_t name) {
    const uint32_t   both = SYS_RIGHT_SEND | SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE;
    struct gpu_grant g = { .reason = GPU_GONE_NO_SERVICE };
    struct client*   c = NULL;
    int64_t          far = -1;
    int64_t          near = -1;
    int64_t          made[4] = { -1, -1, -1, -1 }; /* this cell's SEND and RECV, the other end's */
    uint32_t         free = 0;
    for (uint32_t k = GPU_STREAMS_MAX; k > 0; k--) {
        if (!clients[k - 1].used) {
            c = free == 0 ? &clients[k - 1] : c;
            free++;
        }
    }
    if (free < 2) {
        c = NULL; /* the last is init's to give */
    }
    if (c != NULL) {
        near = cell_channel_create(0, both, both, &far);
    }
    if (near >= 0) {
        made[0] = cell_cap_clone(near, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
        made[1] = cell_cap_clone(near, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
        made[2] = cell_cap_clone(far, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE);
        made[3] = cell_cap_clone(far, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE);
        (void)cell_cap_drop(near);
        (void)cell_cap_drop(far);
    }
    int ok = made[0] >= 0 && made[1] >= 0 && made[2] >= 0 && made[3] >= 0;
    if (ok) {
        g.reason = 0;
        g.send.tag = 1;
        g.recv.tag = 1;
    }
    if (ok) {
        /* Counted on the new Channel before the other end is anyone's:
         * pushed, so that the grant's doorbell takes it first. Asked
         * after the grant, a note that came between would use no credit
         * and be given one back (renew). */
        cell_msg_recv(made[1], MINT_CREDITS);
    }
    int64_t r = cell_msg_send(reply, &g, sizeof g, ok ? &made[2] : NULL, ok ? 2 : 0, 0);
    (void)cell_cap_drop(reply);
    if (ok && r >= 0) {
        c->used = 1;
        c->minted = 1;
        c->unlisted = 1; /* init has no GONE for it: the close echo frees the place */
        c->voucher = (uint8_t)(voucher - clients + 1);
        c->name = name;
        c->send = made[0];
        c->recv = made[1];
        mints++;
        say_stream(c, "made for a cell its client vouches for");
        return;
    }
    for (uint32_t i = 0; i < 4; i++) { /* what was made and did not go */
        if (made[i] >= 0) {
            (void)cell_cap_drop(made[i]);
        }
    }
    if (c == NULL) {
        SAY("gpu: a stream for a vouched cell refused: no place but the one kept for a client init "
            "names\n");
    } else {
        SAY("gpu: a stream for a vouched cell was not made\n");
    }
}

/* A message on a client's Channel: a note. Its slots say what came with
 * it: nothing, or with a GPU_NOTE_MINT of a client init named the one
 * capability mint takes. */
static void note(struct client* c, const struct sys_event* e) {
    struct gpu_note n;
    int             ok = !c->over && e->size == sizeof n && e->ncaps <= 1;
    if (ok) {
        memcpy(&n, e->payload, sizeof n);
        ok = gpu_note_slots(&n) == (int)e->ncaps
          && (e->ncaps == 0 || (n.kind == GPU_NOTE_MINT && !c->minted));
    }
    if (ok && e->ncaps == 1) {
        mint((int64_t)e->caps[0], c, n.stream);
        return;
    }
    for (uint32_t i = 0; i < e->ncaps; i++) { /* what nobody asked for */
        (void)cell_cap_drop((int64_t)e->caps[i]);
    }
    if (ok) {
        if (n.kind == GPU_NOTE_QUEUE) {
            ok = c->ours == NULL;
            if (ok && !make_queues(c)) {
                end_stream(c, GPU_GONE_NO_SERVICE, "no memory for its queues");
            }
        } else if (n.kind == GPU_NOTE_MOVED) {
            /* Its head is judged when a frame is read at it; its tail may
             * not pass this cell's head nor go back. */
            ok = c->theirs != NULL && n.tail % 8 == 0
              && c->our_head - n.tail <= c->our_head - c->our_tail;
            if (ok) {
                c->their_head = n.head;
                c->our_tail = n.tail;
            }
        } else {
            ok = 0;
        }
    }
    if (!ok) {
        end_stream(c, GPU_GONE_PROTOCOL, "a note of its client's that is not one: closed");
    }
}

/* The client currently named by init. After GONE the old stream may still
 * be draining while another cell incarnation uses the same cell index. */
static struct client* client_of(uint32_t cell) {
    for (uint32_t k = 0; k < GPU_STREAMS_MAX; k++) {
        if (clients[k].used && !clients[k].unlisted && clients[k].cell == cell) {
            return &clients[k];
        }
    }
    return NULL;
}

/* The place of a new client: its cell's index while the table has that
 * place free, so boot clients normally see their cell index plus one;
 * otherwise use the lowest free place. NULL when all places are held. */
static struct client* client_place(uint32_t cell) {
    if (cell < GPU_STREAMS_MAX && !clients[cell].used) {
        return &clients[cell];
    }
    for (uint32_t k = 0; k < GPU_STREAMS_MAX; k++) {
        if (!clients[k].used) {
            return &clients[k];
        }
    }
    return NULL;
}

/* Init named a client, with this cell's end of the Channel to it. With no
 * place left it is refused: the note that stands in place of the queues
 * (cell/gpu.h) is sent, this cell's end is dropped, and it counts as one
 * that came and went. Which of the two the client meets is a matter of
 * order. One that asked for its queues already and waits takes the note:
 * a standing receiver hears nothing of a close (docs/mailbox.md 2), so
 * the drop alone would leave it waiting for good. One that has not sent
 * yet, as when init names it before it runs, has its first send refused
 * with SYS_E_CLOSED and never reads the note. Either way it ends, and the
 * line here says why. */
static void client_named(uint32_t cell, int64_t send, int64_t recv) {
    struct client* c = client_place(cell);
    seen++;
    if (c == NULL) {
        struct gpu_note note = { .kind = GPU_NOTE_REFUSED, .head = GPU_GONE_NO_SERVICE };
        SAY("gpu: client cell ");
        put_u64(cell);
        SAY(" refused: every stream is occupied\n");
        (void)cell_msg_send(send, &note, sizeof note, NULL, 0, 0); /* fails: it is gone */
        (void)cell_cap_drop(send);
        (void)cell_cap_drop(recv);
        ended++;
        refused++;
        return;
    }
    c->used = 1;
    c->cell = cell;
    c->send = send;
    c->recv = recv;
}

/* Init's messages: the ring, the port with the number of clients, a
 * client, a client's end. */
static void boot_message(const struct sys_event* e) {
    struct sys_boot_message m;
    if (e->size != sizeof m || e->ncaps > 2) {
        fail("a boot message that is not init's: run with gpu=<this cell>");
    }
    memcpy(&m, e->payload, sizeof m);
    int64_t        cap = e->ncaps != 0 ? (int64_t)e->caps[0] : 0; /* CLIENT's: SEND, then RECV */
    struct client* c = client_of(m.cell); /* CLIENT, GONE: the client it names */
    if (m.kind == SYS_BOOT_GPU_RING && ring == NULL && cap != 0) {
        struct sys_mem_info info;
        uint8_t*            base = cell_mem_map(cap, &info);
        if (base == NULL || info.size != GPU_RING_SIZE
            || info.rights != (SYS_RIGHT_READ | SYS_RIGHT_WRITE))
        {
            fail("mapping the ring");
        }
        ring = (struct gpu_ring*)base;
        to_host = base + GPU_PIECE;
        to_cell = base + 2 * GPU_PIECE;
    } else if (m.kind == SYS_BOOT_GPU && port == 0 && cap != 0 && m.code >= 0) {
        port = cap;
        expected = m.code;
        desktop = (m.flags & GPU_BOOT_DESKTOP) != 0;
    } else if (m.kind == SYS_BOOT_CLIENT && c == NULL && e->ncaps == 2) {
        client_named(m.cell, cap, (int64_t)e->caps[1]);
    } else if (m.kind == SYS_BOOT_GONE && c != NULL && cap == 0) {
        client_gone(c);
        c->unlisted = 1;
        if (c->closed) {
            memset(c, 0, sizeof *c);
        }
        if (m.flags & GPU_GONE_FINAL) {
            desktop = 0;
        }
    } else if (m.kind == SYS_BOOT_GONE && refused != 0 && cap == 0) {
        refused--; /* of a client that got no place: nothing of its to end */
    } else {
        fail("a boot message the GPU's cell does not expect");
    }
}

/* An event of a client's Channel, the boot Channel's or the port's. A
 * client's end is heard two ways. Init says GONE of one it named
 * (boot_message). Of one made at a client's word nobody says anything, and
 * a cell that stands on a Channel is not told that it closed
 * (docs/mailbox.md 2 and 4): so this cell takes that client's notes by
 * credit, MINT_CREDITS out from before the client has its end (mint)
 * and one more for each note that came (renew), and the CLOSED its
 * credits become is the client's end. A credit asked after the close
 * becomes that CLOSED too. */
static void event(const struct sys_event* e) {
    struct client* c = NULL; /* a message names the RECV handle, a TAKEN the SEND one */
    for (uint32_t k = 0; k < GPU_STREAMS_MAX; k++) {
        if (clients[k].used && !clients[k].gone
            && ((int64_t)e->endpoint == clients[k].recv || (int64_t)e->endpoint == clients[k].send))
        {
            c = &clients[k];
        }
    }
    if (e->kind == SYS_EVENT_MESSAGE && (int64_t)e->endpoint == boot_cap) {
        boot_message(e);
    } else if (e->kind == SYS_EVENT_MESSAGE && port != 0 && (int64_t)e->endpoint == port) {
        /* a knock of vzrun's: it says only "look" */
    } else if (e->kind == SYS_EVENT_MESSAGE && c != NULL) {
        note(c, e);
        if (c->minted && c->owed < MINT_CREDITS) {
            c->owed++; /* the credit the note used: renew asks for it again */
        }
    } else if (e->kind == SYS_EVENT_TAKEN && c != NULL) {
        uint64_t seq;
        memcpy(&seq, e->payload, sizeof seq);
        if (seq == c->pending) {
            c->pending = 0;
        }
    } else if (e->kind == SYS_EVENT_CLOSED && c != NULL) {
        client_gone(c);
    } else if (e->kind == SYS_EVENT_MESSAGE) { /* of a client that is gone */
        for (uint32_t i = 0; i < e->ncaps; i++) {
            (void)cell_cap_drop((int64_t)e->caps[i]);
        }
    }
}

/* The credits the notes of this turn used, asked for again: one pull a
 * client, for as many notes as came from it, so that what is out on its
 * Channel is MINT_CREDITS again and never more than was asked for
 * first. Past SYS_CQ_ENTRIES on an endpoint sv refuses a pull, and the
 * runtime ends this cell for a refused one (cell/hcall.c,
 * cell_ring_doorbell). The doorbell is rung at once, so that the
 * client's next note finds its credit: a turn of this cell that only
 * reads and spins makes no call, and a pull left for the next one that
 * does kept that note waiting, 50 us on a draw with its read back
 * (docs/measurements/ui-gpu-stream.md). It also keeps the pulls pushed
 * between two doorbells, of which the runtime holds SYS_CQ_ENTRIES at
 * the most, to one turn's, GPU_STREAMS_MAX at the most, whatever
 * MINT_CREDITS is. */
static void renew(void) {
    uint32_t pulls = 0;
    for (uint32_t k = 0; k < GPU_STREAMS_MAX; k++) {
        struct client* c = &clients[k];
        if (c->used && c->minted && !c->gone && c->owed != 0) {
            cell_msg_recv(c->recv, c->owed);
            c->owed = 0;
            pulls++;
        }
    }
    if (pulls != 0) {
        cell_ring_doorbell();
    }
}

/* ---- The relay ----------------------------------------------------------- */

/* Is the frame held for a client that no longer gets one? Its stream may
 * have ended since to_clients last tried it, and then there is nothing to
 * wait for: the next turn drops it. */
static int held_for_nobody(void) {
    if (!held) {
        return 0;
    }
    const struct client* c = &clients[held_frame.stream - 1]; /* a stream to_clients judged */
    return c->over || c->ours == NULL;
}

static void knock(void) {
    if (gpu_knock(&ring->to_host)) {
        if (cell_msg_send(port, "k", 1, NULL, 0, 0) != 0) {
            fail("the knock on the GPU port");
        }
        knocks++;
    }
}

/* A frame onto the ring: 1, or 0 when it has no room now, which is
 * remembered until vzrun has taken something. */
static int put_host(const struct gpu_frame* f, const void* bytes) {
    int r = gpu_put(to_host, &ring->to_host, f, bytes);
    if (r == GPU_BAD) {
        fail("an index of vzrun's that is not one");
    }
    if (r == 0) {
        host_full = 1;
        host_full_tail = gpu_load(&ring->to_host.tail);
    }
    return r;
}

/* A GPU_SHARE of c's that shows a picture names whose by the name c gave
 * the stream it vouched for: the stream's number goes in the name's
 * place, or GPU_SHARE_NOBODY when c has no such stream, as when its
 * client has just gone. So c shows a texture of a cell it vouched for
 * and of no other, and vzrun is told streams alone. */
static void share_from(const struct client* c, uint8_t* bytes) {
    struct gpu_share s;
    memcpy(&s, bytes, sizeof s);
    if (s.from == 0) {
        return;
    }
    uint32_t from = GPU_SHARE_NOBODY;
    for (uint32_t k = GPU_STREAMS_MAX; k > 0; k--) {
        const struct client* w = &clients[k - 1];
        if (w->used && !w->gone && w->voucher == c - clients + 1 && w->name == s.from) {
            from = k;
        }
    }
    s.from = from;
    memcpy(bytes, &s, sizeof s);
}

/* One frame of a client's onto the ring, under its stream number: 1 when
 * one moved. The first has to be its GPU_OPEN, the rest GPU_WIRE, a
 * GPU_VSYNC, which has no payload, a GPU_SHARE or a GPU_PRESENT. */
static int from_client(struct client* c) {
    struct gpu_frame f;
    int              bad;
    if (c->over || c->theirs == NULL) {
        return 0;
    }
    uint32_t next = gpu_frame_read(
        c->theirs, c->their_tail, c->their_head, &f, payload, sizeof payload, &bad);
    if (!bad && next == c->their_tail) {
        return 0;
    }
    int is_open = f.kind == GPU_OPEN && f.size == sizeof(struct gpu_open);
    int is_share = f.kind == GPU_SHARE && f.size == sizeof(struct gpu_share);
    int is_more = f.kind == GPU_WIRE || (f.kind == GPU_VSYNC && f.size == 0) || is_share
               || (f.kind == GPU_PRESENT && f.size == sizeof(struct gpu_present));
    if (bad || (c->open ? !is_more : !is_open)) {
        end_stream(
            c, GPU_GONE_PROTOCOL, "a frame or an index of its client's that is not one: closed");
        return 0;
    }
    f.stream = (uint16_t)(c - clients + 1);
    if (is_share) { /* of an open stream: the first frame is its GPU_OPEN */
        share_from(c, payload);
    }
    if (!put_host(&f, payload)) {
        return 0; /* it stays in the client's queue */
    }
    c->their_tail = next;
    c->open = 1;
    frames_out++;
    if (c->asked == 0) {
        c->asked = cell_ticks();
    }
    return 1;
}

/* The closes that are due, then one frame of each client, onto the ring:
 * how many moved. One frame each, so that no client's stream of frames
 * keeps this cell from the others or from what vzrun sends, and the turn
 * starts after the client that last moved one: when the ring is full, the
 * room vzrun makes goes to each in turn and not to the lowest place. A
 * frame the ring has no room for ends the turn, so that a large one is
 * not passed by small ones for good. */
static uint32_t to_ring(void) {
    static uint32_t first; /* the place the next turn starts at */
    uint32_t        moved = 0;
    if (host_full && gpu_load(&ring->to_host.tail) == host_full_tail) {
        return 0;
    }
    host_full = 0;
    for (uint32_t k = 0; k < GPU_STREAMS_MAX && !host_full; k++) {
        struct gpu_frame f = { .size = 0, .kind = GPU_CLOSE, .stream = (uint16_t)(k + 1) };
        if (clients[k].close_due && put_host(&f, NULL)) {
            clients[k].close_due = 0;
            clients[k].close_count++;
            moved++;
        }
    }
    uint32_t start = first;
    for (uint32_t i = 0; i < GPU_STREAMS_MAX && !host_full; i++) {
        uint32_t k = (start + i) % GPU_STREAMS_MAX;
        if (clients[k].used && from_client(&clients[k])) {
            first = (k + 1) % GPU_STREAMS_MAX;
            moved++;
        }
    }
    if (moved != 0) {
        knock();
    }
    return moved;
}

/* vzrun's frames to the clients they name, until the ring is empty, a
 * client has no room for its frame, or TURN_FRAMES were taken, so that
 * the clients get their turn: how many moved. A frame for a stream that
 * is over was on its way when it ended, and is dropped. */
#define TURN_FRAMES 64u
static uint32_t to_clients(void) {
    uint32_t moved = 0;
    for (uint32_t taken = 0; taken < TURN_FRAMES; taken++) {
        if (!held) {
            int r = gpu_get(
                to_cell, &ring->to_cell, &held_frame, held_payload, sizeof held_payload);
            if (r == GPU_BAD) {
                fail("a frame or an index of vzrun's that is not one");
            }
            if (r == 0) {
                if (gpu_load(&ring->hello.closed) != 0
                    && gpu_load(&ring->to_cell.head) == ring->to_cell.tail)
                {
                    fail("vzrun closed the ring");
                }
                return moved;
            }
            held = 1;
        }
        const struct gpu_frame* f = &held_frame;
        int                     is_gone = f->kind == GPU_GONE && f->size == sizeof(struct gpu_gone);
        int                     is_surface = (f->kind == GPU_OPEN || f->kind == GPU_SURFACE)
                                          && f->size == sizeof(struct gpu_surface);
        int                     close_echo = f->kind == GPU_CLOSE && f->size == 0;
        int is_one = f->kind == GPU_WIRE || close_echo || is_gone || is_surface
                  || (f->kind == GPU_VSYNC && f->size == sizeof(struct gpu_vsync))
                  || (f->kind == GPU_PRESENT && f->size == 0);
        if (f->stream == 0 || f->stream > GPU_STREAMS_MAX || !is_one) {
            fail(is_gone ? "vzrun ended the ring's use" : "a frame of vzrun's that is not one");
        }
        struct client* c = &clients[f->stream - 1];
        if (close_echo) {
            if (!c->used || c->close_count == 0) {
                fail("unexpected stream close echo");
            }
            c->close_count--;
            c->closed = c->gone && !c->close_due && c->close_count == 0;
            if (c->closed && c->unlisted) {
                memset(c, 0, sizeof *c);
            }
        } else if (c->used && !c->over && c->ours != NULL) {
            if (!give(c, f, held_payload)) {
                waits += !waiting;
                waiting = 1;
                return moved; /* held until the client says it has read on */
            }
            if (is_gone) {
                c->open = 0; /* vzrun dropped its server: no GPU_CLOSE */
                end_stream(c, 0, "vzrun ended it");
            }
            if (c->asked != 0) {
                c->waited += cell_ticks() - c->asked;
                c->answers++;
                c->asked = 0;
            }
            frames_in++;
        }
        held = 0;
        waiting = 0;
        moved++;
    }
    return moved;
}

/* How long the ring toward vzrun may stay full, with a frame held and
 * nothing moving, before this cell sleeps instead of looking again: long
 * against what vzrun takes for a frame when it is not waiting itself. */
#define STUCK_NS 10000000ull

static _Noreturn void leave(void) {
    SAY("gpu: no client left: ");
    put_u64(frames_out);
    SAY(" frames to vzrun, ");
    put_u64(frames_in);
    SAY(" to clients, ");
    put_u64(notes);
    SAY(" notes, ");
    put_u64(knocks);
    SAY(" knocks; ");
    put_u64(waits);
    SAY(" frames waited for a client's room\n");
    cell_exit(0);
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = (int64_t)boot->boot_cap;
    if (boot_cap == 0) {
        fail("no boot Channel: run with gpu=<this cell>");
    }
    uint64_t start = cell_ticks();
    for (;;) { /* Bound: the clients' ends */
        const struct sys_event* e;
        while ((e = cell_event_next()) != NULL) { /* Bound: the completion queue */
            event(e);
            cell_event_done();
        }
        renew();
        if (!ready) {
            if (ring == NULL || port == 0 || gpu_load(&ring->hello.magic) != GPU_MAGIC) {
                (void)cell_wait(); /* init's messages, then vzrun's knock for the hello */
                continue;
            }
            if (ring->hello.version != GPU_VERSION || ring->hello.dawn != GPU_DAWN) {
                fail("a ring of another version");
            }
            ready = 1;
            SAY("gpu: the ring is mapped and vzrun said hello: ");
            put_u64((uint64_t)expected);
            SAY(" clients\n");
        }
        uint32_t moved = to_clients() + to_ring();
        uint32_t closes = 0;
        for (uint32_t k = 0; k < GPU_STREAMS_MAX; k++) {
            if (clients[k].used) {
                tell(&clients[k]);
                closes += clients[k].close_due;
            }
        }
        if (!desktop && seen >= (uint64_t)expected && ended == seen && mints == 0 && closes == 0) {
            leave();
        }
        /* Work, or a held frame whose stream ended during this turn: go
         * round. The ring full of what vzrun has yet to take, which no
         * event announces: look again, but not without end. When a frame
         * is held for a client, the queue from vzrun may have no room for
         * vzrun's next, and nothing has moved for STUCK_NS, vzrun is
         * taken to be waiting for this cell, which waits for the client:
         * looking again would spin for as long as the client takes. Else
         * spin for a while, and then sleep until a client's note, init's
         * message or vzrun's knock; with a frame held, only a note helps,
         * and vzrun need not knock. */
        if (moved != 0) {
            start = cell_ticks();
        }
        uint64_t idle_ns = ns(cell_ticks() - start);
        uint32_t from_vzrun = gpu_load(&ring->to_cell.head) - ring->to_cell.tail;
        int      stuck =
            held && GPU_QUEUE - from_vzrun < gpu_frame_bytes(GPU_FRAME_MAX) && idle_ns >= STUCK_NS;
        if (moved != 0 || held_for_nobody() || (host_full && !stuck) || idle_ns < GPU_SPIN_NS) {
            continue;
        }
        if (held || gpu_sleep(&ring->to_cell)) {
            if (held || gpu_load(&ring->hello.closed) == 0) {
                (void)cell_wait();
            }
            if (!held) {
                gpu_wake(&ring->to_cell);
            }
        }
        start = cell_ticks();
    }
}
