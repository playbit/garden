/* lang/crtbedrock/spawn.c: spawn in the parent. The last part of the generated
 * runtime's side toward Bedrock that is the same in every program
 * (lang/crtbedrock.c): written into each program's C behind
 * lang/crtbedrock/events.c. What a spawned cell runs, g_enter, is generated
 * from the program's roots (lang/crtbedrock.c, emit_runtime_enter). */

/* spawn f args (lang.md 4): CELL_FORK of the entry, the root's tag, with the
 * n bytes at p, the arguments' record, as the first message and their
 * handles, prepared in x, as its capabilities, and the word that names
 * the cell when the spawn names it, copied into a buffer of
 * SYS_SPAWN_WORD_MAX bytes, which Bedrock reads whole; the Cell capability,
 * whose drop ends the cell, with the running coroutine parked on it
 * until the cell's READY or ENDED (g_bedrock_cell), which g_spawn_resume
 * reads after the suspension point. BUSY gives None when the name, heap
 * or store is busy. An invalid or under-righted program spawn also gives
 * None. Other refusals end the spawner. A coroutine whose
 * task was dropped waits for the start too, and g_task_drop wakes none
 * parked here: a start needs nothing from this cell, its first message
 * on its queue before it runs and its initializers unable to suspend. */
static char    g_spawn_word[SYS_SPAWN_WORD_MAX];
static int64_t g_spawn_result(int64_t r, uint64_t entry, const char* word, struct g_xfer* x) {
    if (r > 0) {
        g_out_sent(x);
        struct g_co* me = &g_cos[g_current];
        me->task = r;
        me->fired = -1;
        me->status = G_WAIT_CELL;
        g_spawns++;
        return r;
    }
    g_out_refused(x);
    if (r == SYS_E_BUSY || (!entry && (r == SYS_E_INVALID || r == SYS_E_RIGHTS || r == SYS_E_FULL)))
    {
        return 0;
    }
    if (r == SYS_E_INVALID) {
        g_put_s("spawn cell ");
        g_put_s(g_roots[entry].name);
        if (word) {
            g_put_s(" \"");
            g_put_s(word);
            g_put_s("\"");
        }
        G_FAIL(": Bedrock refused the spawn arguments or data spaces (SYS_E_INVALID)\n");
    }
    G_FAIL(
        "spawn: refused by Bedrock (no free cell slot, or no room in the machine's "
        "memory or in the program's share of it for the cell and its binary's "
        ".bss)\n");
}

/* The syscall reads the key in cell RAM. Copy both digests before ringing:
 * the C stack can live in a stack window. No coroutine runs during the call. */
G_RT int64_t g_resolve_program(const uint8_t* code, const uint8_t* type) {
    static struct sys_program_key key;
    memcpy(key.code, code, sizeof key.code);
    memcpy(key.boot, type, sizeof key.boot);
    int64_t reply = hcall(SYS_OP_PROGRAM_RESOLVE, (uintptr_t)&key, SYS_OBJ_PROGRAM, 0, 0, 0, 0);
    if (reply <= 0)
        return reply;
    struct g_co* co = &g_cos[g_current];
    g_pull_push(reply, 1);
    co->task = reply;
    co->status = G_WAIT_PROGRAM;
    g_spawns++;
    return 2; /* park_glue resumes with co->task */
}

/* The peer adapter at the native boundary supplies one eight-byte slot.
 * Ordinary program starts use the same first event as a fork. */
G_RT void g_argument(uint32_t tag, void* dst, uint32_t peer) {
    struct g_xfer  x = { 0 };
    uint64_t       zero = 0;
    const uint8_t* data;
    int64_t        n;
    if (g_boot->boot_cap) {
        if (!(g_boot->boot_rights & peer))
            G_FAIL("entry: wrong native peer\n");
        data = (const uint8_t*)&zero;
        n = sizeof zero;
        x.caps[x.n++].handle = g_boot->boot_cap;
    } else {
        const struct sys_event* e = cell_event_next();
        if (!e || e->kind != SYS_EVENT_MESSAGE || e->endpoint)
            G_FAIL("entry: missing argument\n");
        g_xfer_event(&x, e);
        data = e->payload;
        n = e->size;
    }
    if (!g_msg_ok(tag, data, n))
        G_FAIL("entry: invalid argument\n");
    g_msg_in(tag, (void*)(uintptr_t)data, &x, 0, 0);
    if (x.i != x.n)
        G_FAIL("entry: wrong attachment count\n");
    if (g_msgs[tag].elem) {
        *(int64_t*)dst = n / g_msgs[tag].elem;
        memcpy((uint8_t*)dst + 8, data, (size_t)n);
    } else
        g_msg_take(tag, dst, data, n);
    x.i = 0;
    g_msg_in(tag, dst, &x, 1, 0);
    if (!g_boot->boot_cap)
        cell_event_done();
}

