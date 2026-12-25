/* bedrock/input_script.c: input=<file> (docs/m5.md 2). The file, on the share,
 * is text, one event per line, its time in milliseconds from Bedrock's start:
 *
 *   100 move 640 400
 *   150 down left
 *   200 up left
 *   300 wheel 0 -120
 *   400 key 30 down
 *
 * Parsed whole at boot into records, which a timerfd in the main loop
 * delivers at their times to the Input's holder through the devices'
 * path, so that a scripted run is the real one from the Input on. The
 * pointer is the one the devices move: a move sets it, the other records
 * carry it; a wheel's dx or dy is pixels (cell/sys.h, SYS_INPUT_WHEEL).
 * A line that does not parse ends the run with its number: a bad script
 * is a bug, not an input. */
#include "bedrock/input.h"
#include "bedrock/linux.h"
#include "bedrock/mem.h"
#include "bedrock/print.h"
#include "bedrock/bedrock.h"

#define EVENTS_MAX 4096 /* lines a script may have */

struct scripted {
    uint64_t         at_ns; /* from Bedrock's start */
    struct sys_input r;     /* x, y filled in at delivery for everything but a move */
};

static uint8_t         text[SYS_INPUT_SCRIPT_MAX];
static struct scripted events[EVENTS_MAX];
static uint32_t        count;
static uint32_t        next; /* the first not yet delivered */
static int64_t         timer_fd = -1;
static uint64_t        start_ns; /* Bedrock's start, the script's zero */
static uint32_t        width;
static uint32_t        height;

static void bad(uint32_t line, const char* what) {
    print_str(BEDROCK_STDERR, "bedrock: input=: line ");
    print_u64(BEDROCK_STDERR, line);
    print_str(BEDROCK_STDERR, ": ");
    print_str(BEDROCK_STDERR, what);
    print_str(BEDROCK_STDERR, "\n");
    bedrock_exit(BEDROCK_EXIT_BEDROCK_ERROR);
}

/* The word at *i, then the space after it skipped; its length, 0 at the line's end. */
static uint64_t word(const uint8_t* s, uint64_t end, uint64_t* i, const uint8_t** start) {
    while (*i < end && s[*i] == ' ') { /* Bound: the line */
        (*i)++;
    }
    *start = s + *i;
    uint64_t n = 0;
    while (*i < end && s[*i] != ' ') { /* Bound: the line */
        (*i)++;
        n++;
    }
    return n;
}

static int word_is(const uint8_t* w, uint64_t n, const char* k) {
    uint64_t i = 0;
    while (i < n && k[i] != 0 && w[i] == (uint8_t)k[i]) { /* Bound: the word */
        i++;
    }
    return i == n && k[i] == 0;
}

/* A decimal number with an optional sign; dies on anything else. */
static int64_t number(const uint8_t* w, uint64_t n, uint32_t line) {
    uint64_t i = 0;
    int      negative = 0;
    if (n != 0 && w[0] == '-') {
        negative = 1;
        i = 1;
    }
    if (i == n) {
        bad(line, "a number was expected");
    }
    int64_t v = 0;
    for (; i < n; i++) { /* Bound: the word */
        if (w[i] < '0' || w[i] > '9' || v > 100000000) {
            bad(line, "not a number, or too large");
        }
        v = v * 10 + (w[i] - '0');
    }
    return negative ? -v : v;
}

/* The optional key text is hex so spaces and multi-scalar strings use
 * exactly the same spelling in an input= file and on the CLI. */
static uint8_t nibble(uint8_t c, uint32_t line) {
    if (c >= '0' && c <= '9')
        return (uint8_t)(c - '0');
    if (c >= 'a' && c <= 'f')
        return (uint8_t)(c - 'a' + 10);
    if (c >= 'A' && c <= 'F')
        return (uint8_t)(c - 'A' + 10);
    bad(line, "key text must be hexadecimal UTF-8 bytes");
    return 0;
}

