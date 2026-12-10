/* lang/crtsv/spawn.c: spawn in the parent. The last part of the generated
 * runtime's side toward sv that is the same in every program
 * (lang/crtsv.c): written into each program's C behind
 * lang/crtsv/events.c. What a spawned cell runs, g_enter, is generated
 * from the program's roots (lang/crtsv.c, emit_runtime_enter). */

/* spawn f args (lang.md 4): CELL_FORK of the entry, the root's tag, with the
 * n bytes at p, the arguments' record, as the first message and their
 * handles, prepared in x, as its capabilities, and the word that names
 * the cell when the spawn names it, copied into a buffer of
 * SYS_SPAWN_WORD_MAX bytes, which sv reads whole; the Cell capability,
 * whose drop ends the cell, with the running coroutine parked on it
 * until the cell's READY or ENDED (g_sv_cell), which g_spawn_resume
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
    if (r == SYS_E_BUSY || (!entry && (r == SYS_E_INVALID || r == SYS_E_RIGHTS))) {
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
        G_FAIL(": sv refused the spawn arguments or data spaces (SYS_E_INVALID)\n");
    }
    G_FAIL(
        "spawn: refused by sv (no free cell slot, no room in the machine's "
        "memory or in the program's share of RAM for the binary's .bss, or "
        "SYS_OBJECTS_SHARE objects a program)\n");
}

/* The syscall reads the key in cell RAM. Copy both digests before ringing:
 * the C stack can live in a stack window. No coroutine runs during the call. */
G_RT int64_t g_resolve_program(const uint8_t* code, const uint8_t* type) {
    static struct sys_program_key key;
    memcpy(key.code, code, sizeof key.code);
    memcpy(key.boot, type, sizeof key.boot);
    int64_t reply = hcall(SYS_OP_PROGRAM_RESOLVE, (uintptr_t)&key, 0, 0, 0, 0, 0);
    if (reply <= 0)
        return reply;
    struct g_co* co = &g_cos[g_current];
    co->task = reply;
    co->status = G_WAIT_PROGRAM;
    g_spawns++;
    return 2; /* park_glue resumes with co->task */
}

G_RT int64_t g_spawn_program(
    int64_t        resolved,
    const uint8_t* code,
    const uint8_t* type,
    const char*    word,
    const void*    names,
    uint32_t       count,
    int64_t        end,
    uint8_t        direction) {
    static struct sys_program_key key;
    struct g_xfer                 x = { 0 };
    if (!g_out_one(&x, &end, direction))
        G_FAIL("spawn: the boot channel end is closed here\n");
    memcpy(key.code, code, sizeof key.code);
    memcpy(key.boot, type, sizeof key.boot);
    uint64_t rights = direction == G_K_W ? SYS_RIGHT_SEND : SYS_RIGHT_RECV;
    if (resolved == SYS_E_FULL)
        G_FAIL(
            "spawn: program resolution exhausted catalog, object or cache capacity (SYS_E_FULL)\n");
    int64_t r = SYS_E_INVALID;
    if (!resolved || resolved == SYS_E_UNSUPPORTED)
        r = hcall(
            SYS_OP_CELL_SPAWN,
            (uintptr_t)&key,
            (uintptr_t)names,
            count,
            x.caps[0].handle,
            rights | SYS_RIGHT_DELEGATE,
            (uintptr_t)word);
    /* A moved end may have arrived with TRANSFER alone. Refusal moved nothing. */
    if (r == SYS_E_RIGHTS && !x.made[0])
        r = hcall(
            SYS_OP_CELL_SPAWN,
            (uintptr_t)&key,
            (uintptr_t)names,
            count,
            x.caps[0].handle,
            rights | SYS_RIGHT_TRANSFER,
            (uintptr_t)word);
    int64_t child = g_spawn_result(r, 0, word, &x);
    if (!child) {
        if (direction == G_K_W)
            g_wchan_drop(end);
        else
            g_rchan_drop(end);
    }
    return child;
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
 * had (lang.md 4, "Actors"). sv's lines above say why it ended. */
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
    g_put_s("); sv's lines above say how\n");
    __asm__ volatile("brk #0");
    __builtin_unreachable();
}
