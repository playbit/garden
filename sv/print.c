/* sv/print.c: see sv/print.h. */
#include "sv/print.h"

#include "sv/linux.h"

int64_t write_all(int64_t fd, const void* buf, uint64_t n) {
    const uint8_t* p = buf;
    uint64_t       done = 0;
    /* Bound: every iteration either makes progress on n bytes or returns. */
    while (done < n) {
        int64_t r = linux_write(fd, p + done, n - done);
        if (r == -LINUX_EINTR) {
            continue;
        }
        if (r < 0) {
            return r;
        }
        if (r == 0) {
            return -LINUX_EFAULT; /* no progress on a positive count: treat as failure */
        }
        done += (uint64_t)r;
    }
    return 0;
}

static void print_or_die(int64_t fd, const char* buf, uint64_t n) {
    if (write_all(fd, buf, n) < 0) {
        linux_exit_group(2);
    }
}

void print_str(int64_t fd, const char* s) {
    uint64_t n = 0;
    while (s[n] != 0 && n < 4096) { /* messages are short literals */
        n++;
    }
    print_or_die(fd, s, n);
}

void print_u64(int64_t fd, uint64_t v) {
    char     buf[20]; /* 2^64 - 1 has 20 digits */
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + (v % 10));
        v /= 10;
    } while (v != 0 && i > 0);
    print_or_die(fd, buf + i, sizeof buf - i);
}

void print_i64(int64_t fd, int64_t v) {
    if (v < 0) {
        print_or_die(fd, "-", 1);
        print_u64(fd, (uint64_t)0 - (uint64_t)v);
    } else {
        print_u64(fd, (uint64_t)v);
    }
}

void print_hex(int64_t fd, uint64_t v) {
    static const char digits[] = "0123456789abcdef"; /* 17 with the terminator */
    char              buf[18] = "0x";
    for (uint64_t i = 0; i < 16; i++) {
        buf[17 - i] = digits[v & 0xf];
        v >>= 4;
    }
    print_or_die(fd, buf, sizeof buf);
}
