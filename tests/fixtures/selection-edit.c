/* A foreign first cell on a stopped disposable copy. It stands for anyone
 * who can write the disk and has no installation key. The number of cells
 * on the command line picks the edit. Each leaves a slot that Bedrock and
 * init accept, since its binding is recomputed like any other byte. */
#include "cell/cell.h"

/* Refuses the one commit that a case asks it to. */
static bool    refuse;
static int64_t commit(const int64_t* handles, uint64_t count, uint32_t flags) {
    if (refuse) {
        refuse = false;
        return SYS_E_FULL;
    }
    return cell_commit(handles, count, flags);
}

#define cell_commit commit
#define cell_main   init_main
#include "apps/init.c"
#undef cell_main

static uint32_t find(const uint8_t* bytes, uint64_t size, const char* text) {
    uint32_t n = length(text, 64);
    for (uint64_t i = 0; i + n <= size; i++)
        if (!memcmp(bytes + i, text, n))
            return (uint32_t)i;
    return 0;
}

/* The child that draws, or with other bytes: the same trailer and P, and
 * a B whose diagnostic starts with a capital. */
static uint32_t child(struct sys_boot_slot* s, bool other) {
    static const char text[] = "home: on screen";
    for (uint32_t i = 0; i < s->program_count - s->has_catalog; i++) {
        struct sys_boot_program* p = &s->programs[i];
        int64_t                  size, mem = cell_cached_program(p->binary, &size);
        const uint8_t*           from = mem < 0 ? NULL : cell_mem_frozen(mem, NULL);
        uint32_t                 at = from ? find(from, (uint64_t)size, text) : 0;
        if (!at)
            continue;
        if (other) {
            int64_t copy = cell_mem_create(
                ((uint64_t)size + SYS_PAGE_SIZE - 1) & ~(SYS_PAGE_SIZE - 1));
            uint8_t* to = copy < 0 ? NULL : cell_mem_map(copy, NULL);
            cell_assert(to != NULL);
            memcpy(to, from, (uint64_t)size);
            for (uint64_t next = at; next; next = find(to, (uint64_t)size, text))
                to[next] ^= 0x20;
            sha256(to, (uint64_t)size, p->binary);
            cell_assert(!store_artifact(to, (uint64_t)size, p->binary));
        }
        return i;
    }
    fail("no child with that text");
    return 0;
}

/* Init with a key of this case's own, at a CHOOSE whose commit fails. The
 * choice leaves nothing that a later commit could carry to the disk. */
static void refused_choice(void) {
    static struct sys_boot_slot before;
    struct sys_boot_slot*       current = slot_at(SYS_BOOT_SLOT_CURRENT);
    struct sys_boot_slot*       trial = slot_at(SYS_BOOT_SLOT_TRIAL);
    memcpy(&before, current, sizeof before);
    memset(cache_secret, 7, sizeof cache_secret);
    memcpy(approved.init, trial->init_hash, sizeof approved.init);
    installation_granted = true;
    struct sys_boot_slot* good = slot_at(SYS_BOOT_SLOT_GOOD);
    uint8_t               theirs[32];
    memcpy(theirs, good->approval, sizeof theirs);
    approval_tag(CHOSEN, good->binding, good->approval);
    cell_assert(write_chosen(trial, trial, sizeof *trial) == INIT_E_UNTAGGED);
    approval_tag(PREPARED, trial->binding, trial->approval);
    refuse = true;
    cell_assert(write_chosen(trial, trial, sizeof *trial) == SYS_E_FULL && !refuse);
    cell_assert(!memcmp(&before, current, sizeof before));
    memcpy(good->approval, theirs, sizeof theirs);
}

static void drop_rows(void) {
    for (;;) { /* Bound: each turn deletes one row */
        struct kv_cursor c;
        uint8_t          key[COMPILED_KEY];
        int64_t          t = cache_read();
        cell_assert(t >= 0);
        int64_t r = kv_seek(cache, t, &c, (const uint8_t*)"i", 1);
        while (!r && c.key[0] == 'i' && c.key_len != COMPILED_KEY)
            r = kv_next(cache, &c);
        bool found = !r && c.key[0] == 'i';
        if (found)
            memcpy(key, c.key, sizeof key);
        cell_assert(kv_end_read(cache, t) == 0);
        if (!found)
            return;
        cell_assert(!cache_write(key, sizeof key, NULL, 0));
    }
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = (int64_t)boot->boot_cap;
    cell_msg_recv(boot_cap, SYS_CQ_ENTRIES);
    read_boot();
    self_look();
    cell_assert(!installation_granted && slots_map());
    struct sys_boot_slot* s = slot_at(SYS_BOOT_SLOT_CURRENT);
    struct sys_boot_slot* trial = slot_at(SYS_BOOT_SLOT_TRIAL);
    uint32_t              i;
    switch (binary_count) {
        case 1: drop_rows(); break;
        case 2: (void)child(s, true); break;
        case 3: /* the child may now start another supervisor */
            i = child(s, false);
            cell_assert(i && !(s->direct[i] & 1));
            s->direct[i] |= 1;
            break;
        case 4: memcpy(s, trial, SYS_BLOCK_SIZE); break; /* staged, never chosen */
        case 5: (void)child(s = trial, true); break;
        case 6: refused_choice(); break;
        case 7: /* another build of the source that runs */
            memcpy(trial, s, SYS_BLOCK_SIZE);
            (void)child(s = trial, true);
            break;
        case 8: /* slots as an image from before approvals wrote them */
            for (uint32_t k = 0; k < SYS_BOOT_SLOTS; k++) {
                slot_at(k)->version = SYS_BOOT_SLOT_SELECTION;
                memset(slot_at(k)->approval, 0, sizeof slot_at(k)->approval);
            }
            break;
        case 9: /* a bad write under current's sound header */
            ((uint8_t*)s)[SYS_BOOT_SLOT_BEDROCK] ^= 1;
            break;
        default: fail("no such edit");
    }
    boot_binding(s, s->binding);
    cell_assert(slots_commit() >= 0);
    SAY("edited selection\n");
}
