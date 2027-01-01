/* tests/sim/replica_cell.c: the cell runtime for one device of the replica
 * explorer, on the Mac. The C that lang emits asks its runtime for little:
 * data stacks at fixed addresses, a page pool, records, a clock and a place
 * to print. Here they are as plain as that. Nothing in this file knows a
 * filesystem, and a call that no test needs ends the device. */
#include "tests/sim/replicas.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <unistd.h>

#include "cell/cell.h"
#include "cell/record_internal.h"
#include "lib/kv.h"
#include "lib/sha256.h"

static struct device* dev;
static int            ask_fd, answer_fd;

static _Noreturn void stop(const char* what) {
    int n = snprintf(
        dev->answer + dev->answer_size, ANSWER_MAX - dev->answer_size, "host: %s\n", what);
    if (n > 0)
        dev->answer_size += (uint32_t)n;
    abort();
}

/* ---- data stacks and pages ---- */

void* cell_stack_base(uint32_t k) {
    return (void*)(uintptr_t)(SYS_DATA_STACK_VA + (uint64_t)k * SYS_DATA_STACK_STRIDE);
}
void cell_stack_trim(uint32_t k, uint64_t top) {
    (void)k, (void)top;
}
void cell_stack_claim(const void* end) {
    (void)end;
}

