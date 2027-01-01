/* N6 scalar and ring support. The compiler evaluates print operands before
 * formatting and emits the flush at the end, as in src/prelude.g. */
#include "cell/cell.h"

/* The ordered slots in the image come from the same ID table as
 * these runtime mappings. Store-backed slots remain lazy. */
static const uint8_t* blobs[SYS_ASSETS_MAX];
static uint64_t       lengths[SYS_ASSETS_MAX];
static uint32_t       blob_count;

void app_assets(
    const struct sys_boot_info* boot, const struct sys_asset_slot* slots, uint64_t count) {
    cell_assert(count && count <= SYS_ASSETS_MAX);
    blob_count = (uint32_t)count;
    cell_blobs(boot->assets, slots, blob_count, blobs, lengths);
}

struct app_bytes {
    const uint8_t* p;
    uint64_t       n;
};

struct app_bytes app_blob(uint64_t slot) {
    cell_assert(slot < blob_count);
    if (!blobs[slot])
        cell_blob_map((uint32_t)slot, &blobs[slot], &lengths[slot]);
    return (struct app_bytes){ blobs[slot], lengths[slot] };
}

void app_write(const uint8_t* data, int64_t n) {
    cell_assert(n >= 0);
    cell_write(data, (uint64_t)n);
}

void app_push_write(const uint8_t* data, int64_t n) {
    cell_assert(n >= 0);
    do {
        int64_t k = n < (int64_t)SYS_WRITE_MAX ? n : (int64_t)SYS_WRITE_MAX;
        hcall_push(SYS_OP_WRITE, (uint64_t)(uintptr_t)data, (uint64_t)k, 0, 0, 0, 0);
        data += k;
        n -= k;
    } while (n > 0);
}

_Noreturn void app_exit(int64_t code) {
    cell_exit(code);
}

int64_t app_hz(void) {
    return (int64_t)cell_ticks_per_second();
}

int64_t app_ticks(void) {
    return (int64_t)cell_ticks();
}

int64_t app_walltime(void) {
    return hcall(SYS_OP_TIME, 0, 0, 0, 0, 0, 0);
}

/* As in g_randombytes, a data stack is not a permitted hcall target. */
int64_t app_random(void* dst, int64_t n) {
    static uint8_t bounce[SYS_RANDOM_MAX];
    if (n < 1 || n > SYS_RANDOM_MAX)
        return 0;
    if (hcall(SYS_OP_RANDOM, (uintptr_t)bounce, (uint64_t)n, 0, 0, 0, 0))
        return 0;
    memcpy(dst, bounce, (size_t)n);
    cell_erase(bounce, (size_t)n);
    return 1;
}

int64_t app_monotime(void) {
    return hcall(SYS_OP_CLOCK, 0, 0, 0, 0, 0, 0);
}

int64_t app_nop(void) {
    return hcall(SYS_OP_NOP, 0, 0, 0, 0, 0, 0);
}

void app_push_nop(void) {
    hcall_push(SYS_OP_NOP, 0, 0, 0, 0, 0, 0);
}

void app_flush(void) {
    hcall_flush();
}

static uint8_t  printbuf[SYS_PAGE_SIZE];
static uint32_t printlen;

void app_print_flush(void) {
    if (printlen) {
        cell_write(printbuf, printlen);
        printlen = 0;
    }
}

void app_print_bytes(const uint8_t* p, int64_t n) {
    cell_assert(n >= 0);
    for (int64_t i = 0; i < n; i++) {
        if (printlen == sizeof printbuf)
            app_print_flush();
        printbuf[printlen++] = p[i];
    }
}

static void text(const char* s) {
    int64_t n = 0;
    while (s[n])
        n++;
    app_print_bytes((const uint8_t*)s, n);
}

void app_print_uint(uint64_t x) {
    uint8_t digits[20];
    size_t  i = sizeof digits;
    do {
        digits[--i] = (uint8_t)('0' + x % 10);
        x /= 10;
    } while (x);
    app_print_bytes(digits + i, sizeof digits - i);
}

void app_print_int(int64_t x) {
    if (x < 0)
        text("-");
    app_print_uint(x < 0 ? 0 - (uint64_t)x : (uint64_t)x);
}

void app_print_bool(int64_t value) {
    text(value ? "true" : "false");
}

bool app_canceled(void);

/* As in fail_line in lang/emit.c. Return to the generated BRK so the
 * fault's ELR names the check. A conversion carries the destination type. */
