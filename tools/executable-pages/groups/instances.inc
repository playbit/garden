    /* The ordinary export is complete. Rebuild the root's hash graph now
     * that hashing can no longer change any emitted input. lang/hash.c
     * indexes concrete function instances at DEFS_MAX + g. */
    uint8_t root_hash[SHA256_SIZE];
    if (!program || hash_code(w.hs, ck, ck->root, root_hash) != HASH_OK)
        return 1;
    for (uint32_t i = 0; i < w.nentry; i++) {
        char name[DEF_STR_MAX];
        const struct hnode* node = &w.hs->nodes[DEFS_MAX + w.graph[i]];
        printf("%u %s %u %u ", i + 1, def_str(ck, w.entry[i], name), w.stack_plan[i], w.relative[i]);
        if (node->unit) {
            for (unsigned j = 0; j < SHA256_SIZE; j++)
                printf("%02x", node->hash[j]);
        } else {
            putchar('-');
        }
        putchar('\n');
    }