/* No suspension between preparing this value and ringing. The caller keeps
 * the originals on refusal. Only temporary clones have to be unwound. */
static int g_prepare(
    struct sys_cell_spawn* a, struct g_xfer* x, void* p, uint32_t tag, int64_t packed) {
    if (!tag)
        return 1;
    int64_t n = packed ? packed : g_msgs[tag].size;
    if (g_msgs[tag].elem) {
        int64_t count = *(const int64_t*)p;
        if (count < 0 || count > SYS_MSG_MAX / g_msgs[tag].elem)
            return 0;
        n = count * g_msgs[tag].elem;
        p = (uint8_t*)p + 8;
    }
    if (n < 0 || n > (int64_t)SYS_MSG_MAX || !g_msg_ok(tag, packed ? g_bounce : p, n))
        return 0;
    if (!g_msg_out(tag, p, x))
        return 0;
    if (!packed)
        memcpy(g_bounce, p, (size_t)n);
    for (uint32_t i = 0; i < x->n; i++)
        memset(g_bounce + ((uint8_t*)x->field[i] - (uint8_t*)p), 0, 8);
    a->payload = (uintptr_t)g_bounce;
    a->bytes = (uint64_t)n;
    a->caps = x->n ? (uintptr_t)x->caps : 0;
    a->ncaps = x->n;
    return 1;
}

/* Borrow a Program through admission. Only a bare identity supplies P. */
G_RT int64_t g_spawn_program(
    int64_t        program,
    const uint8_t* code,
    const uint8_t* type,
    const char*    word,
    const void*    names,
    uint32_t       count,
    void*          p,
    uint32_t       tag,
    int64_t        packed) {
    static struct sys_cell_spawn a;
    static struct g_xfer         x;
    memset(&a, 0, sizeof a);
    x.n = 0;
    if (!program) {
        if (!code)
            return 0;
        memcpy(a.key.code, code, 32);
    }
    memcpy(a.key.boot, type, 32);
    a.slot = SYS_CELL_ANY;
    if (word)
        memcpy(a.name, word, SYS_SPAWN_WORD_MAX);
    a.names = (uintptr_t)names;
    a.names_count = count;
    int64_t r = SYS_E_INVALID;
    a.binary = (uint64_t)program;
    if (g_prepare(&a, &x, p, tag, packed))
        r = hcall(SYS_OP_CELL_SPAWN, (uintptr_t)&a, sizeof a, 0, 0, 0, 0);
    if (r == SYS_E_NO_PROGRAM) {
        g_out_refused(&x);
        return r;
    }
    return g_spawn_result(r, 0, word, &x);
}

G_RT int64_t
g_spawn(uint64_t entry, uint32_t bindings, const char* word, void* p, int64_t n, struct g_xfer* x) {
    if (n > (int64_t)SYS_MSG_MAX) {
        G_FAIL("spawn: arguments larger than SYS_MSG_MAX\n");
    }
    if (n != 0) {
        memcpy(g_bounce, p, (size_t)n);
    }
    for (uint32_t i = 0; i < x->n; i++) { /* Bound: SYS_MSG_CAPS */
        memset(g_bounce + ((const uint8_t*)x->field[i] - (const uint8_t*)p), 0, 8);
    }
    if (word != (const char*)0) {
        memset(g_spawn_word, 0, sizeof g_spawn_word);
        for (uint32_t i = 0; word[i] != 0 && i + 1 < sizeof g_spawn_word; i++) {
            g_spawn_word[i] = word[i]; /* Bound: the buffer */
        }
    }
    int64_t r = hcall_flags(
        SYS_OP_CELL_FORK,
        bindings,
        entry,
        n != 0 ? (uint64_t)(uintptr_t)g_bounce : 0,
        (uint64_t)n,
        x->n != 0 ? (uint64_t)(uintptr_t)x->caps : 0,
        x->n,
        word != (const char*)0 ? (uint64_t)(uintptr_t)g_spawn_word : 0);
    return g_spawn_result(r, entry, word, x);
}

