static void study_hash(const uint8_t* id) {
    static const char digits[] = "0123456789abcdef";
    char              text[65] = { 0 };
    for (unsigned i = 0; i < 32; i++) {
        text[2 * i] = digits[id[i] >> 4];
        text[2 * i + 1] = digits[id[i] & 15];
    }
    put_str(text);
}

/* Only automatic starts can confirm. A failure ends this boot. Each
 * subsequent power-on independently chooses from the committed state. */
static void start_selected(void) {
    if (!slots_map())
        fail("unrecognized foundation");
    if (return_previous) {
        root_slot = GOOD;
        restore_previous();
    }
    if (explicit_root) {
        const unsigned order[] = { CANDIDATE, GOOD, NEXT };
        root_slot = REFERENCES;
        for (unsigned i = 0; i < 3; i++)
            if (slot_root(order[i]) && !memcmp(requested, view[order[i]].root, 32)) {
                root_slot = order[i];
                break;
            }
    } else if (!slot_root(NEXT))
        root_slot = GOOD;
    else if (memcmp(view[NEXT].binding, view[GOOD].binding, 32)) {
        struct selection next = owner->choice;
        if (next.attempts >= SYS_BOOT_ATTEMPTS_MAX)
            root_slot = GOOD;
        else {
            next.attempts++;
            if (publish_choice(next, NULL) < 0)
                root_slot = GOOD;
            else
                promote_source = true;
        }
    }
    if (root_slot >= REFERENCES || !slot_root(root_slot))
        fail("no eligible prepared system");
    const struct sys_boot_slot* s = slot_at(root_slot);
    SAY("study root ");
    study_hash(s->root);
    SAY(" build ");
    study_hash(s->binding);
    SAY(" via ");
    put_u64(root_slot);
    SAY(" attempts ");
    put_u64(owner->choice.attempts);
    SAY("\n");
    source_boot(s);
}
