/* Disposable experiment. Use the existing source header as an immutable
 * manifest. The indices below are views for the existing gateway protocol. */
enum { NEXT, GOOD, CANDIDATE, PREVIOUS, REFERENCES };
struct selection {
    uint8_t  bedrock[32], init[32];
    uint64_t revision;
    uint32_t attempts, reserved;
    uint8_t  ref[REFERENCES][32];
};
struct bank {
    struct selection     choice;
    struct sys_boot_slot prepared[REFERENCES];
};
struct directory {
    struct bank banks[2];
};
_Static_assert(sizeof(struct selection) == 208, "selection");
_Static_assert(sizeof(struct directory) == 10656, "two foundations");

static struct directory*    disk;
static struct bank*         owner;
static struct sys_boot_slot view[REFERENCES];
static const uint8_t        empty_id[32];
static uint8_t              slot_hashes[2 * REFERENCES * 2 * BOOT_PROGRAMS_MAX][32];
static uint32_t             slot_hash_count;

static bool root_header(const struct sys_boot_slot* s) {
    if (s->magic != SYS_BOOT_SLOT_MAGIC || s->version != SYS_BOOT_SLOT_SOURCE
        || s->state != SYS_BOOT_SLOT_ROOT || s->line_len || !s->program_count
        || s->program_count > BOOT_PROGRAMS_MAX)
        return false;
    uint8_t binding[32];
    boot_binding(s, binding);
    return !memcmp(binding, s->binding, 32);
}

static bool same_owner(const struct sys_boot_slot* a, const struct sys_boot_slot* b) {
    return !memcmp(a->bedrock_hash, b->bedrock_hash, 32) && !memcmp(a->init_hash, b->init_hash, 32);
}

static const struct sys_boot_slot* resolve_ref(const struct bank* b, unsigned k) {
    const uint8_t* id = b->choice.ref[k];
    if (memcmp(id, empty_id, 32)) {
        for (unsigned i = 0; i < REFERENCES; i++)
            if (!memcmp(b->prepared[i].binding, id, 32))
                return &b->prepared[i];
    }
    return NULL;
}

/* No unknown record may be ignored during a sweep. */
static bool valid_bank(const struct bank* b) {
    if (b->choice.attempts > SYS_BOOT_ATTEMPTS_MAX)
        return false;
    for (unsigned i = 0; i < REFERENCES; i++) {
        const struct sys_boot_slot* s = resolve_ref(b, i);
        if (!s) {
            if (memcmp(b->choice.ref[i], empty_id, 32))
                return false;
        } else if (
            !b->choice.revision || !root_header(s) || s->attempts
            || memcmp(b->choice.bedrock, s->bedrock_hash, 32)
            || memcmp(b->choice.init, s->init_hash, 32))
            return false;
    }
    return true;
}

static void refresh(void) {
    memset(view, 0, sizeof view);
    for (unsigned i = 0; i < REFERENCES; i++) {
        const struct sys_boot_slot* s = resolve_ref(owner, i);
        if (s) {
            view[i] = *s;
            /* The existing conditional protocol hashes the whole header.
             * Replacing a candidate then restoring it invalidates review. */
            memcpy(view[i].zero, &owner->choice.revision, sizeof(uint64_t));
        }
    }
    view[NEXT].attempts = owner->choice.attempts;
}

static struct bank* slots_map(void) {
    if (owner)
        return owner;
    if (!memcmp(bedrock_digest, empty_id, 32) || !memcmp(bootstrap_digest, empty_id, 32))
        return NULL;
    if (!disk)
        disk = cell_space_map(boot_space, 0, 1);
    if (!disk)
        return NULL;
    struct bank* free_bank = NULL;
    struct bank* mine = NULL;
    for (unsigned i = 0; i < 2; i++) {
        struct bank* b = &disk->banks[i];
        if (!valid_bank(b))
            return NULL;
        if (!b->choice.revision)
            free_bank = b;
        else if (
            !memcmp(b->choice.bedrock, bedrock_digest, 32)
            && !memcmp(b->choice.init, bootstrap_digest, 32))
        {
            if (mine)
                return NULL;
            mine = b;
        }
    }
    owner = mine ? mine : free_bank;
    if (owner)
        refresh();
    return owner;
}

