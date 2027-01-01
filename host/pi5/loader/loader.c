// Pi 5 only. Firmware supplies the *whole* preferred image at 32 MiB.
// The only disk operation that can change persistent state is consuming
// the authorized ticket before executing any instruction from that image.
#include "lib/sha256.h"
#include <stddef.h>
#include <stdint.h>

enum { sector = 512, payload = 0x02000000, limit = 128 << 20 };
struct plan {
    uint32_t version, size, archive_offset, inode, generation, lba;
    uint8_t  uuid[16], mbr[32], image[32], id[64], command[1024], checksum[32];
};

_Static_assert(offsetof(struct plan, checksum) == 1192, "pack.py plan layout");

void* memcpy(void* restrict dst, const void* restrict src, size_t n) {
    for (size_t i = 0; i < n; i++)
        ((uint8_t*)dst)[i] = ((const uint8_t*)src)[i];
    return dst;
}

void* memset(void* dst, int c, size_t n) {
    for (size_t i = 0; i < n; i++)
        ((uint8_t*)dst)[i] = (uint8_t)c;
    return dst;
}

static int same(const void* a, const void* b, size_t n) {
    for (size_t i = 0; i < n; i++)
        if (((const uint8_t*)a)[i] != ((const uint8_t*)b)[i])
            return 0;
    return 1;
}

int verify_image(const void*, size_t, const uint8_t*);

int verified(const void* data, size_t n, const uint8_t* want) {
    uint8_t hash[32];
    sha256(data, n, hash);
    return same(hash, want, sizeof hash);
}

static uint64_t counter(void) {
    uint64_t now;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(now));
    return now;
}

static void log_line(const char* s) {
    volatile uint32_t* uart = (void*)0x107d001000UL;
    for (int i = 0; i < 80 && s[i]; i++) {
        unsigned n = 100000;
        while (uart[6] & 32)
            if (!--n)
                return;
        uart[0] = s[i];
    }
}

// The firmware leaves the SDHC card selected. No DMA or card initialization.
// Linux drivers/mmc/host/sdhci.h and include/linux/mmc/mmc.h. Poll W1C
// interrupt status, including the controller's aggregate error bit.
static volatile uint32_t* const host = (void*)0x1000fff000UL;

static int wait_irq(uint32_t bit, uint64_t deadline) {
    do {
        uint32_t status = host[0x30 / 4];
        if (status & 0x8000)
            return 0;
        if (status & bit) {
            host[0x30 / 4] = bit;
            return 1;
        }
    } while (counter() < deadline);
    return 0;
}

static int transfer(uint32_t lba, uint32_t* readback) {
    uint64_t hz;
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(hz));
    uint64_t end = counter() + hz;
    while (host[0x24 / 4] & 3)
        if (counter() >= end)
            return 0;
    host[0x38 / 4] = 0;
    host[0x34 / 4] = 0x037f8033;
    host[0x30 / 4] = 0xffffffff;
    host[0x04 / 4] = (1 << 16) | sector;
    host[0x08 / 4] = lba;
    host[0x0c / 4] = readback ? 0x113a0010 : 0x183a0000; // CMD17 or CMD24, R1
    if (!wait_irq(1, end) || (host[0x10 / 4] & 0xfff9e008) || !wait_irq(readback ? 32 : 16, end))
        return 0;
    for (unsigned i = 0; i < sector / 4; i++) {
        if (readback)
            readback[i] = host[0x20 / 4];
        else
            host[0x20 / 4] = 0;
    }
    return wait_irq(2, end);
}

static uint32_t le(const void* p) {
    uint32_t n;
    memcpy(&n, p, 4);
    return n;
}

// One raw LZ4 block per kernel. See doc/lz4_Block_format.md in LZ4.
// The input digest is checked before decoding. Bound both sides of each
// copy and allow matches to refer to their own previously emitted bytes.
static int length_field(const uint8_t** src, const uint8_t* end, unsigned base, unsigned* len) {
    unsigned n = base;
    if (base == 15) {
        unsigned ext;
        do {
            if (*src == end || n > (16u << 20))
                return 0;
            ext = *(*src)++;
            n += ext;
        } while (ext == 255);
    }
    *len = n;
    return 1;
}