/* mark|decide START END BEFORE [UTF8_HEX], or cancel. The native generation
 * is reserved to window input; scripts always address the current focus. */
static void composition(
    struct sys_input* r,
    const uint8_t*    s,
    uint64_t          end,
    uint64_t*         i,
    uint32_t          line,
    uint32_t          action) {
    r->kind = SYS_INPUT_COMPOSITION;
    r->code = action;
    if (action == SYS_INPUT_CANCEL)
        return;
    const uint8_t* w;
    uint32_t       values[3];
    for (uint32_t k = 0; k < 3; k++) {
        uint64_t n = word(s, end, i, &w);
        int64_t  v = number(w, n, line);
        if (v < 0 || (uint64_t)v > UINT32_MAX)
            bad(line, "negative or large composition offset");
        values[k] = (uint32_t)v;
    }
    r->start = values[0];
    r->end = values[1];
    r->before = values[2];
    uint64_t n = word(s, end, i, &w);
    if (n > 2 * SYS_MARK_TEXT_MAX || (n & 1))
        bad(line, "composition text is at most 192 hex byte pairs");
    r->text_size = (uint32_t)(n / 2);
    for (uint32_t k = 0; k < r->text_size; k++)
        r->mark[k] = (uint8_t)((nibble(w[2 * k], line) << 4) | nibble(w[2 * k + 1], line));
    if (!input_mark_valid(r))
        bad(line, "invalid UTF-8 text or selection in composition");
}

/* What a line says after its time, from byte i. */
static void parse_event(
    struct sys_input* r, const uint8_t* s, uint64_t end, uint64_t i, uint32_t line) {
    const uint8_t* w;
    uint64_t       n = word(s, end, &i, &w);
    if (word_is(w, n, "move")) {
        r->kind = SYS_INPUT_MOVE;
        const uint8_t* a;
        uint64_t       an = word(s, end, &i, &a);
        int64_t        x = number(a, an, line);
        an = word(s, end, &i, &a);
        int64_t y = number(a, an, line);
        if (x < 0 || y < 0 || x >= (int64_t)width || y >= (int64_t)height) {
            bad(line, "a move outside the display");
        }
        r->x = (int32_t)x;
        r->y = (int32_t)y;
    } else if (word_is(w, n, "down") || word_is(w, n, "up")) {
        r->kind = SYS_INPUT_BUTTON;
        r->value = word_is(w, n, "down");
        const uint8_t* b;
        uint64_t       bn = word(s, end, &i, &b);
        r->code =
            word_is(b, bn, "left")     ? SYS_BUTTON_LEFT
            : word_is(b, bn, "middle") ? SYS_BUTTON_MIDDLE
            : word_is(b, bn, "right")
                ? SYS_BUTTON_RIGHT
                : 0;
        if (r->code == 0) {
            bad(line, "a button is left, middle or right");
        }
    } else if (word_is(w, n, "wheel")) {
        r->kind = SYS_INPUT_WHEEL;
        const uint8_t* a;
        uint64_t       an = word(s, end, &i, &a);
        int64_t        dx = number(a, an, line);
        an = word(s, end, &i, &a);
        int64_t dy = number(a, an, line);
        an = word(s, end, &i, &a);
        if (an) {
            if (word_is(a, an, "begin"))
                r->wheel_phase = SYS_WHEEL_BEGIN;
            else if (word_is(a, an, "change"))
                r->wheel_phase = SYS_WHEEL_CHANGE;
            else if (word_is(a, an, "end"))
                r->wheel_phase = SYS_WHEEL_END;
            else if (word_is(a, an, "cancel"))
                r->wheel_phase = SYS_WHEEL_CANCEL;
            else if (word_is(a, an, "momentum"))
                r->wheel_phase = SYS_WHEEL_MOMENTUM;
            else
                bad(line, "unknown wheel phase");
        }
        uint32_t phase = r->wheel_phase;
        if ((dx && dy)
            || (!dx && !dy && phase != SYS_WHEEL_BEGIN && phase != SYS_WHEEL_END
                && phase != SYS_WHEEL_CANCEL))
        {
            bad(line, "a wheel moves along one of dx and dy");
        }
        r->code = dx != 0 ? 1 : 0;
        r->value = (int32_t)(dx != 0 ? dx : dy);
    } else if (word_is(w, n, "mark") || word_is(w, n, "decide") || word_is(w, n, "cancel")) {
        composition(
            r,
            s,
            end,
            &i,
            line,
            word_is(w, n, "mark") ? SYS_INPUT_MARK
            : word_is(w, n, "decide")
                ? SYS_INPUT_DECIDE
                : SYS_INPUT_CANCEL);
    } else if (word_is(w, n, "key")) {
        r->kind = SYS_INPUT_KEY;
        const uint8_t* a;
        uint64_t       an = word(s, end, &i, &a);
        int64_t        code = number(a, an, line);
        if (code <= 0 || code > 0x2ff) {
            bad(line, "a key code is 1..767");
        }
        r->code = (uint32_t)code;
        an = word(s, end, &i, &a);
        r->value =
            word_is(a, an, "down") ? 1
            : word_is(a, an, "up") ? 0
            : word_is(a, an, "repeat")
                ? 2
                : 3;
        if (r->value == 3) {
            bad(line, "a key goes down, up or repeat");
        }
        an = word(s, end, &i, &a);
        if (an != 0) {
            int64_t logical = number(a, an, line);
            if (logical < 1 || logical > SYS_KEY_NAMED + 0x2ff)
                bad(line, "a logical key is a Unicode scalar or a named key");
            r->logical = (uint32_t)logical;
            an = word(s, end, &i, &a);
            if (an > 2 * SYS_KEY_TEXT_MAX || (an & 1))
                bad(line, "key text is at most 32 hex byte pairs");
            r->text_size = (uint32_t)(an / 2);
            for (uint32_t k = 0; k < r->text_size; k++)
                r->text[k] = (uint8_t)((nibble(a[2 * k], line) << 4) | nibble(a[2 * k + 1], line));
            if (!input_key_valid(r))
                bad(line, "invalid logical key or UTF-8 key text");
        }
    } else {
        bad(line, "not move, down, up, wheel or key");
    }
    if (word(s, end, &i, &w) != 0) {
        bad(line, "more on the line than the event");
    }
}

