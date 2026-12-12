/* tests/memory: the M1 step 4 test (docs/m1.md section 5). One cell creates
 * a Memory object, maps it, writes every word, reads every word back, maps
 * the same handle again and gets the same address, and checks that Bedrock
 * refuses what it should: an unaligned size, a stale handle, handle 0, and
 * more than the pool holds. Then an object of two blocks, which is mapped
 * on a block boundary after the smaller one (cell/sys.h, the window
 * region). */
#include "cell/cell.h"

#define SIZE (1024 * 1024) /* 1 MiB: 256 pages in one level-3 table */

static void put_str(const char* s) {
    uint64_t n = 0;
    while (s[n] != 0) {
        n++;
    }
    cell_write(s, n);
}

static void put_u64(uint64_t v) {
    char     buf[20];
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + v % 10);
        v /= 10;
    } while (v != 0);
    cell_write(buf + i, sizeof buf - i);
}

static void put_hex(uint64_t v) {
    static const char digits[] = "0123456789abcdef";
    char              buf[18] = "0x";
    for (uint64_t i = 0; i < 16; i++) {
        buf[2 + i] = digits[(v >> (60 - 4 * i)) & 0xf];
    }
    cell_write(buf, sizeof buf);
}

static void fail(const char* what) {
    put_str("memory: ");
    put_str(what);
    put_str("\n");
    cell_exit(1);
}

static uint64_t pattern(uint64_t i, uint64_t salt) {
    return (i * 0x9E3779B97F4A7C15ull) ^ salt; /* neither zero nor the index */
}

