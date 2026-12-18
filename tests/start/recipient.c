/* Exercise the caller's ABI without choosing a G type for Program. A root
 * receives two Programs by Channel. It forwards the second as an argument
 * to the first, which already has its own binding for the same player. */
#include "cell/cell.h"

static const struct sys_program target __attribute__((used, section(".garden.program"))) = {
    .magic = SYS_PROGRAM_MAGIC,
    .direction = SYS_PROGRAM_VALUE,
    .key = { { 1 }, { 2 } },
    .named = 1,
    .word = "app"
};

static int64_t start(struct sys_cell_spawn* a) {
    int64_t r = hcall(SYS_OP_CELL_SPAWN, (uintptr_t)a, sizeof *a, 0, 0, 0, 0);
    if (r < 0)
        cell_assert(!a->index && !a->incarnation);
    return r;
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->boot_cap)
        cell_msg_recv(boot->boot_cap, 1);
    const struct sys_event* e = cell_event_wait();
    cell_assert(e->kind == SYS_EVENT_MESSAGE && e->endpoint == boot->boot_cap);
    cell_assert(e->ncaps == (boot->boot_cap ? 4 : 3));
    if (!boot->boot_cap)
        cell_assert((e->entry_kinds & 15) == SYS_OBJ_PROGRAM);
    uint8_t type[32];
    cell_assert(e->size == sizeof type);
    memcpy(type, e->payload, sizeof type);
    struct sys_attachment args[3];
    for (uint32_t i = 1; i < e->ncaps; i++)
        args[i - 1] = (struct sys_attachment){ e->caps[i], SYS_RIGHT_SAME, SYS_CAP_MOVE };
    struct sys_cell_spawn a = {
        .slot = SYS_CELL_ANY,
        .binary = e->caps[0],
        .payload = (uintptr_t)type,
        .bytes = sizeof type,
        .caps = (uintptr_t)args,
        .ncaps = e->ncaps - 1
    };
    memcpy(a.key.boot, target.key.boot, sizeof a.key.boot);
    cell_event_done();
    int64_t payload[2] = { 0 };
    if (!boot->boot_cap) {
        a.payload = (uintptr_t)payload;
        a.bytes = sizeof payload;
        memcpy(a.name, "play", 5);
        /* The handle is the entire target. The structural type still matters. */
        memcpy(a.key.boot, type, sizeof type);
        a.key.code[0] = 1;
        cell_assert(start(&a) == SYS_E_INVALID);
        a.key.code[0] = 0;
        a.key.boot[0] ^= 1;
        cell_assert(start(&a) == SYS_E_INVALID);
        a.key.boot[0] ^= 1;
        a.ram_share = SYS_BLOCK_SIZE;
        cell_assert(start(&a) == SYS_E_RIGHTS);
        a.ram_share = 0;
        char extra[SYS_NAMESPACE_NAME] = "extra";
        a.names = (uintptr_t)extra;
        a.names_count = 1;
        cell_assert(start(&a) == SYS_E_INVALID);
        a.names = a.names_count = 0;
        /* The borrowed Program cannot also leave as an argument. */
        args[2] = (struct sys_attachment){ a.binary, SYS_RIGHT_SAME, SYS_CAP_MOVE };
        a.ncaps = 3;
        cell_assert(start(&a) == SYS_E_INVALID);
        a.ncaps = 2;
    }
    /* All refusals left the same argument and Program usable. */
    int64_t child = start(&a);
    cell_assert(child > 0 && !cell_cap_drop(a.binary));
    for (uint32_t i = 0; i < a.ncaps; i++)
        cell_assert(cell_cap_drop(args[i].handle) == SYS_E_INVALID);
    for (;;) {
        e = cell_event_wait();
        if (e->endpoint == (uint64_t)child && e->kind == SYS_EVENT_ENDED) {
            struct sys_ended end;
            memcpy(&end, e->payload, sizeof end);
            cell_assert(end.flags == SYS_ENDED_READY && !end.code);
            return;
        }
        cell_event_done();
    }
}
