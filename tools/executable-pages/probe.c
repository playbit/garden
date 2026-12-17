/* Linked only into the measurement image. Observe existing RX mappings and
 * take a snapshot before halt, while Bedrock holds the scheduler lock. */
#include "bedrock/bedrock.h"
#include "bedrock/cap.h"
#include "bedrock/linux.h"
#include "bedrock/mem.h"
#include "bedrock/room.h"
#include "lib/sha256.h"

static void field(uint64_t n) {
    print_str(BEDROCK_STDERR, " ");
    print_u64(BEDROCK_STDERR, n);
}

static void end(void) {
    print_str(BEDROCK_STDERR, "\n");
}

int64_t __real_task_map(int, uint64_t, uint64_t, const uint8_t*, int);

int64_t __wrap_task_map(int fd, uint64_t va, uint64_t size, const uint8_t* p, int prot) {
    if (prot != 5)
        return __real_task_map(fd, va, size, p, prot);
    uint64_t start = bedrock_now_ns();
    int64_t  r = __real_task_map(fd, va, size, p, prot);
    uint64_t elapsed = bedrock_now_ns() - start;
    if (!r) {
        print_str(BEDROCK_STDERR, "A9 map");
        field(va);
        field(size);
        field(elapsed);
        end();
    }
    return r;
}

void __real_vm_reap(struct vm*);
void __wrap_vm_reap(struct vm* vm) {
    uint64_t start = bedrock_now_ns();
    __real_vm_reap(vm);
    uint64_t elapsed = bedrock_now_ns() - start;
    print_str(BEDROCK_STDERR, "A9 reap");
    field(elapsed);
    end();
}

