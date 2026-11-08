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

#define SAY(s) cell_write(s, sizeof s - 1)

static int64_t          port;    /* the Channel whose peer is the port, from AGENT */
static int64_t          system_; /* the System, from SYSTEM */
static int64_t          input;   /* the Input with WRITE, from INPUT */
static struct sys_input records[SYS_INPUT_WRITE_MAX];
static uint8_t          buf[sizeof(struct agent_header) + AGENT_RECORD_MAX];
static uint64_t         have; /* bytes of the record being assembled */
static uint64_t         skip; /* bytes of a refused payload still to drop */
static uint64_t         records_taken;
static uint64_t         errors;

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

/* A record to the port: the header and the payload, in messages of at
 * most SYS_MSG_MAX bytes, which sv writes out in order. */
static void send(uint32_t type, const void* payload, uint32_t size) {
    struct agent_header h = { .type = type, .size = size };
    if (cell_msg_send(port, &h, sizeof h, 0, 0) != 0) {
        fail("a send to the port");
    }
    const uint8_t* p = payload;
    while (size != 0) { /* Bound: size shrinks by a message each turn */
        uint32_t n = size < SYS_MSG_MAX ? size : SYS_MSG_MAX;
        if (cell_msg_send(port, p, n, 0, 0) != 0) {
            fail("a send to the port");
        }
        p += n;
        size -= n;
    }
}

static void error(const struct agent_header* request, uint32_t reason) {
    struct agent_error e;
    memset(&e, 0, sizeof e);
    e.request = *request;
    e.reason = reason;
    errors++;
    send(AGENT_ERROR, &e, sizeof e);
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
            SAY(" refused\n");
            struct agent_done d = { .type = AGENT_HALT, .reserved = 0, .result = 0 };
            send(AGENT_DONE, &d, sizeof d);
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
            continue;
        }
        if (have >= sizeof *h && have == sizeof *h + h->size) {
            record(h, buf + sizeof *h);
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
        case SYS_BOOT_AGENT:  port = (int64_t)e->cap; break;
        case SYS_BOOT_SYSTEM: system_ = (int64_t)e->cap; break;
        case SYS_BOOT_INPUT:  input = (int64_t)e->cap; break;
        case SYS_BOOT_EXITED: {
            struct agent_exited x;
            memset(&x, 0, sizeof x);
            x.cell = m.cell;
            x.fault = (m.flags & SYS_BOOT_EXITED_FAULT) != 0;
            x.code = m.code;
            memcpy(x.name, m.path, sizeof x.name);
            send(AGENT_EXITED, &x, sizeof x);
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