/* One line into events[count]. */
static void parse_line(const uint8_t* s, uint64_t end, uint32_t line) {
    uint64_t       i = 0;
    const uint8_t* w;
    uint64_t       n = word(s, end, &i, &w);
    if (n == 0) {
        return; /* an empty line */
    }
    if (count == EVENTS_MAX) {
        bad(line, "more events than Bedrock holds");
    }
    struct scripted* e = &events[count];
    memset(e, 0, sizeof *e);
    e->at_ns = (uint64_t)number(w, n, line) * 1000000;
    if (count != 0 && e->at_ns < events[count - 1].at_ns) {
        bad(line, "earlier than the line before");
    }
    parse_event(&e->r, s, end, i, line);
    count++;
}

/* The timer for events[next], or stopped after the last. */
static void arm(void) {
    struct linux_itimerspec its;
    memset(&its, 0, sizeof its);
    if (next < count) {
        uint64_t now = bedrock_now_ns();
        uint64_t due = start_ns + events[next].at_ns;
        uint64_t wait = due > now ? due - now : 1;
        its.value.sec = (int64_t)(wait / 1000000000);
        its.value.nsec = (int64_t)(wait % 1000000000);
    }
    if (linux_timerfd_settime(timer_fd, &its) < 0) {
        bedrock_die("input=: timerfd_settime failed");
    }
}