static int expand_block(const uint8_t* src, size_t size, uint8_t* dst, size_t cap) {
    const uint8_t* end = src + size;
    size_t         pos = 0;
    while (src < end) {
        unsigned tag = *src++, n;
        if (!length_field(&src, end, tag >> 4, &n) || n > (size_t)(end - src) || n > cap - pos)
            return 0;
        __builtin_memcpy(dst + pos, src, n);
        pos += n;
        src += n;
        if (src == end)
            return pos == cap;
        if (end - src < 2)
            return 0;
        unsigned back = src[0] + 256u * src[1];
        src += 2;
        if (!back || back > pos || !length_field(&src, end, tag & 15, &n) || n + 4 > cap - pos)
            return 0;
        for (unsigned i = 0; i < n + 4; i++, pos++)
            dst[pos] = dst[pos - back];
    }
    return 0;
}

// Firmware payload occupies at most [32, 160) MiB. Keep the expanded
// Image below the DTB (at least 256 MiB) and aligned to 2 MiB. The first
// 40 bytes hold the decoded and encoded sizes and the bank Image digest.
enum { kernel_address = 192 << 20 };

int expand_image(const uint8_t* data, size_t size, const uint8_t* expected) {
    if (size < 40 || !verified(data, size, expected))
        return 0;
    uint32_t bytes = le(data), packed = le(data + 4);
    uint8_t* out = (uint8_t*)kernel_address;
    if (bytes < 64 || bytes > (16u << 20) || packed > size - 40
        || !expand_block(data + 40, packed, out, bytes) || !verified(out, bytes, data + 8))
        return 0;
    // A76 cache lines are 64 bytes. start.S issues DSB before disabling caches.
    for (size_t i = 0; i < bytes; i += 64)
        __asm__ volatile("dc cvac, %0" ::"r"(out + i) : "memory");
    return 1;
}

// Only the installed 4 KiB ext4 layout. Bind the installer-provided sector to
// the live inode as well as the MBR and filesystem UUID. Refuse a file that
// moved, was replaced, split, made unwritten or linked. Linux Documentation/
// filesystems/ext4/{super,group_descr,inodes,ifork}.rst.
static int mapped(const struct plan* p) {
    uint32_t       buf[128];
    const uint8_t* b = (const void*)buf;
    if ((host[0x2c / 4] & 7) != 7 || !transfer(0, buf) || !verified(buf, sector, p->mbr))
        return 0;
    uint64_t start = le(b + 470), count = le(b + 474);
    if (b[466] != 0x83 || !start || count < 16 || start + count > UINT32_MAX || p->lba < start + 8
        || p->lba > start + count - 8 || !transfer(start + 2, buf))
        return 0;
    uint32_t per = le(b + 40);
    if ((le(b + 56) & 65535) != 0xef53 || le(b + 24) != 2 || le(b + 96) & 0x90
        || (le(b + 88) & 65535) != 256 || !same(b + 104, p->uuid, 16) || !per || p->inode < 12
        || p->inode > le(b))
        return 0;
    uint32_t index = p->inode - 1, group = index / per;
    uint64_t desc = start + 8 + group / 16;
    if (desc >= start + count || !transfer(desc, buf))
        return 0;
    uint64_t table = le(b + (group % 16) * 32 + 8);
    uint64_t addr = start + 8 * table + index % per / 2;
    if (!table || addr >= start + count || !transfer(addr, buf))
        return 0;
    const uint8_t* i = b + (index % per % 2) * 256;
    return le(i) == 0100600 && le(i + 4) == 4096 && !le(i + 20) && le(i + 24) == 65536
        && le(i + 28) == 8 && le(i + 32) == 0x80000 && le(i + 40) == 0x1f30a && !(le(i + 44) >> 16)
        && !le(i + 52) && le(i + 56) == 1 && start + 8ULL * le(i + 60) == p->lba
        && le(i + 100) == p->generation && !le(i + 108) && !le(i + 120);
}

