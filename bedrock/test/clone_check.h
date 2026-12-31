/* Shared read-only prefix of the combined and reservation trials. */

/* object_at reports a broken fixture through the ordinary host hook. */
_Noreturn void host_exit_group(int64_t code) {
    linux_exit_group(code);
}

struct grant {
    struct cap* source;
    uint32_t    kind, rights;
};

extern int64_t g_clone_rights(uint32_t kind, uint64_t held, uint64_t request);

/* dispatch and op_cap_clone reject malformed submissions before lookup. */
static bool valid(const struct sys_slot* s) {
    return s->flags == 0 && s->b != 0 && (s->c | s->d | s->e | s->f) == 0;
}

static inline int64_t c_check(struct cap_table* t, const struct sys_slot* s, struct grant* out) {
    if (!valid(s))
        return SYS_E_INVALID;
    struct cap* k = cap_lookup(t, s->a, 0);
    if (!k)
        return SYS_E_INVALID;
    uint32_t kind = object_at(k->object)->kind;
    int64_t  r = clone_rights(kind, k, s);
    if (r == 0)
        *out = (struct grant){ k, kind, (uint32_t)s->b };
    return r;
}

static int64_t shell_check(struct cap_table* t, const struct sys_slot* s, struct grant* out) {
    if (!valid(s))
        return SYS_E_INVALID;
    struct cap* k = shell_lookup(t, s->a, 0);
    if (!k)
        return SYS_E_INVALID;
    uint32_t kind = object_at(k->object)->kind;
    int64_t  r = g_clone_rights(kind, k->rights, s->b);
    if (r == 0) {
        if (s->b > UINT32_MAX)
            finish("G allowed a truncated request\n");
        *out = (struct grant){ k, kind, (uint32_t)s->b };
    }
    return r;
}
