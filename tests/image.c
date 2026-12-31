/* Run as init with first=0. Each attempt supplies a separate frozen Memory. */
#define cell_main normal_init
#include "apps/init.c"
#undef cell_main

#define ARTIFACT (SYS_RUNTIME_HEADER + 12)

/* A frozen runtime artifact with exports in three instructions, and its
 * digest into id. n makes the bytes of each one its own. */
static int64_t artifact(uint8_t n, uint8_t id[32]) {
    uint8_t  bytes[ARTIFACT] = SYS_RUNTIME_TAG;
    uint8_t* p = bytes + sizeof SYS_RUNTIME_TAG;
    memcpy(p, (const void*)(uintptr_t)(SYS_CELL_ENTRY_IPA + SYS_BINARY_ISA), 4);
    p += 4;
    static const char names[3][7] = { "memcmp", "memcpy", "memset" };
    for (uint64_t i = 0; i < 3; i++, p += 15) {
        uint64_t address = SYS_RUNTIME_IPA + 4 * i;
        memcpy(p, names[i], 7);
        memcpy(p + 7, &address, 8);
    }
    p[0] = n;
    sha256(bytes, sizeof bytes, id);
    int64_t writer = cell_mem_create(SYS_PAGE_SIZE);
    cell_assert(writer > 0);
    memcpy(cell_mem_map(writer, NULL), bytes, sizeof bytes);
    int64_t frozen = cell_cap_clone(writer, SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE);
    cell_assert(frozen > 0);
    drop(writer);
    return frozen;
}

/* An Image linked against another runtime takes that artifact and no
 * other, holds it, and is found again without it. */
static void check_runtime(void) {
    uint8_t  id[32], other[32];
    int64_t  runtime = artifact(1, id), wrong = artifact(2, other);
    uint64_t size = 2 * SYS_PAGE_SIZE;
    int64_t  writer = cell_mem_create(size);
    cell_assert(runtime > 0 && wrong > 0 && writer > 0);
    uint8_t* bytes = cell_mem_map(writer, NULL);
    uint64_t blocks = (size + SYS_POOL_MIN + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE;
    memcpy(bytes + SYS_BINARY_RAM, &blocks, sizeof blocks);
    memcpy(bytes + SYS_BINARY_RUNTIME, id, 32);
    memcpy(
        bytes + SYS_BINARY_ISA, (const void*)(uintptr_t)(SYS_CELL_ENTRY_IPA + SYS_BINARY_ISA), 4);
    struct sys_program t = { .magic = SYS_PROGRAM_MAGIC, .key.code = { 9 } };
    memcpy(bytes + size - sizeof t, &t, sizeof t);
    struct sys_image_id image;
    memcpy(image.code, t.key.code, 32);
    sha256(bytes, size, image.binary);
    int64_t frozen = cell_cap_clone(writer, SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE);
    drop(writer);
    uint64_t       a = (uintptr_t)&image, whole = (uint64_t)ARTIFACT << SYS_IMAGE_RUNTIME_SHIFT;
    const uint64_t cases[][4] = {
        /* c, d, f and whether it is taken */
        { (uint64_t)frozen, size, 0, 0 }, /* Bedrock's runtime is not the one it names */
        { (uint64_t)frozen, size | whole, (uint64_t)wrong, 0 },
        { (uint64_t)frozen, size | whole, 0, 0 },
        { (uint64_t)frozen, size, (uint64_t)runtime, 0 },
        { (uint64_t)frozen, size | (whole - (SYS_U64(1) << 32)), (uint64_t)runtime, 0 },
        { (uint64_t)frozen, size | SYS_U64(8192) << 32, (uint64_t)runtime, 0 },
        { (uint64_t)frozen, size | whole, (uint64_t)frozen, 0 },
        { (uint64_t)frozen, size | whole, SYS_IMAGE_CONTENT, 0 },
        { 0, whole, (uint64_t)runtime, 0 },
        { 0, 0, (uint64_t)runtime, 0 },
        { (uint64_t)frozen, size | whole, (uint64_t)runtime, 1 },
    };
    for (uint32_t i = 0; i < sizeof cases / sizeof *cases; i++) {
        const uint64_t* c = cases[i];
        int64_t         h = hcall(SYS_OP_PROGRAM_IMAGE, instance_, a, c[0], c[1], 0, c[2]);
        cell_assert(c[3] ? h > 0 : h < 0);
        if (h > 0) {
            drop(runtime); /* the Image has its own hold */
            int64_t again = hcall(SYS_OP_PROGRAM_IMAGE, instance_, a, 0, 0, 0, 0);
            cell_assert(again > 0);
            drop(h);
            drop(again);
        }
        cell_assert(!hcall(SYS_OP_PROGRAM_IMAGE, instance_, a, 0, 0, 0, 0));
    }
    drop(wrong);
    drop(frozen);
}

static void check_image(uint64_t size, bool corrupt) {
    int64_t writer = cell_mem_create(cell_asset_memory_size(size));
    cell_assert(writer > 0);
    uint8_t* bytes = cell_mem_map(writer, NULL);
    cell_assert(bytes != NULL);
    uint64_t blocks = (size + SYS_POOL_MIN + SYS_BLOCK_SIZE - 1) / SYS_BLOCK_SIZE;
    memcpy(bytes + SYS_BINARY_RAM, &blocks, sizeof blocks);
    memcpy(
        bytes + SYS_BINARY_RUNTIME,
        (const void*)(uintptr_t)(SYS_CELL_ENTRY_IPA + SYS_BINARY_RUNTIME),
        32);
    struct sys_program t = { .magic = SYS_PROGRAM_MAGIC, .key.code = { 7 } };
    memcpy(bytes + size - sizeof t, &t, sizeof t);
    struct sys_image_id image;
    memcpy(image.code, t.key.code, 32);
    sha256(bytes, size, image.binary);
    if (corrupt)
        image.binary[31] ^= 1;

    int64_t frozen = cell_cap_clone(writer, SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE);
    cell_assert(frozen > 0);
    drop(writer);
    int64_t h = hcall(SYS_OP_PROGRAM_IMAGE, instance_, (uintptr_t)&image, frozen, size, 0, 0);
    if (corrupt || size > SYS_PROGRAM_SIZE_MAX) {
        cell_assert(h == SYS_E_INVALID);
    } else {
        cell_assert(h > 0);
        int64_t again = hcall(SYS_OP_PROGRAM_IMAGE, instance_, (uintptr_t)&image, 0, 0, 0, 0);
        cell_assert(again > 0);
        drop(h);
        drop(again);
        cell_assert(!hcall(SYS_OP_PROGRAM_IMAGE, instance_, (uintptr_t)&image, 0, 0, 0, 0));
    }
    drop(frozen);
}

void cell_main(const struct sys_boot_info* boot) {
    boot_cap = (int64_t)boot->boot_cap;
    cell_assert(boot_cap > 0);
    cell_msg_recv(boot_cap, SYS_CQ_ENTRIES);
    read_boot();
    uint64_t size = SYS_PROGRAM_SIZE_MAX;
    check_image(size + 1, false);
    check_image(size, true);
    check_image(size, false);
    check_runtime();
    SAY("image: limit, digest, runtime, live reuse and release passed\n");
}