static int consume(const struct plan* p) {
    uint32_t              data[128];
    static const uint32_t zero[128] = { 0 };
    if (!mapped(p)) {
        log_line("loader: file mapping\n");
        return 0;
    }
    for (unsigned i = 0; i < 8; i++) {
        if (!transfer(p->lba + i, data))
            return 0;
        if (!i) {
            if (!same(data, p->id, 64))
                return 0;
            memcpy(data, zero, 64);
        }
        if (!same(data, zero, sector))
            return 0;
    }
    log_line("loader: ticket matched\n");
    // One PIO block. The other seven sectors are already zero. Wait for
    // transfer completion, then make the card serve the cleared sector.
    return transfer(p->lba, NULL) && transfer(p->lba, data) && same(data, zero, sector);
}

static uint32_t be(const uint8_t* b) {
    return __builtin_bswap32(le(b));
}

// Flattened devicetree v17. Change only existing /chosen properties, within
// their original storage. No firmware-supplied words reach the new kernel.
static int chosen(uint8_t* dt, const struct plan* plan) {
    if ((uintptr_t)dt < 0x10000000 || (uintptr_t)dt >= 0x3fe00000 || ((uintptr_t)dt & 7)
        || be(dt) != 0xd00dfeed)
        return 0;
    uint32_t size = be(dt + 4), pos = be(dt + 8), names = be(dt + 12);
    if (size > (2 << 20) || be(dt + 20) != 17 || pos < 40 || pos > names || names > size
        || be(dt + 32) > size - names || be(dt + 36) > names - pos)
        return 0;
    uint32_t end = pos + be(dt + 36), depth = 0;
    uint8_t* start = NULL;
    uint8_t* args = NULL;
    uint32_t found = 0, inside = 0, capacity = 0;
    while (pos + 4 <= end) {
        uint32_t tag = be(dt + pos);
        pos += 4;
        if (tag == 1) {
            depth++;
            if (depth == 2)
                inside = end - pos >= 7 && same(dt + pos, "chosen", 7);
            while (pos < end && dt[pos])
                pos++;
            pos = (pos + 4) & ~3u;
        } else if (tag == 2) {
            if (!depth)
                return 0;
            if (--depth < 2)
                inside = 0;
        } else if (tag == 3 && pos + 8 <= end) {
            uint32_t n = be(dt + pos), name = be(dt + pos + 4);
            pos += 8;
            if (n > end - pos || name >= be(dt + 32))
                return 0;
            if (inside && depth == 2) {
                uint8_t* key = dt + names + name;
                uint32_t room = be(dt + 32) - name;
                if (room >= 9 && same(key, "bootargs", 9)) {
                    if (args)
                        return 0;
                    args = dt + pos;
                    capacity = n;
                } else if (room >= 19 && same(key, "linux,initrd-start", 19)) {
                    if (start || n != 4 || be(dt + pos) != payload)
                        return 0;
                    start = dt + pos;
                } else if (room >= 17 && same(key, "linux,initrd-end", 17)) {
                    if (found || n != 4 || be(dt + pos) != payload + plan->size)
                        return 0;
                    found = 1;
                }
            }
            pos += (n + 3) & ~3u;
        } else if (tag == 9) {
            if (depth || !start || !args || !found || !capacity || capacity > 4096)
                return 0;
            for (uint32_t i = 0; i < capacity; i++)
                args[i] = i < sizeof plan->command ? plan->command[i] : 0;
            if (args[capacity - 1])
                return 0;
            uint32_t next = __builtin_bswap32(payload + plan->archive_offset);
            memcpy(start, &next, 4);
            return 1;
        } else if (tag != 4)
            return 0;
    }
    return 0;
}

uintptr_t select_bank(uint8_t* dt, const struct plan* p) {
    log_line("loader: start\n");
    if (!verified(p, offsetof(struct plan, checksum), p->checksum) || p->version != 2
        || p->archive_offset < 64 || p->archive_offset >= p->size || p->size > limit
        || !chosen(dt, p))
    {
        log_line("loader: plan or DTB\n");
        return 0;
    }
    if (!consume(p)) {
        log_line("loader: retained\n");
        return 0;
    }
    if (!verify_image((const void*)payload, p->size, p->image)) {
        log_line("loader: changed image\n");
        return 0;
    }
    log_line("loader: verified\n");
    return kernel_address;
}
