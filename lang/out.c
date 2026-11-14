/* lang/out.c: the sinks lang's library says things through (lang/out.h). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lang/out.h"

void out_bytes(struct out* o, const char* bytes, uint32_t len) {
    o->write(o->arg, bytes, len);
}

void out_put(struct out* o, const char* s) {
    size_t len = strlen(s);
    /* Bound: each turn writes up to 4 GiB of the string's bytes. */
    while (len > 0) {
        uint32_t n = len > UINT32_MAX ? UINT32_MAX : (uint32_t)len;
        o->write(o->arg, s, n);
        s += n;
        len -= n;
    }
}

void out_char(struct out* o, char c) {
    o->write(o->arg, &c, 1);
}

void out_put3(struct out* o, const char* a, const char* b, const char* c) {
    out_put(o, a);
    out_put(o, b);
    out_put(o, c);
}

void out_vprintf(struct out* o, const char* fmt, va_list ap) {
    char buf[OUT_LINE_MAX];
    int  n = vsnprintf(buf, sizeof buf, fmt, ap);
    if (n < 0 || (uint32_t)n >= sizeof buf) {
        char what[96];
        snprintf(
            what, sizeof what, "lang: internal: a line of more than %u bytes, of ", OUT_LINE_MAX);
        out_put(o, what);
        out_put(o, fmt);
        if (fmt[0] == 0 || fmt[strlen(fmt) - 1] != '\n') {
            out_char(o, '\n');
        }
        abort();
    }
    o->write(o->arg, buf, (uint32_t)n);
}

void out_printf(struct out* o, const char* fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    out_vprintf(o, fmt, ap);
    va_end(ap);
}
