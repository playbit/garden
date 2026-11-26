/* Check the A8e authority at the ABI, independently of generated G. */
#include "cell/cell.h"

static const struct {
    struct sys_namespace_header header;
    struct sys_namespace_access entry[3];
    char                        names[1][SYS_NAMESPACE_NAME];
} namespaces __attribute__((
    used, aligned(4))) = { { 2, 3 }, { { 1, 1 }, { 3, 1 }, { 3, 3 } }, { "shared" } };
__asm__(".globl cell_binary_flags\n.set cell_binary_flags, namespaces\n");

const uint32_t cell_starts_itself = 1;

static const char word[SYS_SPAWN_WORD_MAX] = "chess";

static int64_t spawn(uint64_t entry, uint32_t bindings) {
    return hcall_flags(SYS_OP_SPAWN, bindings, entry, 0, 0, 0, 0, (uint64_t)(uintptr_t)word);
}

void cell_main(const struct sys_boot_info* boot) {
    if (boot->entry) {
        int64_t h = (int64_t)boot->binding;
        cell_assert(boot->entry == 1 && h > 0 && boot->binding != boot->store);
        uint64_t va = cell_space_reserve(h, 1);
        cell_assert(va != 0);
        cell_assert(cell_space_map_at(h, 0, 1, va, NULL) == SYS_E_RIGHTS);
        cell_assert(cell_space_grow(h, 1) == SYS_E_RIGHTS);
        cell_assert(cell_commit(&h, 1, 0) == SYS_E_RIGHTS);
        cell_assert(cell_cap_clone(h, SYS_RIGHT_READ) == SYS_E_RIGHTS);
        cell_assert(cell_space_snapshot_at(h, 0, 1, va, NULL) == 0);
        cell_assert(*(const uint8_t*)(uintptr_t)va == 7);
        uint64_t id[2];
        memcpy(id, (const uint8_t*)(uintptr_t)va + 8, sizeof id);
        int64_t object = cell_space_open(h, id);
        cell_assert(object > 0);
        uint64_t objva = cell_space_reserve(object, 1);
        cell_assert(objva && cell_space_snapshot_at(object, 0, 1, objva, NULL) == 0);
        const volatile uint8_t* value = (const volatile uint8_t*)(uintptr_t)objva;
        cell_assert(*value == 7);
        cell_started(); /* both snapshots stay pinned across the parent's close and reopen */
        while (cell_event_wait()->kind != SYS_EVENT_REVISION)
            cell_event_done();
        cell_event_done();
        cell_assert(*value == 7 && *(const volatile uint8_t*)(uintptr_t)va == 7);
        cell_assert(cell_space_close(object) == 0 && cell_space_close(h) == 0);
        return;
    }
    cell_started();
    int64_t  store = (int64_t)boot->store;
    uint8_t* p = cell_space_map(store, 0, 1);
    cell_assert(p != NULL);
    uint64_t id[2];
    int64_t  object = cell_space_create(store, 1, 0, id);
    cell_assert(object > 0);
    uint8_t* value = cell_space_map(object, 0, 1);
    cell_assert(value != NULL);
    *value = 7;
    *p = 7;
    memcpy(p + 8, id, sizeof id);
    int64_t handles[] = { store, object };
    cell_assert(cell_commit(handles, 2, SYS_COMMIT_SYNC) >= 0);
    *value = 8;
    *p = 8;
    cell_assert(spawn(1, 0) == SYS_E_INVALID);
    cell_assert(spawn(2, 2) == SYS_E_INVALID);
    int64_t child = spawn(1, 2);
    cell_assert(child > 0);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        if (e->kind == SYS_EVENT_STARTED) {
            cell_assert(e->endpoint == (uint64_t)child && *value == 8);
            cell_assert(cell_space_close(object) == 0);
            object = cell_space_open(store, id);
            cell_assert(object > 0);
            value = cell_space_map(object, 0, 1);
            cell_assert(value && *value == 7);
            *value = 9;
            cell_assert(cell_commit(&object, 1, SYS_COMMIT_SYNC) >= 0);
        }
        if (e->kind == SYS_EVENT_ENDED) {
            struct sys_ended ended;
            cell_assert(e->endpoint == (uint64_t)child && e->size == sizeof ended);
            memcpy(&ended, e->payload, sizeof ended);
            cell_assert(ended.code == 0);
            break;
        }
        cell_event_done();
    }
    cell_assert(*p == 8 && cell_commit(&store, 1, SYS_COMMIT_SYNC) >= 0);
    cell_assert(*value == 9 && cell_space_close(object) == 0);
    static const char ok[] =
        "spawnbinding: snapshot read, parent WRITE retained, last live close "
        "discarded edits, refusals passed\n";
    cell_write(ok, sizeof ok - 1);
}
