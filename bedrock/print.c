/* bedrock/print.c: see bedrock/print.h. */
#include "bedrock/print.h"

#ifdef BEDROCK_PRINT_TEST
    #include "bedrock/test/print.h"
#else
    #include "bedrock/linux.h"
#endif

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

/* A record futex failed. Attempt one raw diagnostic without its lock. */
_Noreturn void print_lock_failed(void) {
    static const char msg[] = "bedrock: console record futex failed\n";
    (void)linux_write(BEDROCK_STDERR, msg, sizeof msg - 1);
    linux_exit_group(2);
}

static void print_or_die(int64_t fd, const char* buf, uint64_t n) {
    if (write_record(fd, buf, n) < 0) {
        linux_exit_group(2);
    }
}

/* Submit the complete diagnostic as one record, including numeric and
 * fixed-length fields appended separately.
 * A diagnostic with unexpectedly long text keeps its prefix and an ellipsis;
 * the next line always begins its own record. */
void print_bytes(int64_t fd, const char* bytes, uint64_t n) {
    if (fd != BEDROCK_STDERR) {
        print_or_die(fd, bytes, n);
        return;
    }
    struct print_line* line = bedrock_print_line();
    for (uint64_t i = 0; i < n; i++) {
        if (bytes[i] == '\n') {
            if (line->overflow) {
                line->buf[line->n - 3] = '.';
                line->buf[line->n - 2] = '.';
                line->buf[line->n - 1] = '.';
            }
            line->buf[line->n++] = '\n';
            print_or_die(fd, line->buf, line->n);
            line->n = 0;
            line->overflow = false;
        } else if (line->n < sizeof line->buf - 1) {
            line->buf[line->n++] = bytes[i];
        } else {
            line->overflow = true;
        }
    }
}

void print_str(int64_t fd, const char* s) {
    uint64_t n = 0;
    while (n < 4096 && s[n] != 0) { /* messages are short literals */
        n++;
    }
    print_bytes(fd, s, n);
}

void print_u64(int64_t fd, uint64_t v) {
    char     buf[20]; /* 2^64 - 1 has 20 digits */
    uint64_t i = sizeof buf;
    do {
        buf[--i] = (char)('0' + (v % 10));
        v /= 10;
    } while (v != 0 && i > 0);
    print_bytes(fd, buf + i, sizeof buf - i);
}

void print_i64(int64_t fd, int64_t v) {
    if (v < 0) {
        print_bytes(fd, "-", 1);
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
    print_bytes(fd, buf, sizeof buf);
}