static int64_t pagemap(unsigned pid) {
    char     path[32] = "/proc/";
    unsigned n = 6;
    if (pid) {
        unsigned scale = 1000000000;
        while (scale > pid)
            scale /= 10;
        for (; scale; scale /= 10)
            path[n++] = '0' + (pid / scale) % 10;
    } else {
        memcpy(path + n, "self", 4);
        n += 4;
    }
    memcpy(path + n, "/pagemap", 9);
    int64_t fd = linux_openat(LINUX_AT_FDCWD, path, LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (fd < 0)
        bedrock_die("A9 open pagemap");
    return fd;
}

/* Same Linux pagemap format as bedrock/gpu.c. A dash means no present PTE.
 * Read both views before hashing, without touching a byte of the task. */
static void frames(const char* name, int64_t fd, uintptr_t va, uint64_t bytes) {
    uint64_t entries[128];
    for (uint64_t off = 0; off < bytes; off += room_page() * 128) {
        uint64_t n = (bytes - off) / room_page();
        if (n > 128)
            n = 128;
        uint64_t pos = (va + off) / room_page() * 8;
        if (linux_pread64(fd, entries, 8 * n, pos) != (int64_t)(8 * n))
            bedrock_die("A9 read pagemap");
        print_str(BEDROCK_STDERR, name);
        for (unsigned i = 0; i < n; i++) {
            if (entries[i] >> 63)
                field(entries[i] & ((UINT64_C(1) << 55) - 1));
            else
                print_str(BEDROCK_STDERR, " -");
        }
        end();
    }
}

static void snapshot(struct cell* c, int64_t self) {
    const struct object* o = object_at(c->binary_object);
    int64_t              fd = pagemap(c->vm.pid);
    print_str(BEDROCK_STDERR, "A9 cell");
    field(c->index);
    field(c->binary_object);
    field(c->binary_size);
    field(c->ram_shared);
    field(o->writers);
    print_str(BEDROCK_STDERR, " ");
    print_str(BEDROCK_STDERR, c->path);
    end();
    frames("A9 runtime", fd, SYS_RUNTIME_IPA, room_page());
    frames("A9 task", fd, SYS_CELL_RAM_IPA, c->ram_shared);
    frames("A9 object", self, (uintptr_t)o->host, c->ram_shared);
    if (linux_close(fd) < 0)
        bedrock_die("A9 close pagemap");
    uint8_t hash[32];
    sha256(o->host, c->binary_size, hash);
    print_str(BEDROCK_STDERR, "A9 digest");
    for (unsigned i = 0; i < sizeof hash; i++)
        field(hash[i]);
    end();
}

/* Time scratch operations only. Never change any live mapping or object. */
static void costs(const uint8_t* p) {
    uint8_t *slot, *copy;
    uint64_t size = room_page();
    if (vm_alloc_host(SYS_MAP_ALIGN, &slot) || vm_alloc_host(SYS_MAP_ALIGN, &copy))
        bedrock_die("A9 scratch");
    for (unsigned i = 0; i < 32; i++) {
        memcpy(copy, p, size);
        uint64_t a = bedrock_now_ns();
        if (vm_view(slot, size, copy))
            bedrock_die("A9 scratch view");
        uint64_t b = bedrock_now_ns();
        if (vm_view(slot, size, NULL))
            bedrock_die("A9 scratch restore");
        uint64_t d = bedrock_now_ns();
        if (task_discard(copy, size))
            bedrock_die("A9 scratch discard");
        uint64_t e = bedrock_now_ns();
        print_str(BEDROCK_STDERR, "A9 scratch");
        field(b - a);
        field(d - b);
        field(e - d);
        end();
    }
    vm_extent_free(copy, SYS_MAP_ALIGN);
    vm_extent_free(slot, SYS_MAP_ALIGN);
}

/* Scratch index for one pass over distinct live executable objects.
 * Keep 64 digest bits for lookup. Always compare the entire candidate. */
static void discover(void) {
    static struct {
        uint64_t       key;
        const uint8_t* bytes;
    } table[8192];
    uint64_t start = bedrock_now_ns();
    memset(table, 0, sizeof table);
    unsigned matches = 0;
    for (unsigned i = 0; i < bedrock_cell_count; i++) {
        struct cell* c = bedrock_cell(i);
        if (!c->vm_made || !c->ram_shared)
            continue;
        unsigned j = 0;
        for (; j < i; j++) {
            struct cell* prior = bedrock_cell(j);
            if (prior->vm_made && prior->binary_object == c->binary_object)
                break;
        }
        if (j != i)
            continue;
        const uint8_t* p = object_at(c->binary_object)->host;
        for (uint64_t off = 0; off < c->ram_shared; off += room_page()) {
            uint8_t digest[32];
            sha256(p + off, room_page(), digest);
            uint64_t key;
            memcpy(&key, digest, sizeof key);
            unsigned k = 0;
            for (; k < 8192; k++) {
                unsigned slot = (key + k) % 8192;
                if (!table[slot].bytes) {
                    table[slot].bytes = p + off;
                    table[slot].key = key;
                    break;
                }
                if (table[slot].key == key && !memcmp(table[slot].bytes, p + off, room_page())) {
                    matches++;
                    break;
                }
            }
            if (k == 8192)
                bedrock_die("A9 index full");
        }
    }
    uint64_t elapsed = bedrock_now_ns() - start;
    print_str(BEDROCK_STDERR, "A9 index");
    field(matches);
    field(elapsed);
    end();
}

static void scan(void) {
    uint64_t pages = 0, compare = 0, hash = 0;
    uint8_t  digest[32];
    for (unsigned i = 0; i < bedrock_cell_count; i++) {
        struct cell* c = bedrock_cell(i);
        if (!c->vm_made || !c->ram_shared)
            continue;
        const uint8_t* p = object_at(c->binary_object)->host;
        uint64_t       n = c->ram_shared;
        pages += n / room_page();
        uint64_t a = bedrock_now_ns();
        for (uint64_t off = 0; off < n; off += room_page())
            sha256(p + off, room_page(), digest);
        hash += bedrock_now_ns() - a;
        a = bedrock_now_ns();
        for (uint64_t off = 0; off < n; off += room_page())
            if (memcmp(p + off, c->ram + off, room_page()))
                bedrock_die("A9 different view");
        compare += bedrock_now_ns() - a;
    }
    print_str(BEDROCK_STDERR, "A9 scan");
    field(pages);
    field(hash);
    field(compare);
    end();
}

_Noreturn void __real_bedrock_halt(int);
_Noreturn void __wrap_bedrock_halt(int again) {
    int64_t self = pagemap(0);
    print_str(BEDROCK_STDERR, "A9 page");
    field(room_page());
    end();
    for (unsigned i = 0; i < bedrock_cell_count; i++) {
        struct cell* c = bedrock_cell(i);
        if (c->vm_made)
            snapshot(c, self);
    }
    if (linux_close(self) < 0)
        bedrock_die("A9 close self");
    for (unsigned i = 0; i < 6; i++) {
        discover();
        scan();
    }
    costs(object_at(bedrock_cell(SYS_BOOT_BINARIES_MAX)->binary_object)->host);
    __real_bedrock_halt(again);
}
