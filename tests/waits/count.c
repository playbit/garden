/* What the scheduler looks at. Linked by tests/waits.py beside a copy of
 * lang/native/coro.c compiled with a call in front of every load and store.
 * An operation is a send, a receive or a select of the program. Between the
 * start of one and the next, count each 64-byte line once, so a scan costs at
 * least one for every record it passes, wherever the records are. */
#include "cell/cell.h"

enum { LINE = 64, SEEN = 16384 };
static struct {
    uint64_t line, operation;
} seen[SEEN];
static uint64_t operation = 1, lines;
static bool     writing;

static void touch(uintptr_t p) {
    uint64_t line = p / LINE;
    uint32_t i = line % SEEN;
    if (seen[i].line == line && seen[i].operation == operation)
        return;
    seen[i].line = line;
    seen[i].operation = operation;
    ++lines;
}

#define ACCESS(n)                                  \
    void __sanitizer_cov_load##n(const void* p);   \
    void __sanitizer_cov_load##n(const void* p) {  \
        touch((uintptr_t)p);                       \
    }                                              \
    void __sanitizer_cov_store##n(const void* p);  \
    void __sanitizer_cov_store##n(const void* p) { \
        touch((uintptr_t)p);                       \
    }
ACCESS(1)
ACCESS(2)
ACCESS(4)
ACCESS(8)
ACCESS(16)

void __sanitizer_cov_trace_pc(void);
void __sanitizer_cov_trace_pc(void) {}

int64_t real_send(int64_t tx, uint64_t word, int64_t next);
int64_t real_recv(int64_t rx, uint64_t* word);
int64_t real_select_wait(void);
int64_t app_send(int64_t tx, uint64_t word, int64_t next);
int64_t app_recv(int64_t rx, uint64_t* word);
int64_t app_select_wait(void);

int64_t app_send(int64_t tx, uint64_t word, int64_t next) {
    ++operation;
    return real_send(tx, word, next);
}

int64_t app_recv(int64_t rx, uint64_t* word) {
    ++operation;
    return real_recv(rx, word);
}

int64_t app_select_wait(void) {
    ++operation;
    return real_select_wait();
}

/* Follow each line the program prints with what was counted since the last. */
void __real_cell_write(const void* p, uint64_t n);
void __wrap_cell_write(const void* p, uint64_t n);

void __wrap_cell_write(const void* p, uint64_t n) {
    __real_cell_write(p, n);
    if (writing || n < 7 || memcmp(p, "waits: ", 7))
        return;
    static char text[40] = "waits: lines ";
    char        digits[20];
    uint32_t    i = sizeof digits, k = 13;
    uint64_t    x = lines;
    do {
        digits[--i] = (char)('0' + x % 10);
        x /= 10;
    } while (x);
    while (i < sizeof digits)
        text[k++] = digits[i++];
    text[k++] = '\n';
    writing = true;
    __real_cell_write(text, k);
    writing = false;
    lines = 0;
}
