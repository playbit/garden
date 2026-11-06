/* sv/cap.c: see sv/cap.h. */
#include "sv/cap.h"

#include "sv/print.h"
#include "sv/linux.h"
#include "sv/vm.h"

static struct object objects[SYS_OBJECTS_MAX];
static uint32_t      object_count;
static uint8_t*      pool;      /* SYS_MEMORY_POOL_SIZE bytes */
static uint64_t      pool_used; /* bytes handed out, a multiple of SYS_MEMSLOT_ALIGN */

static _Noreturn void bug(const char* what) {
    print_str(SV_STDERR, "sv: bug: ");
    print_str(SV_STDERR, what);
    print_str(SV_STDERR, "\n");
    linux_exit_group(2);
}

void cap_table_init(struct cap_table* t) {
    for (uint32_t i = 0; i < SYS_CAP_SLOTS; i++) {
        t->slots[i].generation = 0;
        t->slots[i].object = 0;
        t->slots[i].rights = 0;
        t->slots[i].mapped_ipa = 0;
    }
    t->next_generation = 1;
}

int64_t cap_alloc(struct cap_table* t, uint32_t object, uint32_t rights) {
    if (object >= object_count) {
        bug("cap_alloc of an object that does not exist");
    }
    if (t->next_generation >= SYS_U64(1) << 31) {
        bug("capability generations exhausted"); /* 2^31 allocations: not in M1 */
    }
    /* Index 0 is invalid by the encoding, so the search starts at 1. */
    for (uint32_t i = 1; i < SYS_CAP_SLOTS; i++) {
        struct cap* c = &t->slots[i];
        if (c->generation != 0) {
            continue;
        }
        c->generation = t->next_generation++;
        c->object = object;
        c->rights = rights;
        c->mapped_ipa = 0;
        int64_t handle = (int64_t)SYS_HANDLE(c->generation, (uint64_t)i);
        if (handle <= 0) {
            bug("handle is not positive");
        }
        return handle;
    }
    return SYS_E_FULL;
}

struct cap* cap_lookup(struct cap_table* t, uint64_t handle, uint32_t kind) {
    uint64_t index = SYS_HANDLE_INDEX(handle);
    uint64_t generation = SYS_HANDLE_GENERATION(handle);
    if ((handle >> 63) != 0 || index == 0 || index >= SYS_CAP_SLOTS || generation == 0) {
        return NULL;
    }
    struct cap* c = &t->slots[index];
    if (c->generation != generation) {
        return NULL; /* free, or retired and reallocated since */
    }
    if (objects[c->object].kind != kind) {
        return NULL;
    }
    return c;
}

int64_t objects_init(void) {
    if (vm_alloc_host(SYS_MEMORY_POOL_SIZE, &pool) < 0) {
        return -1;
    }
    pool_used = 0;
    object_count = 0;
    return 0;
}

int64_t object_create_memory(uint64_t size) {
    if (size == 0 || size % SYS_PAGE_SIZE != 0) {
        bug("object_create_memory size not checked by the caller");
    }
    /* Whole memslot units, so the object can be mapped on any host page size. */
    uint64_t span = (size + SYS_MEMSLOT_ALIGN - 1) & ~(SYS_MEMSLOT_ALIGN - 1);
    if (object_count == SYS_OBJECTS_MAX || span > SYS_MEMORY_POOL_SIZE - pool_used) {
        return SYS_E_FULL;
    }
    struct object* o = &objects[object_count];
    o->kind = SYS_OBJ_MEMORY;
    o->unused = 0;
    o->size = size;
    o->host = pool + pool_used;
    pool_used += span;
    return (int64_t)object_count++;
}

struct object* object_at(uint32_t index) {
    if (index >= object_count) {
        bug("object_at with no such object");
    }
    return &objects[index];
}
