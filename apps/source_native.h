/* The compiler is a program of its own. Init starts the approved one with
 * only the immutable request and a reply channel. Source keeps the graph
 * readers and admits the result. */
extern const uint8_t sdk[], sdk_end[], page[], page_end[], target[];

/* writer is 0 or 1 from Source. With 2 the caller checks the program's
 * writer interface itself (tools/native-build.py). */
struct native_request {
    uint8_t           target[34], kind, writer;
    uint32_t          size, runtime, objects;
    struct build_link link;
    uint8_t           digest[32];
} __attribute__((packed));
_Static_assert(sizeof(struct native_request) == 104, "sys.compiler.guest request");

static void native_interface(struct checker* ck, struct native_request* r) {
    /* The checked program carries its own boot type, program key,
     * access rows and asset list. The G driver checks and links them.
     * A raw store has a separate writer grant from persistent roots. */
    r->kind = 1;
    if (ck->storage_count == 1) {
        r->writer = ck->raw_store != 0;
        for (uint32_t i = 0; i < ck->prog_count; i++)
            if (ck->defs[ck->prog[i]].kind == D_PERSIST)
                r->writer = 1;
    }
}

#ifdef NATIVE_CHECKED
    #include "tests/compiler/checked.h"
#else
/* Snapshot names before build_files reuses the graph workspace. */
static const char* const native_runtime[] = {
    "sys.runtime.memcmp", "sys.runtime.memcpy", "sys.runtime.memset"
};
static int native_roots(struct graph* g, const char* name, uint8_t roots[96]) {
    for (uint32_t i = 0; i < (name ? 1u : 3u); i++) {
        const char*    entry = name ? name : native_runtime[i];
        const uint8_t* id = graph_model_source(g, entry);
        if (!id) {
            out_printf(g->err, "source: missing definition %s\n", entry);
            return 2;
        }
        memcpy(roots + i * 32, id, 32);
    }
    return 0;
}

/* Independently check admission and direct requirements. Freeze the
 * three runtime exports together so shared definitions occur once. */
static int native_frozen(
    struct graph* g, const char* name, const uint8_t roots[96], struct native_request* r) {
    struct checker* ck = g->ck;
    if (name) {
        int status = prepare_program(ck, g->passes, name);
        if (status)
            return status;
        native_interface(ck, r);
        SAY("native: checking frozen application\n");
    } else {
        uint32_t exports[3];
        int      status = check_runtime(ck, g->passes, exports);
        if (status)
            return status;
    }
    struct share_inventory inv;
    uint32_t               count = name ? 1 : 3;
    if (share_source(g, roots, count, &inv) != SHARE_OK)
        return 2;
    emit_bytes(NULL, (const char*)roots, count * 32);
    for (uint32_t i = 0; i < inv.count; i++) {
        const struct share_entry* e = &inv.entries[i];
        const uint8_t*            data;
        if (share_lookup(g, e->hash, &data) != (int)e->size)
            return 2;
        emit_bytes(NULL, (const char*)&e->size, sizeof e->size);
        emit_bytes(NULL, (const char*)data, e->size);
    }
    return 0;
}
#endif

/* Have init start the compiler on this request. Both handles are gone
 * after this. The Cell, init's refusal, or 0. */
static int64_t native_start(int64_t mem, int64_t tx, uint64_t deadline) {
    int64_t peer = 0;
    int64_t mine = cell_channel_create(
        1, SYS_RIGHT_RECV, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER, &peer);
    struct sys_attachment caps[BUILD_JOB_CAPS] = {
        { (uint64_t)mem, SYS_RIGHT_READ | SYS_RIGHT_TRANSFER, SYS_CAP_MOVE },
        { (uint64_t)tx, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER, SYS_CAP_MOVE },
        { (uint64_t)peer, SYS_RIGHT_SEND, SYS_CAP_MOVE }
    };
    if (mine < 0
        || cell_msg_send_attached(build_jobs, NULL, 0, caps, BUILD_JOB_CAPS, SYS_MSG_NOW) < 0)
    {
        cell_cap_drop(mem);
        cell_cap_drop(tx);
        if (mine > 0) {
            cell_cap_drop(peer);
            cell_cap_drop(mine);
        }
        return 0;
    }
    cell_msg_recv(mine, 1);
    int64_t child = 0;
    bool    answered = false;
    while (!answered && build_now() < deadline) {
        uint32_t head = cell_event_head();
        for (uint32_t i = 0; !answered && i < SYS_CQ_ENTRIES; i++) {
            const struct sys_event* e = cell_event_peek(i);
            if (!e)
                break;
            if (e->endpoint != (uint64_t)mine)
                continue;
            int64_t status;
            answered = true;
            if (e->kind == SYS_EVENT_MESSAGE && e->size == sizeof status && e->ncaps == 1) {
                memcpy(&status, e->payload, sizeof status);
                if (!status) {
                    child = (int64_t)e->caps[0];
                    cell_event_remove(i);
                }
            } else if (e->kind == SYS_EVENT_MESSAGE && e->size == sizeof status && !e->ncaps)
                memcpy(&child, e->payload, sizeof child);
        }
        if (!answered && cell_wait_after(head, deadline) == SYS_E_FULL)
            break;
    }
    cancel_reply(mine); /* and any answer not taken */
    cell_cap_drop(mine);
    return child;
}

/* Take the compiler's binary as job_binary, or say why there is none. A
 * capability left on the queue goes with rx. */