void input_script_open(const char* path, const struct display_mode* mode) {
    width = mode->w;
    height = mode->h;
    /* The path is on the share, as frames= writes there: /garden/<path>. */
    char     full[256] = "/garden/";
    uint64_t n = sizeof "/garden/" - 1;
    for (uint64_t i = 0; path[i] != 0; i++) { /* Bound: the buffer */
        if (n == sizeof full - 1) {
            bedrock_die("input=: the path is too long");
        }
        full[n++] = path[i];
    }
    full[n] = 0;
    int64_t fd = linux_openat(LINUX_AT_FDCWD, full, LINUX_O_RDONLY | LINUX_O_CLOEXEC);
    if (fd < 0) {
        bedrock_die("input=: cannot open the file: a path on the share, as frames= writes there");
    }
    uint64_t size = 0;
    for (;;) { /* Bound: SYS_INPUT_SCRIPT_MAX */
        int64_t n = linux_read(fd, text + size, sizeof text - size);
        if (n < 0) {
            bedrock_die("input=: cannot read the file");
        }
        if (n == 0) {
            break;
        }
        size += (uint64_t)n;
        if (size == sizeof text) {
            bedrock_die("input=: the file is larger than SYS_INPUT_SCRIPT_MAX");
        }
    }
    if (linux_close(fd) < 0) {
        bedrock_die("input=: close failed");
    }
    uint32_t line = 1;
    uint64_t at = 0;
    for (uint64_t i = 0; i <= size; i++) { /* Bound: the file */
        if (i == size || text[i] == '\n') {
            parse_line(text + at, i - at, line);
            at = i + 1;
            line++;
        }
    }
    timer_fd = linux_timerfd_create(LINUX_CLOCK_MONOTONIC, LINUX_TFD_CLOEXEC);
    if (timer_fd < 0) {
        bedrock_die("input=: timerfd_create failed");
    }
    bedrock_watch(timer_fd);
    start_ns = bedrock_now_ns();
    print_str(BEDROCK_STDERR, "bedrock: input=: ");
    print_u64(BEDROCK_STDERR, count);
    print_str(BEDROCK_STDERR, " events, the last at ");
    print_u64(BEDROCK_STDERR, count == 0 ? 0 : events[count - 1].at_ns / 1000000);
    print_str(BEDROCK_STDERR, " ms, from ");
    print_u64(BEDROCK_STDERR, start_ns / 1000);
    print_str(BEDROCK_STDERR, " us of the clock\n");
    arm();
}

/* A record to the Input's holder, with the devices' pointer. Under the lock. */
static void deliver(struct sys_input r, uint64_t time_ns) {
    if (r.kind == SYS_INPUT_MOVE) {
        input_pointer_set(r.x, r.y);
    } else {
        input_pointer(&r.x, &r.y);
    }
    r.time_ns = time_ns;
    input_inject(&r);
}

void input_script_line(const char* line, const struct display_mode* mode) {
    struct sys_input r;
    uint64_t         n = 0;
    width = mode->w;
    height = mode->h;
    memset(&r, 0, sizeof r);
    while (line[n] != 0) { /* Bound: the caller's line */
        n++;
    }
    parse_event(&r, (const uint8_t*)line, n, 0, 1);
    bedrock_lock();
    deliver(r, bedrock_now_ns());
    bedrock_unlock();
}

int input_script_pending(void) {
    return next < count;
}

/* The timer fired: every event whose time has come, then the timer for the next. */
int input_script_readable(int64_t fd) {
    if (fd != timer_fd) {
        return 0;
    }
    uint64_t expiries;
    if (linux_read(timer_fd, &expiries, sizeof expiries) != sizeof expiries) {
        bedrock_die("input=: the timer could not be read");
    }
    uint64_t now = bedrock_now_ns();
    while (next < count && start_ns + events[next].at_ns <= now) { /* Bound: the events */
        bedrock_lock();
        /* the script's time, not the delivery's: a replay is exact */
        deliver(events[next].r, start_ns + events[next].at_ns);
        next++; /* input_script_pending reads this under the same lock */
        bedrock_unlock();
    }
    arm();
    return 1;
}
