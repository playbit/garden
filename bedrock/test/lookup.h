/* Shared by the lookup and pre-reservation clone trials. */
extern uint64_t g_lookup_index(uint64_t handle, uint64_t top);
extern int64_t  g_lookup_match(
    uint64_t generation, uint64_t current, uint32_t dormant, uint32_t kind, uint32_t wanted);

/* No concurrent writer in this trial. In Bedrock the caller would have
 * to hold the lock throughout, including while using the result. */
static struct cap* shell_lookup(struct cap_table* t, uint64_t handle, uint32_t wanted) {
    uint64_t index = g_lookup_index(handle, t->top);
    if (index == 0)
        return NULL;
    if (index >= t->top || index != SYS_HANDLE_INDEX(handle))
        finish("bad index from G\n");
    struct cap* c = &t->slots[index];
    /* A free slot holds a free-list link. A dormant lender has no
     * accessible object. Never follow either as an object index. */
    uint64_t generation = SYS_HANDLE_GENERATION(handle);
    uint32_t kind = 0;
    if (c->generation == generation && !c->dormant && wanted)
        kind = objects[c->object].kind;
    int64_t match = g_lookup_match(generation, c->generation, c->dormant, kind, wanted);
    if (match != 0 && match != 1)
        finish("bad match from G\n");
    return match ? c : NULL;
}