void cell_main(const struct sys_boot_info* boot) {
    (void)boot;
    int64_t h = cell_mem_create(SIZE);
    if (h <= 0) {
        fail("MEM_CREATE failed");
    }
    struct sys_mem_info info;
    volatile uint64_t*  p = cell_mem_map(h, &info);
    if (p == NULL) {
        fail("MEM_MAP failed");
    }
    if (info.size != SIZE || info.rights != (SYS_RIGHT_READ | SYS_RIGHT_WRITE)) {
        fail("MEM_MAP reported the wrong size or rights");
    }
    put_str("memory: ");
    put_u64(SIZE);
    put_str(" bytes, handle ");
    put_hex((uint64_t)h);
    put_str(", mapped at ");
    put_hex((uint64_t)(uintptr_t)p);
    put_str("\n");

    uint64_t words = SIZE / sizeof(uint64_t);
    for (uint64_t i = 0; i < words; i++) {
        p[i] = pattern(i, (uint64_t)h);
    }
    for (uint64_t i = 0; i < words; i++) {
        if (p[i] != pattern(i, (uint64_t)h)) {
            fail("read back the wrong value");
        }
    }
    put_str("memory: wrote and read back every word\n");

    /* A size query on a held object leaves the next window available. */
    int64_t queried = cell_mem_create(SYS_PAGE_SIZE);
    if (queried < 0 || hcall(SYS_OP_MEM_MAP, (uint64_t)queried, 0, 0, 0, 0, 0) != SYS_PAGE_SIZE) {
        fail("Memory size query failed");
    }
    int64_t following = cell_mem_create(SYS_PAGE_SIZE);
    if (following < 0 || (uintptr_t)cell_mem_map(following, NULL) != (uintptr_t)p + SIZE) {
        fail("Memory size query reserved window space");
    }
    if (cell_cap_drop(queried) != 0 || cell_cap_drop(following) != 0) {
        fail("drop after size query failed");
    }

    if (cell_mem_map(h, NULL) != (void*)p) {
        fail("a second MEM_MAP gave another address");
    }
    if (cell_mem_create(SIZE + 1) != SYS_E_INVALID) {
        fail("MEM_CREATE took a size that is not whole pages");
    }
    if (cell_mem_create(SYS_MEMORY_SIZE_MAX + SYS_PAGE_SIZE) != SYS_E_INVALID) {
        fail("MEM_CREATE took a size past the largest object's");
    }
    if (cell_mem_create(SYS_MEMORY_SIZE_MAX) != SYS_E_FULL) {
        fail("MEM_CREATE took more than its slot's share of memory holds");
    }
    uint64_t later = SYS_HANDLE(
        SYS_HANDLE_GENERATION((uint64_t)h) + 1, SYS_HANDLE_INDEX((uint64_t)h));
    if (cell_mem_map((int64_t)later, NULL) != NULL) {
        fail("MEM_MAP took a handle with a generation that never was");
    }
    if (cell_mem_map(0, NULL) != NULL) {
        fail("MEM_MAP took handle 0");
    }

    int64_t        ro = cell_cap_clone(h, SYS_RIGHT_READ);
    static uint8_t copy[8];
    uint64_t       end = SIZE - sizeof copy;
    if (ro < 0 || !cell_mem_copy(ro, (int64_t)end, copy, sizeof copy, SYS_RIGHT_READ)
        || memcmp(copy, (const void*)&p[words - 1], sizeof copy))
        fail("bounded read from a read-only grant failed");
    copy[0] ^= 1;
    if (cell_mem_copy(ro, (int64_t)end, copy, sizeof copy, SYS_RIGHT_WRITE)
        || !cell_mem_copy(h, (int64_t)end, copy, sizeof copy, SYS_RIGHT_WRITE)
        || memcmp(copy, (const void*)&p[words - 1], sizeof copy))
        fail("bounded write ignored its rights or changed the wrong bytes");
    if (hcall(SYS_OP_MEM_COPY, h, UINT64_MAX, (uintptr_t)copy, 8, SYS_RIGHT_READ, 0) != SYS_E_BOUNDS
        || hcall(SYS_OP_MEM_COPY, h, end + 1, (uintptr_t)copy, 8, SYS_RIGHT_READ, 0) != SYS_E_BOUNDS
        || hcall(SYS_OP_MEM_COPY, h, 0, SYS_WINDOW_IPA, 8, SYS_RIGHT_READ, 0) != SYS_E_BOUNDS
        || hcall(SYS_OP_MEM_COPY, h, 0, (uintptr_t)copy, SYS_MEM_COPY_MAX + 1, SYS_RIGHT_READ, 0)
               != SYS_E_INVALID
        || hcall(SYS_OP_MEM_COPY, h, 0, (uintptr_t)copy, 8, 0, 0) != SYS_E_INVALID)
        fail("bounded copy admitted an invalid range or direction");
    if (cell_mem_frozen(ro, NULL) != NULL)
        fail("frozen map admitted a writable alias");
    uint64_t marker = p[0];
    if (cell_cap_drop(h) != 0)
        fail("drop writer failed");
    const uint64_t* frozen = cell_mem_frozen(ro, &info);
    if (!frozen || info.rights != SYS_RIGHT_READ || frozen[0] != marker || cell_cap_drop(ro) != 0)
        fail("read after dropping the final writer failed");

    /* A mapping of a block or more is where its host memory is in a block,
     * and such an object is a mapping of Bedrock's own that begins on one: the
     * host can then back it with stage-2 blocks, and the runtime maps each
     * with one level-2 block entry. The cell sees the boundary. */
    int64_t            big = cell_mem_create(2 * SYS_BLOCK_SIZE);
    volatile uint64_t* q = cell_mem_map(big, NULL);
    if (big <= 0 || q == NULL) {
        fail("an object of two blocks was not created and mapped");
    }
    if ((uint64_t)(uintptr_t)q % SYS_BLOCK_SIZE != 0) {
        fail("an object of two blocks is not mapped on a block boundary");
    }
    uint64_t last = 2 * SYS_BLOCK_SIZE / sizeof(uint64_t) - 1;
    q[0] = pattern(0, (uint64_t)big);
    q[last] = pattern(last, (uint64_t)big);
    if (q[0] != pattern(0, (uint64_t)big) || q[last] != pattern(last, (uint64_t)big)) {
        fail("read back the wrong value from the object of two blocks");
    }
    put_str("memory: two blocks mapped at ");
    put_hex((uint64_t)(uintptr_t)q);
    put_str("\n");
    put_str("memory: ok\n");
    cell_exit(0);
}