void app_failure(
    const uint8_t* name, int64_t length, int64_t statement, int64_t kind, const uint8_t* global) {
    app_print_bytes(name, length);
    text(":");
    app_print_int(statement);
    switch (kind) {
        case 1:  text(" overflow\n"); break;
        case 2:  text(" division by zero\n"); break;
        case 3:  text(" assert failed\n"); break;
        case 5:  text(" shift by the width or more\n"); break;
        case 6:  text(" index out of bounds\n"); break;
        case 7:  text(" slice out of bounds\n"); break;
        case 8:  text(" buffer full\n"); break;
        case 10: text(" try failed\n"); break;
        case 11: text(" link to its own field\n"); break;
        case 12: text(" link out of range\n"); break;
        case 13: {
            text(" global ");
            size_t n = 0;
            while (n < 255 && global[n])
                ++n;
            app_print_bytes(global, n);
            text(" used before initialization\n");
            break;
        }
        case 19: text(" std.blit: different lengths\n"); break;
        case 21: text(" std.crypto.aes: invalid schedule or block size\n"); break;
        case 23: text(" load out of bounds\n"); break;
        case 24: text(" store out of bounds\n"); break;
        case 25: text(" std.atomic.load out of bounds\n"); break;
        case 26: text(" std.atomic.store out of bounds\n"); break;
        case 27: text(" std.atomic.add out of bounds\n"); break;
        case 28: text(" std.atomic.swap out of bounds\n"); break;
        case 29: text(" std.atomic.cas out of bounds\n"); break;
        case 38: text(" clone failed\n"); break;
        case 39: text(" drop failed\n"); break;
        case 40: text(" memcreate failed\n"); break;
        case 41: text(" std.atomic.load misaligned\n"); break;
        case 42: text(" std.atomic.store misaligned\n"); break;
        case 43: text(" std.atomic.add misaligned\n"); break;
        case 44: text(" std.atomic.swap misaligned\n"); break;
        case 45: text(" std.atomic.cas misaligned\n"); break;
        case 47: text(" buffer grown while its element was built\n"); break;
        case 49: text(" encode: a link in the value lands on no value of its type\n"); break;
        case 50: text(" message larger than SYS_MSG_MAX\n"); break;
        case 48: text(" buffer past half its stack\n"); break;
        case 46: text(" map failed\n"); break;
        case 105:
            text(" all 64 data stacks hold a value\n"); /* the statement above needed one more */
            break;
        case 101:
            text(" select: a link in a send case's value lands on no value of its type\n");
            break;
        case 102: text(" send: a link in the value lands on no value of its type\n"); break;
        case 103: text(" store: a link in the value lands on no value of its type\n"); break;
        case 104: text(" spawn: a link in an argument lands on no value of its type\n"); break;
        case 69:
            text(
                app_canceled() ? " try send failed: the coroutine is canceled\n"
                               : " send on a closed channel\n");
            break;
        case 70:
            text(
                app_canceled() ? " try recv failed: the coroutine is canceled\n"
                               : " recv on a closed channel\n");
            break;
        case 4 + 256 * 1:  text(" int out of range\n"); break;
        case 4 + 256 * 2:  text(" byte out of range\n"); break;
        case 4 + 256 * 6:  text(" i32 out of range\n"); break;
        case 4 + 256 * 8:  text(" i8 out of range\n"); break;
        case 4 + 256 * 9:  text(" i16 out of range\n"); break;
        case 4 + 256 * 10: text(" u16 out of range\n"); break;
        case 4 + 256 * 11: text(" u32 out of range\n"); break;
        case 4 + 256 * 12: text(" u64 out of range\n"); break;
        default:           cell_assert(0);
    }
    app_print_flush();
}

/* Same limits and six truncated decimals as src/prelude.g printfloat.
 * A private call passes raw bits, with f32 widened before the call. */
void app_print_float(uint64_t bits) {
    double x;
    memcpy(&x, &bits, sizeof x);
    if (x != x) {
        text("nan");
        return;
    }
    if (x < 0) {
        text("-");
        x = -x;
    }
    if (x >= 9000000000000000000.0) {
        text("big");
        return;
    }
    if (x >= 9000000000000.0) {
        app_print_uint((uint64_t)x);
        return;
    }
    uint64_t scaled = (uint64_t)(x * 1000000.0);
    app_print_uint(scaled / 1000000);
    text(".");
    uint8_t digits[6];
    for (size_t i = sizeof digits; i > 0; i--) {
        digits[i - 1] = (uint8_t)('0' + scaled % 10);
        scaled /= 10;
    }
    size_t n = sizeof digits;
    while (n > 1 && digits[n - 1] == '0')
        n--;
    app_print_bytes(digits, n);
}

/* Capability zero is the moved or refused state, never a live handle.
 * The guest compiler emits each checked drop and diagnoses its own site. */
int64_t app_mem_create(int64_t size) {
    int64_t h = cell_mem_create((uint64_t)size);
    return h > 0 ? h : 0;
}

int64_t app_mem_size(int64_t handle) {
    return hcall(SYS_OP_MEM_MAP, (uint64_t)handle, 0, 0, 0, 0, 0);
}

int64_t app_mem_read(int64_t h, int64_t off, uint8_t* data, int64_t size) {
    return cell_mem_copy(h, off, data, size, SYS_RIGHT_READ);
}

int64_t app_mem_write(int64_t h, int64_t off, uint8_t* data, int64_t size) {
    return cell_mem_copy(h, off, data, size, SYS_RIGHT_WRITE);
}

/* Same pair return as a G slice. Typed views require whole elements
 * and write access. A typed slice only requires read access. */
struct app_view {
    void*   data;
    int64_t len;
};