/* Nothing here takes a stack's pages back, so none is ever stale. */
uint64_t cell_stack_used;
uint64_t cell_stack_stale;
void*    cell_stack_activate(uint32_t k, uint64_t size) {
    (void)k, (void)size;
    stop("a stale stack");
}
void* cell_stack_held(uint32_t k, uint64_t size) {
    (void)k, (void)size;
    stop("a stale stack");
}
void cell_stack_offer_free(void) {
    stop("a stale stack");
}
void* cell_pool_run(uint32_t pages) {
    void* p = mmap(
        NULL, (size_t)pages * SYS_PAGE_SIZE, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
    return p == MAP_FAILED ? NULL : p;
}

static bool fits(int64_t extent, int64_t offset, int64_t size) {
    return offset >= 0 && offset <= extent && size >= 0 && size <= extent - offset;
}

/* ---- memory that sessions hand each other ---- */

#define MEMORIES 4 /* a copy makes three handles */

/* A handle is an index from 1 on. What its last handle holds goes with it. */
static struct memory {
    uint8_t* bytes;
    uint64_t size;
    uint32_t rights;
} memory[MEMORIES];

static struct memory* memory_of(int64_t handle, uint32_t rights) {
    if (handle < 1 || handle > MEMORIES || !memory[handle - 1].bytes
        || (memory[handle - 1].rights & rights) != rights)
        return NULL;
    return &memory[handle - 1];
}

static int64_t memory_new(struct memory m) {
    for (int64_t i = 0; i < MEMORIES; i++)
        if (!memory[i].bytes) {
            memory[i] = m;
            return i + 1;
        }
    stop("more memory than a copy needs");
}

static void memory_drop(int64_t handle) {
    struct memory* m = memory_of(handle, 0);
    if (!m)
        return;
    struct memory was = *m;
    *m = (struct memory){ 0 };
    uint32_t rights = 0;
    for (int i = 0; i < MEMORIES; i++)
        if (memory[i].bytes == was.bytes)
            rights |= memory[i].rights;
    if (!rights)
        munmap(was.bytes, was.size);
    else if (!(rights & SYS_RIGHT_WRITE)) /* what is left can only read */
        mprotect(was.bytes, was.size, PROT_READ);
}

/* Between two operations no copy is under way. */
static void memory_done(void) {
    for (int i = 0; i < MEMORIES; i++)
        if (memory[i].bytes)
            stop("memory that nothing dropped");
}

void* cell_mem_map(int64_t handle, struct sys_mem_info* info) {
    struct memory* m = memory_of(handle, 0);
    if (m && info)
        *info = (struct sys_mem_info){ m->size, m->rights };
    return m ? m->bytes : NULL;
}

int cell_mem_copy(int64_t h, int64_t offset, uint8_t* data, int64_t size, uint32_t right) {
    struct memory* m = memory_of(h, right);
    if (!m || size > SYS_MEM_COPY_MAX || !fits((int64_t)m->size, offset, size))
        return 0;
    if (right == SYS_RIGHT_WRITE)
        memcpy(m->bytes + offset, data, (size_t)size);
    else
        memcpy(data, m->bytes + offset, (size_t)size);
    return 1;
}

/* ---- records ---- */

static uint32_t stage_size; /* staged at the arena's free end; 0 is none */
static struct {
    uint8_t* bytes;
    int64_t  size;
} draft[RECORD_DRAFTS];
static int     adopted = -1;
static int64_t adopted_size;

/* Every call that changes the store passes here first: the power can go, or
 * the call can be refused, before it has done anything. */
static int64_t change(void) {
    dev->writes++;
    if (dev->writes == dev->cut)
        _exit(EXIT_CUT);
    return dev->writes == dev->refuse ? dev->refusal : 0;
}

static const struct commit* find(const uint8_t* key) {
    for (uint32_t i = dev->disk.count; i > 0; i--) {
        const struct commit* c = &dev->disk.commit[i - 1];
        if (!memcmp(c->key, key, 32))
            return c->size ? c : NULL;
    }
    return NULL;
}

static void commit(const uint8_t* key, uint32_t at, uint32_t size, bool sync) {
    struct disk* d = &dev->disk;
    if (d->count == COMMITS_MAX)
        stop("the store's log is full");
    struct commit* c = &d->commit[d->count];
    memcpy(c->key, key, 32);
    c->at = at;
    c->size = size;
    d->count++;
    if (sync)
        d->durable = d->count;
}

int64_t cell_record_stage(int64_t size) {
    if (stage_size || adopted >= 0)
        return KV_E_BUSY;
    if (size <= 0 || size > ARENA_SIZE)
        return SYS_E_BOUNDS;
    int64_t r = change();
    if (r < 0)
        return r;
    if (size > ARENA_SIZE - dev->disk.used)
        stop("the store's arena is full");
    stage_size = (uint32_t)size;
    memset(dev->disk.arena + dev->disk.used, 0, stage_size);
    return 0;
}

static int64_t draft_write(int slot, int64_t offset, const uint8_t* src, int64_t size) {
    if (!draft[slot].bytes && !(draft[slot].bytes = calloc(1, SYS_BLOCK_SIZE)))
        stop("no memory for a draft");
    if (!fits(SYS_BLOCK_SIZE, offset, size))
        stop("a draft past one block");
    memcpy(draft[slot].bytes + offset, src, (size_t)size);
    if (offset + size > draft[slot].size)
        draft[slot].size = offset + size;
    return 0;
}

static void draft_drop(int slot) {
    free(draft[slot].bytes);
    draft[slot].bytes = NULL;
    draft[slot].size = 0;
}

int64_t cell_record_write(int64_t offset, const uint8_t* src, int64_t size) {
    if (adopted >= 0)
        return fits(adopted_size, offset, size)
                 ? draft_write(adopted, offset, src, size)
                 : SYS_E_BOUNDS;
    if (!stage_size || !fits(stage_size, offset, size))
        return SYS_E_BOUNDS;
    memcpy(dev->disk.arena + dev->disk.used + offset, src, (size_t)size);
    return 0;
}

int64_t cell_record_edit(int64_t slot, int64_t off, const uint8_t* bytes, int64_t n) {
    if (slot < 0 || slot >= RECORD_DRAFTS || !fits(RECORD_LIMIT, off, n))
        return SYS_E_BOUNDS;
    if (slot == adopted)
        return KV_E_BUSY;
    int64_t r = change();
    return r < 0 ? r : draft_write((int)slot, off, bytes, n);
}

int64_t cell_record_edit_read(int64_t slot, int64_t off, uint8_t* dst, int64_t n) {
    if (slot < 0 || slot >= RECORD_DRAFTS)
        return SYS_E_BOUNDS;
    if (slot == adopted)
        return KV_E_BUSY;
    if (!draft[slot].bytes)
        return KV_E_NOTFOUND;
    if (!fits(draft[slot].size, off, n))
        return SYS_E_BOUNDS;
    memcpy(dst, draft[slot].bytes + off, (size_t)n);
    return 0;
}

int64_t cell_record_adopt(int64_t slot, int64_t size) {
    if (slot < 0 || slot >= RECORD_DRAFTS || size < 0 || size > RECORD_LIMIT)
        return SYS_E_BOUNDS;
    if (slot == adopted)
        return KV_E_BUSY;
    if (!size) {
        draft_drop((int)slot);
        return 0;
    }
    if (stage_size || adopted >= 0)
        return KV_E_BUSY;
    if (!draft[slot].bytes)
        return KV_E_NOTFOUND;
    if (size < draft[slot].size)
        return SYS_E_BOUNDS;
    draft[slot].size = size;
    adopted = (int)slot;
    adopted_size = size;
    return 0;
}

/* The bytes a read names: a record's, the stage's or the adopted draft's.
 * Its length, or an error. */
static int64_t source(const uint8_t* key, int64_t k, const uint8_t** bytes) {
    if (k == 0 && adopted >= 0) {
        *bytes = draft[adopted].bytes;
        return adopted_size;
    }
    if (k == 0) {
        *bytes = dev->disk.arena + dev->disk.used;
        return stage_size ? stage_size : SYS_E_BOUNDS;
    }
    if (k != 32)
        return SYS_E_INVALID;
    const struct commit* c = find(key);
    if (!c)
        return KV_E_NOTFOUND;
    *bytes = dev->disk.arena + c->at;
    return c->size;
}

/* The explorer's two reserved keys: the next command, and the far record
 * that a delivery brings. The first is where a device waits. */
static bool reserved(const uint8_t* key, int64_t k, uint8_t tag) {
    for (int64_t i = 0; i < 32; i++)
        if (k != 32 || key[i] != tag)
            return false;
    return true;
}

static int64_t next_command(uint8_t* dst, int64_t n) {
    if (n != sizeof dev->command)
        stop("a command of another size");
    memory_done();
    char byte = 0;
    if (write(answer_fd, &byte, 1) != 1 || read(ask_fd, &byte, 1) != 1)
        _exit(0);
    dev->answer_size = 0;
    memcpy(dst, &dev->command, (size_t)n);
    return n;
}

int64_t cell_record_read(const uint8_t* key, int64_t k, int64_t off, uint8_t* dst, int64_t n) {
    if (reserved(key, k, 0xFF))
        return next_command(dst, n);
    const uint8_t* bytes = dev->incoming;
    int64_t        size = reserved(key, k, 0xFE) ? dev->incoming_size : source(key, k, &bytes);
    if (size < 0)
        return size;
    if (!fits(size, off, n))
        return SYS_E_BOUNDS;
    memcpy(dst, bytes + off, (size_t)n);
    return size;
}

int64_t cell_record_hash(const uint8_t* key, int64_t k, int64_t off, int64_t n, uint8_t out[32]) {
    memset(out, 0, 32);
    const uint8_t* bytes = NULL;
    int64_t        size = source(key, k, &bytes);
    if (size < 0)
        return size;
    if (!fits(size, off, n))
        return SYS_E_BOUNDS;
    sha256(bytes + off, (uint64_t)n, out);
    return size;
}

/* One step is a store block, so a small body takes one. */
int64_t cell_record_hash_step(
    int64_t        slot,
    const uint8_t* key,
    int64_t        k,
    int64_t        off,
    int64_t        size,
    uint8_t*       state,
    int64_t        state_size) {
    int64_t done = 0;
    if (state_size != 40)
        return SYS_E_BOUNDS;
    memcpy(&done, state + 32, sizeof done);
    if (done || size > (int64_t)SYS_BLOCK_SIZE)
        stop("a body of more than one block");
    const uint8_t* bytes = NULL;
    int64_t        have;
    if (slot == -1) {
        have = source(key, k, &bytes);
    } else {
        if (slot < 0 || slot >= RECORD_DRAFTS || k != 0)
            return SYS_E_INVALID;
        bytes = draft[slot].bytes;
        have = bytes ? draft[slot].size : KV_E_NOTFOUND;
    }
    if (have < 0)
        return have;
    if (!fits(have, off, size))
        return SYS_E_BOUNDS;
    sha256(bytes + off, (uint64_t)size, state);
    memcpy(state + 32, &size, sizeof size);
    return size;
}

/* As Bedrock, a commit answers with its number. One of nothing waits until
 * all that is queued is durable. */
int64_t cell_record_finish(const uint8_t* key, int64_t k, uint32_t flags) {
    if (!stage_size && adopted < 0 && !k && flags == SYS_COMMIT_SYNC) {
        int64_t r = change();
        if (r < 0)
            return r;
        dev->disk.durable = dev->disk.count;
        return dev->disk.count + 1;
    }
    if ((!stage_size && adopted < 0) || (k != 0 && k != 32) || (flags & ~SYS_COMMIT_SYNC))
        return SYS_E_INVALID;
    int64_t r = !k ? 0 : find(key) ? KV_E_BUSY : change();
    if (r == SYS_E_DISK_FULL)
        return r; /* the stage stays, for another try */
    uint32_t size = adopted >= 0 ? (uint32_t)adopted_size : stage_size;
    if (r >= 0 && k) {
        if (size > ARENA_SIZE - dev->disk.used)
            stop("the store's arena is full");
        if (adopted >= 0)
            memcpy(dev->disk.arena + dev->disk.used, draft[adopted].bytes, size);
        uint32_t at = dev->disk.used;
        dev->disk.used += size;
        commit(key, at, size, flags & SYS_COMMIT_SYNC);
        r = dev->disk.count;
    }
    if (adopted >= 0)
        draft_drop(adopted);
    adopted = -1;
    stage_size = 0;
    return r;
}

int64_t cell_record_drop(const uint8_t* key, int64_t k) {
    if (k != 32)
        return SYS_E_INVALID;
    if (!find(key))
        return KV_E_NOTFOUND;
    int64_t r = change();
    if (r < 0) {
        memcpy(dev->undropped, key, 32);
        return r;
    }
    commit(key, 0, 0, true);
    return 0;
}

int64_t cell_record_retry(int64_t enable) {
    static int64_t enabled;
    int64_t        prior = enabled;
    enabled = enable;
    return prior;
}

int64_t cell_record_grant(const uint8_t* key, int64_t k, int64_t* size) {
    (void)key, (void)k, (void)size;
    return SYS_E_FULL; /* nothing here maps a body */
}

/* ---- the clock, printing, and an idle cell ---- */

static int64_t print(const uint8_t* bytes, uint64_t n) {
    if (n > ANSWER_MAX - 256 - dev->answer_size)
        stop("the answer is too long");
    memcpy(dev->answer + dev->answer_size, bytes, n);
    dev->answer_size += (uint32_t)n;
    return (int64_t)n;
}

void cell_write(const void* p, uint64_t n) {
    print(p, n);
}

static uint64_t draw(void) {
    dev->random ^= dev->random << 13;
    dev->random ^= dev->random >> 7;
    dev->random ^= dev->random << 17;
    return dev->random;
}

int64_t hcall(uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f) {
    (void)c, (void)d, (void)e, (void)f;
    switch (op) {
        case SYS_OP_WRITE:     return print((const uint8_t*)(uintptr_t)a, b);
        case SYS_OP_EXIT:      stop("the program ended");
        case SYS_OP_CAP_DROP:  memory_drop((int64_t)a); return 0;
        case SYS_OP_CAP_CLONE: {
            struct memory* m = memory_of((int64_t)a, SYS_RIGHT_DUPLICATE | (uint32_t)b);
            return m ? memory_new((struct memory){ m->bytes, m->size, (uint32_t)b }) : SYS_E_RIGHTS;
        }
        case SYS_OP_MEM_CREATE: {
            uint8_t* p = mmap(NULL, a, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0);
            if (p == MAP_FAILED)
                stop("no memory");
            return memory_new(
                (struct memory){ p, a, SYS_RIGHT_READ | SYS_RIGHT_WRITE | SYS_RIGHT_DELEGATE });
        }
        case SYS_OP_MEM_MAP: { /* without a place for it: the size */
            struct memory* m = memory_of((int64_t)a, 0);
            if (!m || b)
                stop("a size of something else");
            return (int64_t)m->size;
        }
        case SYS_OP_TIME:
        case SYS_OP_CLOCK: return dev->time += 1000000;
        case SYS_OP_RANDOM:
            for (uint64_t i = 0; i < b; i++)
                ((uint8_t*)(uintptr_t)a)[i] = (uint8_t)draw();
            return 0;
        default: stop("a call to Bedrock that no test needs");
    }
}

int64_t hcall_flags(
    uint32_t op,
    uint32_t flags,
    uint64_t a,
    uint64_t b,
    uint64_t c,
    uint64_t d,
    uint64_t e,
    uint64_t f) {
    (void)flags;
    return hcall(op, a, b, c, d, e, f);
}
void hcall_flush(void) {}

/* No event ever arrives. The scheduler asks only when nothing can run, and
 * then says which coroutines wait for each other. */
const struct sys_event* cell_event_next(void) {
    return NULL;
}
const struct sys_event* cell_event_peek(uint32_t k) {
    (void)k;
    return NULL;
}
uint32_t cell_event_head(void) {
    return 0;
}
int64_t cell_wait_after(uint32_t head, uint64_t deadline) {
    (void)head, (void)deadline;
    return 0;
}
int64_t cell_wait_clock(uint64_t deadline) {
    if (dev->time < (int64_t)deadline)
        dev->time = (int64_t)deadline;
    return dev->time;
}
int64_t cell_cap_drop(int64_t handle) {
    memory_drop(handle);
    return 0;
}
void cell_erase(void* data, size_t size) {
    memset(data, 0, size);
}
uint8_t cell_scrub_call(uint8_t (*body)(void*), void* args) {
    return body(args);
}
void cell_ready(void) {}

/* What the program is linked with and no test reaches: messages between
 * cells. */
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-parameter"
#define NOT_HERE \
    { stop(__func__); }
void cell_event_done(void) NOT_HERE void cell_event_remove(uint32_t k) NOT_HERE
    void cell_msg_recv(int64_t endpoint, uint64_t credits) NOT_HERE int64_t
    cell_channel_create(uint64_t depth, uint32_t r0, uint32_t r1, int64_t* endpoint1) NOT_HERE
    int64_t cell_msg_send_pull_wait(
        int64_t                      endpoint,
        const void*                  payload,
        uint64_t                     size,
        const struct sys_attachment* caps,
        uint64_t                     count,
        uint32_t                     flags,
        int64_t                      pull,
        uint64_t                     until) NOT_HERE
#pragma clang diagnostic pop

    _Noreturn void device_run(struct device* d, int asked, int answered) {
    dev = d;
    ask_fd = asked;
    answer_fd = answered;
    /* CPU seconds, so that a busy Mac ends nothing: a service that spins. */
    struct rlimit spin = { 20, 20 };
    setrlimit(RLIMIT_CPU, &spin);
    size_t reach = (size_t)SYS_DATA_STACKS_MAX * SYS_DATA_STACK_STRIDE;
    void*  at = (void*)(uintptr_t)SYS_DATA_STACK_VA;
    if (mmap(
            at,
            reach,
            PROT_READ | PROT_WRITE,
            MAP_ANON | MAP_PRIVATE | MAP_FIXED | MAP_NORESERVE,
            -1,
            0)
        != at)
        stop("no address space for the data stacks");
    static const struct sys_boot_info boot;
    cell_main(&boot);
    stop("the program ended");
}
