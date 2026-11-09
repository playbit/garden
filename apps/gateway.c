/* apps/gateway: the agent's body in Garden (docs/m6.md 3). It holds a
 * Channel whose peer is the agent port and the System, both from messages
 * on its boot endpoint, and serves the records that come over the port:
 * a PING is answered with a PONG, INPUT records go to the Input, a LOAD
 * starts a cell from the image it carries and a STOP ends one, a HALT ends
 * the run, anything else is an ERROR; a cell's end comes back unasked as
 * EXITED. The port is a byte stream, so records are reassembled from the
 * messages they arrive in, and a record too long to hold is skipped after
 * its ERROR. Nothing on the port is trusted: every size is checked.
 *   ./run.sh agent=1 gateway=0 _build/apps/gateway.bin, then
 *   _build/garden ping */
#include "cell/agent.h"
#include "cell/cell.h"
#include "cell/scene.h"

#define SAY(s) cell_write(s, sizeof s - 1)

static int64_t                         port;    /* the Channel whose peer is the port, from AGENT */
static int64_t                         system_; /* the System, from SYSTEM */
static int64_t                         input;   /* the Input with WRITE, from INPUT */
static struct sys_input                records[SYS_INPUT_WRITE_MAX];
static const struct scene_tree_header* tree; /* the tree object, READ, from TREE; NULL for none */
static uint8_t  inspect_buf[16384]; /* 8 cells, or a table's 256 capabilities, or 256 spaces */
static uint8_t  tree_copy[SYS_TREE_SIZE] __attribute__((aligned(8)));
static uint8_t  buf[sizeof(struct agent_header) + AGENT_RECORD_MAX];
static uint64_t have; /* bytes of the record being assembled */
static uint64_t skip; /* bytes of a refused payload still to drop */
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

/* INSPECT of what, and its records to the port, then DONE with the count. */
static void inspect(
    uint32_t request, uint64_t what, uint64_t which, uint32_t reply, uint64_t size) {
    uint64_t t0 = cell_ticks();
    int64_t  n = hcall(
        SYS_OP_INSPECT,
        (uint64_t)system_,
        (uint64_t)inspect_buf,
        sizeof inspect_buf,
        what,
        which,
        0);
    uint64_t t = cell_ticks() - t0;
    if (inspect_calls == 0 || t < inspect_min) {
        inspect_min = t;
    }
    if (t > inspect_max) {
        inspect_max = t;
    }
    inspect_sum += t;
    inspect_calls++;
    for (int64_t i = 0; i < n; i++) { /* Bound: the records that fit the buffer */
        send(reply, inspect_buf + (uint64_t)i * size, (uint32_t)size);
    }
    struct agent_done d = { .type = request, .reserved = 0, .result = n };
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
        case AGENT_LOAD: {
            struct agent_load l;
            if (h->size < sizeof l) {
                error(h, AGENT_E_SIZE);
                return;
            }
            memcpy(&l, payload, sizeof l);
            uint64_t n = 0;
            while (n < sizeof l.name && l.name[n] != 0) { /* Bound: the name */
                n++;
            }
            if (n == 0 || n == sizeof l.name || l.size == 0 || h->size != sizeof l + l.size) {
                error(h, AGENT_E_SIZE);
                return;
            }
            records_taken++;
            uint64_t          pages = (l.size + SYS_PAGE_SIZE - 1) / SYS_PAGE_SIZE * SYS_PAGE_SIZE;
            int64_t           mem = cell_mem_create(pages);
            struct agent_done d = { .type = AGENT_LOAD, .reserved = 0, .result = mem };
            if (mem > 0) {
                uint8_t* image = cell_mem_map(mem, NULL);
                if (image == NULL) {
                    fail("MEM_MAP of an image");
                }
                memcpy(image, payload + sizeof l, l.size);
                d.result = hcall(
                    SYS_OP_CELL_START,
                    (uint64_t)system_,
                    (uint64_t)mem,
                    l.size,
                    (uint64_t)l.name,
                    l.flags,
                    0);
                if (cell_cap_drop(mem) != 0) {
                    fail("CAP_DROP of an image");
                }
            }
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
            struct agent_done d = { .type = AGENT_STOP, .reserved = 0 };
            d.result = hcall(SYS_OP_CELL_STOP, (uint64_t)system_, cell, 0, 0, 0, 0);
            send(AGENT_DONE, &d, sizeof d);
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
                inspect(
                    AGENT_CELLS, SYS_INSPECT_CELLS, 0, AGENT_CELL, sizeof(struct sys_inspect_cell));
            } else if (h->type == AGENT_SPACES) {
                inspect(
                    AGENT_SPACES,
                    SYS_INSPECT_SPACES,
                    0,
                    AGENT_SPACE,
                    sizeof(struct sys_inspect_space));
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
            inspect(AGENT_CAPS, SYS_INSPECT_CAPS, cell, AGENT_CAP, sizeof(struct sys_inspect_cap));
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
            hcall(SYS_OP_HALT, (uint64_t)system_, 0, 0, 0, 0, 0);
            fail("HALT returned");
        }
        default: error(h, AGENT_E_TYPE); return;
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
        fail("a message on the boot endpoint that is not sv's: run with gateway=<this cell>");
    }
    memcpy(&m, e->payload, sizeof m);
    switch (m.kind) {
        case SYS_BOOT_AGENT:  port = (int64_t)e->caps[0]; break;
        case SYS_BOOT_SYSTEM: system_ = (int64_t)e->caps[0]; break;
        case SYS_BOOT_INPUT:  input = (int64_t)e->caps[0]; break;
        case SYS_BOOT_TREE:
            tree = cell_mem_map((int64_t)e->caps[0], NULL);
            if (tree == NULL) {
                fail("MEM_MAP of the tree object");
            }
            return;
        case SYS_BOOT_EXITED: {
            struct agent_exited x;
            memset(&x, 0, sizeof x);
            x.cell = m.cell;
            x.fault = (m.flags & SYS_BOOT_EXITED_FAULT) != 0;
            x.code = m.code;
            memcpy(x.name, m.path, sizeof x.name);
            send(AGENT_EXITED, &x, sizeof x);
            flush();
            return;
        }
        default: fail("a boot message the gateway does not expect");
    }
    if (port != 0 && system_ != 0 && input != 0) {
        SAY("gateway: the agent port, the System and the Input are held\n");
    }
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t boot_cap = (int64_t)boot->boot_cap;
    if (boot_cap == 0) {
        fail("no boot endpoint: run with gateway=<this cell>");
    }
    for (;;) { /* Bound: HALT ends the run */
        const struct sys_event* e = cell_event_wait();
        do {
            if (e->kind != SYS_EVENT_MESSAGE) {
                fail("an event that is not a message");
            }
            if (e->endpoint == (uint64_t)boot_cap) {
                boot_message(e);
            } else if (port != 0 && e->endpoint == (uint64_t)port) {
                feed(e->payload, e->size);
            } else {
                fail("a message on an endpoint the gateway does not hold");
            }
            cell_event_done();
            e = cell_event_next();
        } while (e != NULL);
    }
}