static const char* native_reply(int64_t rx, int64_t child, uint64_t deadline) {
    /* Wait for the writer to end before reading the returned Memory. Ask the
     * Cell: init may have got the event if the compiler ended at once. */
    bool ended = false;
    while (build_now() < deadline) {
        uint32_t                head = cell_event_head();
        const struct sys_event* reply = NULL;
        uint32_t                at = 0;
        if (!ended) {
            int64_t r = hcall(SYS_OP_CELL_TAKE, (uint64_t)child, 0, 0, 0, 0, 0);
            if (r != SYS_E_AGAIN) {
                if (r != -SYS_EXIT_FAULTED)
                    return "native compiler failed";
                ended = true;
            }
        }
        for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
            const struct sys_event* e = cell_event_peek(i);
            if (!e)
                break;
            if (e->endpoint == (uint64_t)rx) {
                reply = e;
                at = i;
            }
        }
        if (ended && reply) {
            if (reply->kind != SYS_EVENT_MESSAGE)
                return "native compiler stopped";
            if (!reply->ncaps && reply->size) {
                /* compile_job returns a single NUL for a program over the slot limit. */
                if (reply->size == 1 && !reply->payload[0]) {
                    if (private_build)
                        build_failure.status = INIT_E_TOOBIG;
                    return "program exceeds 4 MiB";
                }
                /* Printing can wait for the gateway, after the event is gone. */
                static char diagnostic[SYS_MSG_MAX + 1];
                memcpy(diagnostic, reply->payload, reply->size);
                diagnostic[reply->size] = 0;
                return diagnostic;
            }
            uint32_t size;
            if (reply->ncaps != 1 || reply->size != sizeof size)
                return "invalid native reply";
            memcpy(&size, reply->payload, sizeof size);
            /* The compiler's handles went before its status came. A writer
             * still there could change the bytes after they are checked.
             * Source's own handle is one that it can pass on to init. */
            struct sys_mem_info info;
            int64_t             mem = cell_cap_clone(
                (int64_t)reply->caps[0], SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
            const uint8_t* bytes = mem < 0 ? NULL : cell_mem_frozen(mem, &info);
            if (!bytes || !size || size > SYS_PROGRAM_SIZE_MAX || size > info.size) {
                if (mem > 0)
                    cell_cap_drop(mem);
                return "invalid native result";
            }
            cell_assert(!job_memory);
            cell_cap_drop((int64_t)reply->caps[0]);
            job_memory = mem;
            job_binary = bytes;
            job.meta.size = size;
            cell_event_remove(at);
            return NULL;
        }
        if (cell_wait_after(head, deadline) == SYS_E_FULL)
            return "native build completion queue full";
    }
    return "native compiler deadline expired";
}

static const char* native_build(
    struct native_request*     r,
    const struct build_export* x,
    const struct build_link*   link,
    uint64_t                   deadline) {
    memcpy(r->target, target, sizeof r->target);
    r->size = unit_size;
    if (link) {
        r->kind = 2;
        r->link = *link;
        memcpy(r->digest, x->runtime, 32);
    }
    if (r->kind)
        r->objects = (uint32_t)(sdk_end - sdk);
    if (r->kind == 1)
        r->runtime = (uint32_t)(page_end - page);
    size_t   size = sizeof *r + unit_size + r->runtime + r->objects;
    int64_t  mem = cell_mem_create((size + SYS_PAGE_SIZE - 1) & ~(size_t)(SYS_PAGE_SIZE - 1));
    uint8_t* data = mem > 0 ? cell_mem_map(mem, NULL) : NULL;
    if (!data) {
        cell_cap_drop(mem);
        return "native request allocation failed";
    }
    memcpy(data, r, sizeof *r);
    data += sizeof *r;
    memcpy(data, build_buffer, unit_size);
    memcpy(data + unit_size, page, r->runtime);
    memcpy(data + unit_size + r->runtime, sdk, r->objects);
    int64_t tx = 0;
    int64_t rx = cell_channel_create(1, SYS_RIGHT_RECV, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER, &tx);
    if (rx <= 0) {
        cell_cap_drop(mem);
        return "native reply allocation failed";
    }
    int64_t child = native_start(mem, tx, deadline);
    if (child <= 0) {
        cell_cap_drop(rx);
        return child == INIT_E_COMPILER
                 ? "this installation has no compiler"
                 : "native compiler did not start";
    }
    /* Count actual compiler launches, excluding authenticated cache hits. */
    if (r->kind) {
        char line[144] = "native: build ";
        graph_hex(job.identity.program, line + 14);
        graph_hex(job.identity.toolchain, line + 79);
        line[78] = ' ';
        line[143] = '\n';
        cell_write(line, sizeof line);
    } else {
        SAY("native: runtime\n");
    }
    cell_msg_recv(rx, 1);
    const char* failure = native_reply(rx, child, deadline);
    cancel_reply(rx);
    cell_cap_drop(rx);
    cell_cap_drop(child);
    /* The child has ended or just been stopped. Remove its queued
     * lifecycle events without consuming other clients' deliveries. */
    for (uint32_t i = 0; i < SYS_CQ_ENTRIES;) {
        const struct sys_event* e = cell_event_peek(i);
        if (!e)
            break;
        if (e->endpoint == (uint64_t)child)
            cell_event_remove(i);
        else
            i++;
    }
    return failure;
}