/* After a spawn's park: the cell started, or was stopped before it did,
 * and spawn gives it; else it ended in its start, which ends this cell
 * as a refused CELL_FORK does, naming the entry's root and how the cell
 * ended, since a parent of a cell that never ran cannot go on as if it
 * had (lang.md 4, "Cells"). Bedrock's lines above say why it ended. */
G_RT void g_spawn_resume(struct g_co* co, uint32_t entry) {
    if (co->fired == 0) {
        return;
    }
    if (co->fired != 1) {
        G_FAIL("spawn: resumed before the cell's start\n");
    }
    int64_t code = co->task;
    if (entry) {
        g_put_s("spawn cell ");
        g_put_s(g_roots[entry].name);
    } else {
        g_put_s("spawn prog");
    }
    g_put_s(": the cell ended in its start (");
    if (code == SYS_EXIT_FAULTED) {
        g_put_s("faulted");
    } else {
        g_put_s(code < 0 ? "exit -" : "exit ");
        g_put_u64(code < 0 ? (uint64_t)0 - (uint64_t)code : (uint64_t)code);
    }
    g_put_s("); Bedrock's lines above say how\n");
    __asm__ volatile("brk #0");
    __builtin_unreachable();
}

/* PROGRAM_PUBLISH reads the identity in cell RAM. The caller can keep
 * its digests on a G stack or in a mapping. */
G_RT int64_t g_instance_publish(
    int64_t        instance,
    int64_t        binary,
    int64_t        size,
    const uint8_t* code,
    const uint8_t* boot,
    const uint8_t* digest,
    int64_t        assets) {
    static struct sys_program_identity identity;
    memcpy(identity.key.code, code, 32);
    memcpy(identity.key.boot, boot, 32);
    memcpy(identity.binary, digest, 32);
    return hcall(SYS_OP_PROGRAM_PUBLISH, instance, binary, size, (uintptr_t)&identity, assets, 0);
}

/* An independent admission returns immediately. In particular a refusal
 * must leave the whole argument usable, including any queued messages. */
G_RT int64_t g_instance_start(
    const uint8_t* expected,
    int64_t        instance,
    const void*    label,
    uint64_t       len,
    int64_t        binary,
    int64_t        size,
    int64_t        assets,
    int64_t        budget,
    int64_t        heap,
    int64_t        store,
    void*          argument,
    uint32_t       tag,
    int64_t        packed,
    uint64_t*      incarnation,
    int64_t*       handle) {
    static struct sys_cell_spawn a; /* Bedrock writes the result in cell RAM. */
    memset(&a, 0, sizeof a);
    struct sys_program trailer;
    if (size < (int64_t)sizeof trailer
        || !cell_mem_copy(
            binary,
            size - (int64_t)sizeof trailer,
            (uint8_t*)&trailer,
            sizeof trailer,
            SYS_RIGHT_READ)
        || memcmp(trailer.magic, SYS_PROGRAM_MAGIC, 8) || !!trailer.direction != !!tag
        || memcmp(trailer.key.boot, expected, 32))
        return SYS_E_INVALID;
    if (budget <= 0 || cell_start_label(&a, label, len) < 0)
        return SYS_E_INVALID;
    static struct g_xfer x;
    x.n = 0;
    if (!g_prepare(&a, &x, argument, tag, packed)) {
        g_out_refused(&x);
        return SYS_E_INVALID;
    }
    a.instance = (uint64_t)instance;
    a.binary = (uint64_t)binary;
    a.assets = (uint64_t)assets;
    a.size = (uint64_t)size;
    a.ram_share = (uint64_t)budget;
    a.slot = SYS_CELL_ANY;
    a.heap = (uint64_t)heap;
    a.store = (uint64_t)store;
    int64_t r = hcall(SYS_OP_CELL_SPAWN, (uintptr_t)&a, sizeof a, 0, 0, 0, 0);
    if (r < 0) {
        g_out_refused(&x);
        return r;
    }
    g_out_sent(&x);
    *incarnation = a.incarnation;
    *handle = r;
    return (int64_t)a.index;
}
