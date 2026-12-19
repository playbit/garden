/* On the disposable disk only, replace trial's inline first cell with
 * the test binary. Keep the actual staged closure and pinned Bedrock.
 * Production staging always binds its own verified bootstrap. */
#include "cell/cell.h"

#include "cell/boot.h"

/* Seed the exact two fields of C init's heap record on the empty
 * disposable heap. A later check must find both fields unchanged. */
static void heap(void) {
    static const struct {
        char vault_label[SYS_BOOT_PATH_MAX];
        char retiring[SYS_BOOT_PATH_MAX];
    } expected = { "/garden/_build/apps/original-vault.bin", "pending" };
    void* root = cell_root();
    if (!root) {
        root = cell_set_root(cell_palloc(sizeof expected));
        memcpy(root, &expected, sizeof expected);
        cell_assert(cell_commit(&cell_heap, 1, SYS_COMMIT_SYNC) > 0);
        cell_write("seeded heap\n", 12);
    } else {
        cell_assert(!memcmp(root, &expected, sizeof expected));
        cell_write("checked heap\n", 13);
    }
}

void cell_main(const struct sys_boot_info* boot) {
    int64_t slots = 0;
    for (uint32_t i = 0; i < SYS_CHANNEL_DEPTH; i++) {
        cell_msg_recv((int64_t)boot->boot_cap, 1);
        const struct sys_event* e = cell_event_wait();
        cell_assert(e->kind == SYS_EVENT_MESSAGE && e->endpoint == boot->boot_cap);
        struct sys_boot_message m;
        cell_assert(e->size == sizeof m);
        memcpy(&m, e->payload, sizeof m);
        if (m.kind == SYS_BOOT_WORDS) {
            if (m.code == 0) {
                cell_event_done();
                heap();
                return;
            }
            cell_assert(e->ncaps == 1 && m.code == 1);
            slots = (int64_t)e->caps[0];
        } else if (m.kind == SYS_BOOT_BINARY) {
            cell_assert(
                slots > 0 && e->ncaps == 1 && m.code > 0
                && (uint64_t)m.code <= SYS_BOOT_SLOT_INIT_MAX);
            const uint8_t* image = cell_mem_map((int64_t)e->caps[0], NULL);
            uint8_t*       block = cell_space_map(slots, SYS_BOOT_SLOT_TRIAL, 1);
            cell_assert(image && block);
            struct sys_boot_slot* s = (struct sys_boot_slot*)block;
            cell_assert(
                s->magic == SYS_BOOT_SLOT_MAGIC && s->version == SYS_BOOT_SLOT_SELECTION
                && s->state == SYS_BOOT_SLOT_ROOT && s->program_count == 3u + s->has_catalog);
            uint8_t* init = block + SYS_BOOT_SLOT_INIT;
            memset(init, 0, SYS_BOOT_SLOT_INIT_MAX);
            s->init_size = (uint64_t)m.code;
            memcpy(init, image, s->init_size);
            sha256(init, s->init_size, s->init_hash);
            boot_binding(s, s->binding);
            cell_assert(cell_commit(&slots, 1, SYS_COMMIT_SYNC) > 0);
            cell_event_done();
            cell_write("installed trial\n", 16);
            return;
        }
        cell_event_done();
    }
    cell_exit(1);
}
