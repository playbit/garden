/* Included only by the disposable Source test variant. Build input is
 * a checked stream or frozen closure, the optional runtime and pinned
 * support objects. The child has no endpoint to init or the service. */
extern const uint8_t sdk[], sdk_end[], page[], page_end[], target[];

/* Enter the bootstrap G driver with the fork payload as its ordinary boot
 * argument. This wrapper is absent from the installed Source link. */
void __real_cell_main(const struct sys_boot_info*);
void native_main(const struct sys_boot_info*);
void __wrap_cell_main(const struct sys_boot_info* boot) {
    if (boot->entry == 1) {
        struct sys_boot_info child = *boot;
        child.entry = 0;
        native_main(&child);
        return;
    }
    __real_cell_main(boot);
}

struct native_request {
    uint8_t           target[34], kind, writer;
    uint32_t          size, runtime, objects;
    struct build_link link;
    uint8_t           digest[32];
} __attribute__((packed));
_Static_assert(sizeof(struct native_request) == 104, "tests.compiler.guest request");

int export_program(struct checker*, char*, struct out*, struct out*, bool, bool, const char*);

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

static int native_checked(
    struct graph* g, struct out* sink, bool runtime, const char* name, struct native_request* r) {
    struct checker* ck = g->ck;
    SAY("native: checking\n");
    int status = export_program(ck, g->passes, sink, NULL, false, !runtime, name);
    if (status || runtime)
        return status;
    native_interface(ck, r);
    return 0;
}

#ifdef NATIVE_FROZEN
/* Source independently derives the admission data and direct requirements.
 * The candidate receives only the root and immutable, length-prefixed records. */
static int native_frozen(
    struct graph* g, const char* name, const uint8_t root[32], struct native_request* r) {
    int status = prepare_program(g->ck, g->passes, name);
    if (status)
        return status;
    struct checker* ck = g->ck;
    uint32_t        d = ck->root;
    if (!ck->executable && hash_code((void*)g->passes, ck, d, ck->program_hash[d]) != HASH_OK)
        return 2;
    native_interface(ck, r);
    struct share_inventory inv;
    if (share_source(g, root, &inv) != SHARE_OK)
        return 2;
    SAY("native: checking frozen application\n");
    emit_bytes(NULL, (const char*)root, 32);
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

static const char* native_reply(int64_t rx, int64_t child, uint64_t deadline) {
    /* Wait for the writer to end before reading the returned Memory. READY
     * may arrive before the reply or be folded into ENDED. */
    bool ended = false;
    while (build_now() < deadline) {
        uint32_t                head = cell_event_head();
        const struct sys_event* reply = NULL;
        for (uint32_t i = 0; i < SYS_CQ_ENTRIES; i++) {
            const struct sys_event* e = cell_event_peek(i);
            if (!e)
                break;
            if (e->endpoint == (uint64_t)child && e->kind == SYS_EVENT_ENDED) {
                struct sys_ended status;
                if (e->size != sizeof status)
                    return "bad compiler exit";
                memcpy(&status, e->payload, sizeof status);
                if (status.code || !(status.flags & SYS_ENDED_READY))
                    return "native compiler failed";
                ended = true;
            }
            if (e->endpoint == (uint64_t)rx)
                reply = e;
        }
        if (ended && reply) {
            const struct sys_event* e = reply;
            if (e->kind != SYS_EVENT_MESSAGE)
                return "native compiler stopped";
            if (e->ncaps == 0 && e->size && e->size <= BUILD_DIAG_MAX) {
                struct build_error err = { BUILD_COMPILE, 1, 0 };
                memcpy(build_buffer, &err, sizeof err);
                memcpy(build_buffer + sizeof err, e->payload, e->size);
                build_reply.kind = BUILD_ERROR;
                build_reply.size = sizeof err + e->size;
                return NULL;
            }
            if (e->ncaps != 1 || e->size != 4)
                return "invalid native reply";
            uint32_t size;
            memcpy(&size, e->payload, 4);
            struct sys_mem_info info;
            void*               bytes = cell_mem_map((int64_t)e->caps[0], &info);
            if (!size || size > SYS_PROGRAM_SIZE_MAX || !bytes || size > info.size
                || info.rights & SYS_RIGHT_WRITE)
                return "invalid native result";
            memcpy(build_buffer + 32, bytes, size);
            sha256(build_buffer + 32, size, build_buffer);
            build_reply.kind = BUILD_BINARY;
            build_reply.size = size + 32;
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
    int64_t  tx = 0;
    int64_t  rx = cell_channel_create(1, SYS_RIGHT_RECV, SYS_RIGHT_SEND | SYS_RIGHT_TRANSFER, &tx);
    uint64_t args[2] = { 0, 0 };
    struct sys_attachment caps[2] = {
        { (uint64_t)mem, SYS_RIGHT_READ, SYS_CAP_MOVE },
        { (uint64_t)tx, SYS_RIGHT_SEND, SYS_CAP_MOVE }
    };
    int64_t child = rx > 0 ? cell_fork_attached(1, args, sizeof args, caps, 2, NULL) : 0;
    if (child <= 0) {
        cell_cap_drop(mem);
        if (rx > 0) {
            cell_cap_drop(tx);
            cell_cap_drop(rx);
        }
        return "native compiler spawn failed";
    }
    /* Synchronization witness for collection and cache tests. */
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