struct app_view app_mem_map(int64_t handle, uint64_t stride, int64_t mode) {
    cell_assert(stride > 0 && mode >= 0 && mode <= 2);
    struct sys_mem_info info;
    void*               p = cell_mem_map(handle, &info);
    uint32_t            rights = mode == 1 ? SYS_RIGHT_READ | SYS_RIGHT_WRITE : SYS_RIGHT_READ;
    if (!p || (mode && ((info.rights & rights) != rights || info.size % stride)))
        return (struct app_view){ 0 };
    return (struct app_view){ p, (int64_t)(info.size / stride) };
}

struct app_view app_display_map(int64_t h, int64_t k) {
    struct sys_mem_info info;
    void*               p = (uint64_t)k > 1 ? NULL : cell_display_map(h, (uint32_t)k, &info);
    return (struct app_view){ p, p ? (int64_t)info.size : 0 };
}

bool app_display_present(int64_t h, int64_t k, int64_t* out) {
    int64_t n = (uint64_t)k > 1 ? SYS_E_INVALID : cell_display_present(h, (uint32_t)k);
    if (n < 0)
        return false;
    *out = n;
    return true;
}

int64_t app_input_write(int64_t h, const uint8_t* data, uint64_t size) {
    if (size % sizeof(struct sys_input))
        return SYS_E_INVALID;
    return hcall(SYS_OP_INPUT_WRITE, h, (uintptr_t)data, size / sizeof(struct sys_input), 0, 0, 0);
}

void app_identity(uint8_t* dst) {
    const struct sys_boot_info* boot = (const struct sys_boot_info*)SYS_BOOT_INFO_IPA;
    memcpy(dst, boot->identity, sizeof boot->identity);
}

int64_t app_instance_stop(int64_t instance, int64_t index, uint64_t incarnation) {
    return incarnation ? hcall(SYS_OP_CELL_STOP, instance, index, incarnation, 0, 0, 0)
                       : SYS_E_INVALID;
}

struct optional_cap {
    uint8_t tag;
    int64_t handle;
};

int64_t app_cached_assets(
    int64_t binary, int64_t size, const struct optional_cap* assets, int64_t length) {
    return cell_cached_assets(binary, size, assets->tag ? assets->handle : 0, length);
}

int64_t app_instance_open_boot(
    int64_t              instance,
    const void*          header,
    uint64_t             bytes,
    struct optional_cap* target,
    const uint8_t*       boot,
    uint64_t             length) {
    if (target->tag || length != 32)
        return SYS_E_INVALID;
    int64_t h = cell_cached_selection(instance, header, bytes, boot);
    if (h <= 0)
        return h;
    *target = (struct optional_cap){ 1, h };
    return 0;
}

struct spaces {
    int64_t             status;
    struct optional_cap heap;
    struct optional_cap data;
};

void app_instance_spaces(int64_t h, const void* label, uint64_t len, struct spaces* dst) {
    memset(dst, 0, sizeof *dst);
    dst->status = cell_start_spaces(
        h, label, len, SYS_SPACE_OPEN_DEFAULT_STORE, &dst->heap.handle, &dst->data.handle);
    dst->heap.tag = dst->data.tag = dst->status == 0;
}

int64_t app_inspect(
    int64_t h, uint32_t op, uint64_t which, uint64_t offset, uint8_t* page, uint64_t size) {
    return hcall(SYS_OP_INSTANCE_INSPECT, h, (uintptr_t)page, size, op, which, offset);
}

/* G passes f32 values as bits in general registers. */
bool app_input_caret(
    int64_t h, uint32_t gen, uint32_t field, uint32_t x, uint32_t y, uint32_t w, uint32_t height) {
    struct sys_input_caret caret = { .generation = gen, .field = field };
    uint32_t               box[] = { x, y, w, height };
    memcpy(&caret.x, box, sizeof box);
    return hcall(SYS_OP_INPUT_CARET, h, (uintptr_t)&caret, 0, 0, 0, 0) == 0;
}

bool app_display_info(int64_t h, uint8_t* dst) {
    struct sys_display_info info;
    if (cell_display_info(h, &info) != 0)
        return false;
    memcpy(dst, &info, sizeof info);
    return true;
}

/* The cooperative scheduler owns the negative token range.
 * Only positive Bedrock capabilities cross the cell boundary. */
int64_t app_local_drop(int64_t);
void    app_forget_cell(uint64_t);
int64_t app_local_clone(int64_t);

int64_t app_cap_clone(int64_t h) {
    if (h < 0)
        return app_local_clone(h);
    int64_t copy = cell_cap_clone(h, SYS_RIGHT_READ | SYS_RIGHT_DELEGATE);
    if (copy == SYS_E_RIGHTS)
        copy = cell_cap_clone(h, SYS_RIGHT_READ | SYS_RIGHT_DUPLICATE);
    return copy > 0 ? copy : 0;
}

/* A capability of Bedrock's, or 0 for none. */
int64_t app_object_drop(int64_t h) {
    app_forget_cell((uint64_t)h);
    return h == 0 || cell_cap_drop(h) == 0;
}

int64_t app_cap_drop(int64_t h) {
    return h < 0 ? app_local_drop(h) : app_object_drop(h);
}
