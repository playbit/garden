/* Exercise init's selection builder with edges no compiler should emit.
 * ./run.sh incognito=1 _build/tests/selection.bin */
#define cell_main normal_init
#include "apps/init.c"
#undef cell_main

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    const uint8_t             root[32] = { 1 }, binary[32] = { 11 }, other[32] = { 12 };
    struct prepared_selection s;
    struct build_edge         edges[BUILD_EDGES_MAX] = {
        { BUILD_CODE, { 1 } },
        { BUILD_CODE, { 2 } },
        { BUILD_CONTENT, { 3 } },
        { BUILD_CODE, { 2 } }
    };
    selection_begin(&s, root);
    cell_assert(!selection_complete(&s));
    cell_assert(!selection_bind(&s, 0, binary, edges, 4));
    cell_assert(s.count == 3 && s.entries[0].direct == 7);
    /* A cache write may collect before the children have been built. */
    struct sys_boot_slot slot = { 0 };
    struct staging_roots candidate = { .slot = &slot, .selection = s };
    staging = &candidate;
    cell_assert(
        request_names(binary) && request_names(edges[1].hash) && request_names(edges[2].hash));
    staging = NULL;
    cell_assert(!request_names(binary));
    cell_assert(!selection_bind(&s, 1, other, edges, 3));
    cell_assert(s.count == 3 && s.entries[1].direct == 7);
    cell_assert(!selection_complete(&s));
    cell_assert(s.entries[2].kind == BUILD_CONTENT);
    cell_assert(!selection_bind(&s, 2, edges[2].hash, NULL, 0));
    cell_assert(selection_complete(&s));
    cell_assert(selection_bind(&s, 0, other, NULL, 0) == INIT_E_BUILD);
    cell_assert(!memcmp(s.entries[0].binary, binary, 32));
    s.entries[1].direct |= 8; /* missing target */
    cell_assert(!selection_complete(&s));
    s.entries[0].direct = 1; /* unreachable cycle */
    s.entries[1].direct = 7;
    cell_assert(!selection_complete(&s));

    selection_begin(&s, root);
    cell_assert(!selection_bind(&s, 0, other, NULL, 0)); /* independent choice */
    cell_assert(selection_complete(&s));
    selection_begin(&s, root);
    edges[0].kind = BUILD_CONTENT;
    cell_assert(selection_bind(&s, 0, binary, edges, 1) == INIT_E_BUILD);
    selection_begin(&s, root);
    edges[0].kind = 0;
    cell_assert(selection_bind(&s, 0, binary, edges, 1) == SYS_E_UNSUPPORTED);
    selection_begin(&s, root);
    cell_assert(!selection_bind(&s, 0, binary, &edges[2], 1));
    cell_assert(selection_bind(&s, 1, other, NULL, 0) == INIT_E_BUILD);

    /* A service inherits only its subgraph. Reorder the shared content
     * leaf ahead of its parent and keep the back edge to the service. */
    booted.count = booted.bound = 4;
    for (uint32_t i = 0; i < 4; i++) {
        booted.entries[i].code[0] = (uint8_t)i;
        booted.entries[i].kind = i == 2 ? BUILD_CONTENT : BUILD_CODE;
    }
    booted.entries[0].direct = 6;
    booted.entries[1].direct = 12;
    booted.entries[3].direct = 6;
    service_selection(1, &s);
    cell_assert(selection_complete(&s) && s.count == 3);
    cell_assert(s.entries[0].code[0] == 1 && s.entries[0].direct == 6);
    cell_assert(s.entries[1].kind == BUILD_CONTENT && !s.entries[1].direct);
    cell_assert(s.entries[2].code[0] == 3 && s.entries[2].direct == 3);

    /* An unrelated installed range must not consume a binding for a
     * retained manifest. A match can be after a local payload. */
    uint8_t                    descriptor[64] = { 0 };
    struct cell_asset_entry    range = { .length = CELL_ASSET_DESCRIPTOR | 42, .blob = { 3 } };
    struct sys_asset_slot      slots[2] = { { .blob = { 1 } }, { .blob = { 2 } } };
    struct cell_asset_manifest manifest = { (const uint8_t*)slots, 2 };
    catalog = (struct cell_asset_catalog){
        .entries = (const uint8_t*)&range, .payload = descriptor, .count = 1
    };
    cell_assert(!has_installed_range(&manifest));
    range.blob[0] = 2;
    cell_assert(has_installed_range(&manifest));

    /* Fill the last slot, then add one new identity. */
    selection_begin(&s, root);
    for (uint32_t i = 0; i < SYS_SELECTION_MAX; i++)
        edges[i] = (struct build_edge){ BUILD_CODE, { (uint8_t)(i + 1) } };
    cell_assert(!selection_bind(&s, 0, binary, edges, SYS_SELECTION_MAX));
    cell_assert(s.count == SYS_SELECTION_MAX);
    edges[0].hash[0] = SYS_SELECTION_MAX + 1;
    cell_assert(selection_bind(&s, 1, other, edges, 1) == INIT_E_TOOBIG);
    SAY("selection: complete, conflicting, missing and oversized choices "
        "passed\n");
}