static struct sys_boot_slot* slot_at(unsigned k) {
    return &view[k];
}

static bool slot_root(unsigned k) {
    return root_header(slot_at(k));
}

static bool running_slot(unsigned k) {
    return system_root.ready && slot_root(k) && !memcmp(launch_build, view[k].binding, 32);
}

static int64_t slot_hashes_load(void) {
    if (!slots_map())
        return SYS_E_INVALID;
    slot_hash_count = 0;
    for (unsigned i = 0; i < 2; i++) {
        const struct bank* b = &disk->banks[i];
        if (!valid_bank(b))
            return SYS_E_INVALID;
        for (unsigned k = 0; k < REFERENCES; k++) {
            const struct sys_boot_slot* s = resolve_ref(b, k);
            if (!s)
                continue;
            for (unsigned j = 0; j < s->program_count; j++) {
                memcpy(slot_hashes[slot_hash_count++], s->programs[j].binary, 32);
                memcpy(slot_hashes[slot_hash_count++], s->programs[j].code, 32);
            }
        }
    }
    return 0;
}

static bool retained_id(const struct bank* b, const uint8_t id[32]) {
    for (unsigned k = 0; k < REFERENCES; k++)
        if (!memcmp(id, b->choice.ref[k], 32))
            return true;
    return false;
}

/* Construct the next state in RAM. Only preparation installs a manifest.
 * A selection or an attempt edits just the reference record. */
static int64_t publish_choice(struct selection next, const struct sys_boot_slot* prepared) {
    if (next.revision == UINT64_MAX || next.revision != owner->choice.revision)
        return INIT_E_CHANGED;
    next.revision++;
    memcpy(next.bedrock, bedrock_digest, 32);
    memcpy(next.init, bootstrap_digest, 32);
    struct bank after = *owner;
    after.choice = next;
    struct sys_boot_slot* free_record = NULL;
    for (unsigned i = 0; i < REFERENCES; i++) {
        struct sys_boot_slot* s = &after.prepared[i];
        if (!s->magic || !retained_id(&after, s->binding)) {
            memset(s, 0, sizeof *s);
            free_record = s;
        }
    }
    if (prepared && !resolve_ref(&after, CANDIDATE)) {
        if (!free_record)
            return SYS_E_FULL;
        *free_record = *prepared;
    }
    if (!valid_bank(&after))
        return SYS_E_INVALID;
    int64_t r = cell_space_prepare(disk);
    if (r < 0)
        return r;
    struct bank before = *owner;
    *owner = after;
    r = slots_commit();
    if (r < 0) {
        *owner = before;
        return slots_restored(r);
    }
    refresh();
    return 0;
}

static int64_t stage_write(struct sys_boot_slot* h) {
    struct selection next = owner->choice;
    memcpy(next.ref[CANDIDATE], h->binding, 32);
    return publish_choice(next, h);
}

static int64_t write_current(const struct sys_boot_slot* target) {
    struct selection next = owner->choice;
    memcpy(next.ref[NEXT], target->binding, 32);
    next.attempts = 0;
    return publish_choice(next, NULL);
}

static int64_t good(void) {
    if (!promote_source || !root_boot || root_slot != NEXT || !running_slot(NEXT))
        return SYS_E_INVALID;
    struct selection next = owner->choice;
    memcpy(next.ref[PREVIOUS], next.ref[GOOD], 32);
    memcpy(next.ref[GOOD], next.ref[NEXT], 32);
    next.attempts = 0;
    return publish_choice(next, NULL);
}
