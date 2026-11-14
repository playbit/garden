/* lib/test/schema_test.c: lib/schema.c on the host, under ASan and UBSan
 * (the Makefile runs it on every build). A schema may be another Garden's,
 * so the parse is fed every truncation and many mutations of valid
 * schemas, and random bytes, and must refuse or parse; then the walk:
 * values converted between two forms of a type both ways, laid out as
 * this compiler lays out the same structs (aarch64's natural alignment),
 * with a nested rec that grew, an enum that gained a variant, links whose
 * targets moved, and a commit's conversion over the fields a program does
 * not know; and the lines that say what differs. */
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lib/schema.h"

static int failed;

#define CHECK(c)                                                   \
    do {                                                           \
        if (!(c)) {                                                \
            fprintf(stderr, "schema_test:%d: %s\n", __LINE__, #c); \
            failed = 1;                                            \
        }                                                          \
    } while (0)

/* ---- a schema written by hand ---------------------------------------------- */

struct w {
    uint8_t  b[SCHEMA_BYTES_MAX];
    uint32_t n;
};

static void k(struct w* w, uint32_t v) {
    w->b[w->n++] = (uint8_t)v;
}
static void u16(struct w* w, uint32_t v) {
    k(w, v & 0xFF);
    k(w, v >> 8);
}
static void u32(struct w* w, uint32_t v) {
    for (int i = 0; i < 4; i++) {
        k(w, (v >> (8 * i)) & 0xFF);
    }
}
static void nm(struct w* w, const char* s) {
    k(w, (uint32_t)strlen(s));
    for (const char* p = s; *p; p++) {
        k(w, (uint8_t)*p);
    }
}
static void rec(struct w* w, uint32_t n) {
    k(w, SCHEMA_REC);
    u16(w, n);
}
static void bound(struct w* w, uint32_t n) {
    k(w, SCHEMA_BUFN);
    u32(w, n);
}

static struct schema sa, sb;

static void parse_ok(struct schema* s, const struct w* w) {
    int64_t r = schema_parse(s, w->b, w->n);
    CHECK(r == 0);
}

/* ---- the forms ---------------------------------------------------------------- */

/* user: rec name bound 16 byte, age int[, born int, email bound 32 byte] */
static void user(struct w* w, int later) {
    rec(w, later ? 4 : 2);
    nm(w, "name");
    bound(w, 16);
    k(w, SCHEMA_BYTE);
    nm(w, "age");
    k(w, SCHEMA_INT);
    if (later) {
        nm(w, "born");
        k(w, SCHEMA_INT);
        nm(w, "email");
        bound(w, 32);
        k(w, SCHEMA_BYTE);
    }
}
struct name16 {
    int64_t len;
    uint8_t b[16];
};
struct email32 {
    int64_t len;
    uint8_t b[32];
};
struct user1 {
    struct name16 name;
    int64_t       age;
};
struct user2 {
    struct name16  name;
    int64_t        age;
    int64_t        born;
    struct email32 email;
};

/* a: rec a int, b rec x int, y int[, z int], c int */
static void nested(struct w* w, int later) {
    rec(w, 3);
    nm(w, "a");
    k(w, SCHEMA_INT);
    nm(w, "b");
    rec(w, later ? 3 : 2);
    nm(w, "x");
    k(w, SCHEMA_INT);
    nm(w, "y");
    k(w, SCHEMA_INT);
    if (later) {
        nm(w, "z");
        k(w, SCHEMA_INT);
    }
    nm(w, "c");
    k(w, SCHEMA_INT);
}

/* s: enum Dot | Circle r float[ | Rect w float, h float] */
static void shape(struct w* w, int later) {
    k(w, SCHEMA_ENUM);
    u16(w, later ? 3 : 2);
    nm(w, "Dot");
    u16(w, 0);
    nm(w, "Circle");
    u16(w, 1);
    nm(w, "r");
    k(w, SCHEMA_FLOAT);
    if (later) {
        nm(w, "Rect");
        u16(w, 2);
        nm(w, "w");
        k(w, SCHEMA_FLOAT);
        nm(w, "h");
        k(w, SCHEMA_FLOAT);
    }
}
struct shape1 {
    uint8_t tag;
    union {
        struct {
            double r;
        } circle;
    } u;
};
struct shape2 {
    uint8_t tag;
    union {
        struct {
            double r;
        } circle;
        struct {
            double w, h;
        } rect;
    } u;
};

/* list: rec items bound 4 Item, head opt link Item, where Item is rec v
 * int, next opt link Item[, w int], the link a back reference */
static void item(struct w* w, int later) {
    rec(w, later ? 3 : 2);
    nm(w, "v");
    k(w, SCHEMA_INT);
    nm(w, "next");
    k(w, SCHEMA_OPT);
    k(w, SCHEMA_LINK);
    k(w, SCHEMA_BACK);
    u16(w, 0);
    if (later) {
        nm(w, "w");
        k(w, SCHEMA_INT);
    }
}
static void list(struct w* w, int later) {
    rec(w, 2);
    nm(w, "items");
    bound(w, 4);
    item(w, later);
    nm(w, "head");
    k(w, SCHEMA_OPT);
    k(w, SCHEMA_LINK);
    item(w, later);
}
struct item1 {
    int64_t v;
    int32_t next;
};
struct item2 {
    int64_t v;
    int32_t next;
    int64_t w;
};
struct list1 {
    int64_t      len;
    struct item1 b[4];
    int32_t      head;
};
struct list2 {
    int64_t      len;
    struct item2 b[4];
    int32_t      head;
};

/* ---- the tests --------------------------------------------------------------- */

static void layouts(void) {
    struct w w = { .n = 0 };
    user(&w, 1);
    parse_ok(&sa, &w);
    CHECK(sa.nodes[1].size == sizeof(struct user2));
    CHECK(sa.nodes[1].align == _Alignof(struct user2));
    w.n = 0;
    shape(&w, 1);
    parse_ok(&sa, &w);
    CHECK(sa.nodes[1].size == sizeof(struct shape2));
    w.n = 0;
    list(&w, 1);
    parse_ok(&sa, &w);
    CHECK(sa.nodes[1].size == sizeof(struct list2));
    CHECK(sa.nodes[sa.nodes[1].child].next != 0);
    CHECK(sa.nodes[sa.nodes[sa.nodes[1].child].next].off == offsetof(struct list2, head));
}

/* An earlier user read by a later program, and back: the later fields
 * zero, then dropped from the earlier's copy and kept in the union's. */
static void users(void) {
    struct w     a = { .n = 0 }, b = { .n = 0 };
    char         why[SCHEMA_WHY_MAX];
    uint32_t     more;
    struct user1 u1 = { { 3, "ann" }, 41 };
    struct user2 u2;
    struct user1 back;
    user(&a, 0);
    user(&b, 1);
    parse_ok(&sa, &a);
    parse_ok(&sb, &b);
    CHECK(schema_compare(&sa, &sb, "user", "entry", why, &more) == 0 && more == SCHEMA_MORE_TO);
    CHECK(schema_check(&sa, (uint8_t*)&u1, sizeof u1) == 0);
    memset(&u2, 0, sizeof u2);
    CHECK(schema_convert(&sa, (uint8_t*)&u1, &sb, (uint8_t*)&u2, "user", why) == 0);
    CHECK(u2.name.len == 3 && memcmp(u2.name.b, "ann", 3) == 0 && u2.age == 41);
    CHECK(u2.born == 0 && u2.email.len == 0);
    u2.born = 1985;
    u2.email.len = 4;
    memcpy(u2.email.b, "a@b.", 4);
    CHECK(schema_compare(&sb, &sa, "user", "entry", why, &more) == 0 && more == SCHEMA_MORE_FROM);
    memset(&back, 0, sizeof back);
    CHECK(schema_convert(&sb, (uint8_t*)&u2, &sa, (uint8_t*)&back, "user", why) == 0);
    CHECK(memcmp(&back, &u1, sizeof back) == 0);
    /* the union is the later form; the earlier program's commit over it */
    uint8_t u[SCHEMA_BYTES_MAX];
    int64_t ul = schema_union(&sb, &sa, u, sizeof u);
    CHECK(ul == (int64_t)b.n && memcmp(u, b.b, b.n) == 0);
    struct user2 kept = u2;
    back.age = 42;
    CHECK(schema_convert(&sa, (uint8_t*)&back, &sb, (uint8_t*)&kept, "user", why) == 0);
    CHECK(kept.age == 42 && kept.born == 1985 && kept.email.len == 4);
    CHECK(schema_check(&sb, (uint8_t*)&kept, sizeof kept) == 0);
}

/* A rec inside that gained a field moves the field after it. */
static void moved(void) {
    struct w a = { .n = 0 }, b = { .n = 0 };
    char     why[SCHEMA_WHY_MAX];
    uint32_t more;
    int64_t  v1[4] = { 1, 2, 3, 4 };
    int64_t  v2[5];
    int64_t  v3[4];
    nested(&a, 0);
    nested(&b, 1);
    parse_ok(&sa, &a);
    parse_ok(&sb, &b);
    CHECK(sb.nodes[1].size == 40);
    CHECK(schema_compare(&sa, &sb, "a", "entry", why, &more) == 0 && more == SCHEMA_MORE_TO);
    memset(v2, 0, sizeof v2);
    CHECK(schema_convert(&sa, (uint8_t*)v1, &sb, (uint8_t*)v2, "a", why) == 0);
    CHECK(v2[0] == 1 && v2[1] == 2 && v2[2] == 3 && v2[3] == 0 && v2[4] == 4);
    v2[3] = 9;
    memset(v3, 0, sizeof v3);
    CHECK(schema_convert(&sb, (uint8_t*)v2, &sa, (uint8_t*)v3, "a", why) == 0);
    CHECK(memcmp(v1, v3, sizeof v1) == 0);
}

/* A variant the reader does not know ends the read; one it knows, a
 * change of tag over a kept value, zeroes what the old variant left. */
static void variants(void) {
    struct w      a = { .n = 0 }, b = { .n = 0 };
    char          why[SCHEMA_WHY_MAX];
    uint32_t      more;
    struct shape2 s2;
    struct shape1 s1;
    shape(&a, 0);
    shape(&b, 1);
    parse_ok(&sa, &a);
    parse_ok(&sb, &b);
    CHECK(schema_compare(&sb, &sa, "s", "entry", why, &more) == 0 && more == SCHEMA_MORE_FROM);
    memset(&s2, 0, sizeof s2);
    s2.tag = 2;
    s2.u.rect.w = 3;
    s2.u.rect.h = 4;
    CHECK(schema_check(&sb, (uint8_t*)&s2, sizeof s2) == 0);
    memset(&s1, 0, sizeof s1);
    CHECK(schema_convert(&sb, (uint8_t*)&s2, &sa, (uint8_t*)&s1, "s", why) == SCHEMA_E_UNKNOWN);
    CHECK(strcmp(why, "s holds Rect, a variant this program does not know") == 0);
    s1.tag = 1;
    s1.u.circle.r = 2;
    CHECK(schema_convert(&sa, (uint8_t*)&s1, &sb, (uint8_t*)&s2, "s", why) == 0);
    CHECK(s2.tag == 1 && s2.u.circle.r == 2 && s2.u.rect.h == 0);
    s2.tag = 3;
    CHECK(schema_check(&sb, (uint8_t*)&s2, sizeof s2) == SCHEMA_E_VALUE);
    /* enum Dot | Small b byte gains Wide w int: the union moves from 1 to
     * 8, and Small, written alike in both, is copied from where it is */
    a.n = 0;
    b.n = 0;
    for (int later = 0; later < 2; later++) {
        struct w* x = later ? &b : &a;
        k(x, SCHEMA_ENUM);
        u16(x, later ? 3 : 2);
        nm(x, "Dot");
        u16(x, 0);
        nm(x, "Small");
        u16(x, 1);
        nm(x, "b");
        k(x, SCHEMA_BYTE);
        if (later) {
            nm(x, "Wide");
            u16(x, 1);
            nm(x, "w");
            k(x, SCHEMA_INT);
        }
    }
    parse_ok(&sa, &a);
    parse_ok(&sb, &b);
    uint8_t small[2] = { 1, 7 };
    uint8_t wide[16];
    memset(wide, 0, sizeof wide);
    CHECK(sa.nodes[1].size == 2 && sb.nodes[1].size == 16);
    CHECK(schema_convert(&sa, small, &sb, wide, "e", why) == 0);
    CHECK(wide[0] == 1 && wide[8] == 7 && wide[1] == 0);
    memset(small, 0, sizeof small);
    CHECK(schema_convert(&sb, wide, &sa, small, "e", why) == 0);
    CHECK(small[0] == 1 && small[1] == 7);
}

/* Links whose targets move when the element grows, both ways; a bound
 * cut short over a kept value zeroes what lies past its length. */
static void links(void) {
    struct w     a = { .n = 0 }, b = { .n = 0 };
    char         why[SCHEMA_WHY_MAX];
    uint32_t     more;
    struct list1 l1;
    struct list2 l2;
    struct list1 back;
    list(&a, 0);
    list(&b, 1);
    parse_ok(&sa, &a);
    parse_ok(&sb, &b);
    CHECK(schema_compare(&sa, &sb, "list", "entry", why, &more) == 0 && more == SCHEMA_MORE_TO);
    memset(&l1, 0, sizeof l1);
    l1.len = 3;
    for (int i = 0; i < 3; i++) {
        l1.b[i].v = 10 * (i + 1);
        l1.b[i].next = i == 0 ? 0 : (int32_t)((uint8_t*)&l1.b[i - 1] - (uint8_t*)&l1.b[i].next);
    }
    l1.head = (int32_t)((uint8_t*)&l1.b[2] - (uint8_t*)&l1.head);
    CHECK(schema_check(&sa, (uint8_t*)&l1, sizeof l1) == 0);
    memset(&l2, 0, sizeof l2);
    CHECK(schema_convert(&sa, (uint8_t*)&l1, &sb, (uint8_t*)&l2, "list", why) == 0);
    CHECK(schema_check(&sb, (uint8_t*)&l2, sizeof l2) == 0);
    CHECK(l2.len == 3 && l2.b[2].v == 30);
    CHECK((uint8_t*)&l2.head + l2.head == (uint8_t*)&l2.b[2]);
    CHECK((uint8_t*)&l2.b[2].next + l2.b[2].next == (uint8_t*)&l2.b[1]);
    CHECK(l2.b[0].next == 0);
    for (int i = 0; i < 3; i++) {
        l2.b[i].w = 100 + i;
    }
    memset(&back, 0, sizeof back);
    CHECK(schema_convert(&sb, (uint8_t*)&l2, &sa, (uint8_t*)&back, "list", why) == 0);
    CHECK(memcmp(&back, &l1, sizeof back) == 0);
    /* the earlier program cuts the list to two and points head at the
     * first: its commit over the kept value */
    back.len = 2;
    back.head = (int32_t)((uint8_t*)&back.b[0] - (uint8_t*)&back.head);
    CHECK(schema_convert(&sa, (uint8_t*)&back, &sb, (uint8_t*)&l2, "list", why) == 0);
    CHECK(l2.len == 2 && l2.b[0].w == 100 && l2.b[1].w == 101 && l2.b[2].w == 0);
    CHECK((uint8_t*)&l2.head + l2.head == (uint8_t*)&l2.b[0]);
    CHECK(schema_check(&sb, (uint8_t*)&l2, sizeof l2) == 0);
    /* a link into padding, past the length, or out of the value */
    l1.head = 4;
    CHECK(schema_check(&sa, (uint8_t*)&l1, sizeof l1) == SCHEMA_E_VALUE);
    l1.len = 1;
    l1.head = (int32_t)((uint8_t*)&l1.b[2] - (uint8_t*)&l1.head);
    CHECK(schema_check(&sa, (uint8_t*)&l1, sizeof l1) == SCHEMA_E_VALUE);
    l1.head = 4096;
    CHECK(schema_check(&sa, (uint8_t*)&l1, sizeof l1) == SCHEMA_E_VALUE);
}

/* Many small parts: a value of more frames than bytes, 20,000 elements of
 * a rec of one bool, and 300 of a bool inside 30 recs, read after their
 * rec gained a field, and back (found by review: the walk's bound was a
 * multiple of the bytes). */
static void many(void) {
    static uint8_t v1[20000], v2[40000], back[20000];
    char           why[SCHEMA_WHY_MAX];
    uint32_t       more;
    for (int later = 0; later < 2; later++) {
        struct w a = { .n = 0 }, b = { .n = 0 };
        for (int form = 0; form < 2; form++) {
            struct w* x = form ? &b : &a;
            rec(x, 1);
            nm(x, "xs");
            if (later == 0) {
                k(x, SCHEMA_ARRN);
                u32(x, 20000);
                rec(x, form ? 2 : 1);
                nm(x, "b");
                k(x, SCHEMA_BOOL);
                if (form) {
                    nm(x, "c");
                    k(x, SCHEMA_BOOL);
                }
            } else {
                k(x, SCHEMA_ARRN);
                u32(x, 300);
                for (int d = 0; d < 30; d++) {
                    rec(x, d == 29 && form ? 2 : 1);
                    nm(x, "r");
                }
                k(x, SCHEMA_BOOL);
                if (form) {
                    nm(x, "c");
                    k(x, SCHEMA_BOOL);
                }
            }
        }
        parse_ok(&sa, &a);
        parse_ok(&sb, &b);
        uint32_t n = sa.nodes[1].size;
        for (uint32_t i = 0; i < n; i++) {
            v1[i] = (uint8_t)(i % 3 == 0);
        }
        CHECK(schema_compare(&sa, &sb, "x", "entry", why, &more) == 0);
        CHECK(schema_check(&sa, v1, n) == 0);
        memset(v2, 0, sizeof v2);
        CHECK(schema_convert(&sa, v1, &sb, v2, "x", why) == 0);
        CHECK(schema_check(&sb, v2, sb.nodes[1].size) == 0);
        memset(back, 0, sizeof back);
        CHECK(schema_convert(&sb, v2, &sa, back, "x", why) == 0);
        CHECK(memcmp(back, v1, n) == 0);
    }
}

/* Two types that reach each other through links, written as lang does: B
 * in full under A's link where A is open, and A in full under B's in the
 * array of B (found by review: their bytes differ, the types do not). */
static void mutual(void) {
    struct w a = { .n = 0 }, b = { .n = 0 };
    char     why[SCHEMA_WHY_MAX];
    uint32_t more;
    for (int later = 0; later < 2; later++) {
        struct w* x = later ? &b : &a;
        rec(x, later ? 3 : 2);
        nm(x, "a");
        rec(x, 2); /* A */
        nm(x, "x");
        k(x, SCHEMA_INT);
        nm(x, "b");
        k(x, SCHEMA_OPT);
        k(x, SCHEMA_LINK);
        rec(x, 2); /* B */
        nm(x, "y");
        k(x, SCHEMA_INT);
        nm(x, "a");
        k(x, SCHEMA_OPT);
        k(x, SCHEMA_LINK);
        k(x, SCHEMA_BACK);
        u16(x, 1); /* A */
        nm(x, "bs");
        k(x, SCHEMA_ARRN);
        u32(x, 2);
        rec(x, 2); /* B */
        nm(x, "y");
        k(x, SCHEMA_INT);
        nm(x, "a");
        k(x, SCHEMA_OPT);
        k(x, SCHEMA_LINK);
        rec(x, 2); /* A */
        nm(x, "x");
        k(x, SCHEMA_INT);
        nm(x, "b");
        k(x, SCHEMA_OPT);
        k(x, SCHEMA_LINK);
        k(x, SCHEMA_BACK);
        u16(x, 1); /* B */
        if (later) {
            nm(x, "z");
            k(x, SCHEMA_INT);
        }
    }
    parse_ok(&sa, &a);
    parse_ok(&sb, &b);
    CHECK(sa.nodes[1].size == 48 && sb.nodes[1].size == 56);
    uint8_t v[48], out[56], back[48];
    int32_t to_b0 = 8, to_a = -24;
    memset(v, 0, sizeof v);
    memcpy(v + 8, &to_b0, 4); /* r.a.b to r.bs[0] */
    memcpy(v + 24, &to_a, 4); /* r.bs[0].a to r.a */
    CHECK(schema_check(&sa, v, sizeof v) == 0);
    CHECK(schema_compare(&sa, &sb, "r", "entry", why, &more) == 0 && more == SCHEMA_MORE_TO);
    memset(out, 0, sizeof out);
    CHECK(schema_convert(&sa, v, &sb, out, "r", why) == 0);
    CHECK(schema_check(&sb, out, sizeof out) == 0);
    CHECK(memcmp(out, v, sizeof v) == 0);
    memset(back, 0, sizeof back);
    CHECK(schema_convert(&sb, out, &sa, back, "r", why) == 0);
    CHECK(memcmp(back, v, sizeof v) == 0);
    /* a link to an int where a B is: refused */
    int32_t to_y = 12; /* r.a.b to r.bs[0].y's middle */
    memcpy(v + 8, &to_y, 4);
    CHECK(schema_check(&sa, v, sizeof v) == SCHEMA_E_VALUE);
}

/* A link to a type of many recs that reaches nothing again, written in
 * full under the link (found by review: the comparison of recursive types
 * gave up after 64 recs). */
static void wide(void) {
    struct w a = { .n = 0 };
    for (int copy = 0; copy < 2; copy++) {
        if (copy == 0) {
            rec(&a, 2);
            nm(&a, "xs");
            k(&a, SCHEMA_ARRN);
            u32(&a, 1);
        } else {
            nm(&a, "l");
            k(&a, SCHEMA_LINK);
        }
        rec(&a, 100);
        for (int i = 0; i < 100; i++) {
            char f[8];
            snprintf(f, sizeof f, "f%d", i);
            nm(&a, f);
            rec(&a, 1);
            nm(&a, "v");
            k(&a, SCHEMA_INT);
        }
    }
    parse_ok(&sa, &a);
    CHECK(sa.nodes[1].size == 808);
    static uint8_t v[808];
    int32_t        to = -800;
    memset(v, 0, sizeof v);
    memcpy(v + 800, &to, 4);
    CHECK(schema_check(&sa, v, sizeof v) == 0);
    to = -792; /* f1 of xs[0]: an int's rec, no T */
    memcpy(v + 800, &to, 4);
    CHECK(schema_check(&sa, v, sizeof v) == SCHEMA_E_VALUE);
}

/* What differs, said. */
static void differences(void) {
    struct w a = { .n = 0 }, b = { .n = 0 };
    char     why[SCHEMA_WHY_MAX];
    uint32_t more;
    user(&a, 0);
    parse_ok(&sa, &a);
    rec(&b, 2);
    nm(&b, "name");
    bound(&b, 16);
    k(&b, SCHEMA_BYTE);
    nm(&b, "born");
    k(&b, SCHEMA_INT);
    parse_ok(&sb, &b);
    CHECK(schema_compare(&sa, &sb, "user", "entry", why, &more) == SCHEMA_E_SHAPE);
    CHECK(strcmp(why, "user has age in its entry where the program has born") == 0);
    b.n = 0;
    rec(&b, 2);
    nm(&b, "name");
    bound(&b, 32);
    k(&b, SCHEMA_BYTE);
    nm(&b, "age");
    k(&b, SCHEMA_FLOAT);
    parse_ok(&sb, &b);
    CHECK(schema_compare(&sa, &sb, "user", "entry", why, &more) == SCHEMA_E_SHAPE);
    CHECK(strcmp(why, "user.name is bound 16 in its entry and bound 32 in the program") == 0);
    b.n = 0;
    rec(&b, 2);
    nm(&b, "name");
    bound(&b, 16);
    k(&b, SCHEMA_BYTE);
    nm(&b, "age");
    k(&b, SCHEMA_FLOAT);
    parse_ok(&sb, &b);
    CHECK(schema_compare(&sa, &sb, "user", "entry", why, &more) == SCHEMA_E_SHAPE);
    CHECK(strcmp(why, "user.age is int in its entry and float in the program") == 0);
    b.n = 0;
    a.n = 0;
    shape(&a, 1);
    parse_ok(&sa, &a);
    k(&b, SCHEMA_ENUM);
    u16(&b, 2);
    nm(&b, "Dot");
    u16(&b, 0);
    nm(&b, "Circle");
    u16(&b, 1);
    nm(&b, "d");
    k(&b, SCHEMA_FLOAT);
    parse_ok(&sb, &b);
    CHECK(schema_compare(&sa, &sb, "s", "object", why, &more) == SCHEMA_E_SHAPE);
    CHECK(strcmp(why, "s.Circle has r in its object where the program has d") == 0);
}

/* Every truncation of a valid schema is refused; mutations and random
 * bytes are refused or parse, and what parses compares with itself and
 * is its own union. */
static void hostile(void) {
    struct w forms[8];
    uint32_t n = 0;
    memset(forms, 0, sizeof forms);
    user(&forms[n++], 0);
    user(&forms[n++], 1);
    nested(&forms[n++], 1);
    shape(&forms[n++], 1);
    list(&forms[n++], 0);
    list(&forms[n++], 1);
    srand(7);
    for (uint32_t f = 0; f < n; f++) {
        for (uint32_t len = 0; len < forms[f].n; len++) {
            CHECK(schema_parse(&sa, forms[f].b, len) < 0);
        }
        for (uint32_t round = 0; round < 20000; round++) {
            struct w m = forms[f];
            uint32_t flips = 1 + (uint32_t)rand() % 3;
            for (uint32_t i = 0; i < flips; i++) {
                m.b[(uint32_t)rand() % m.n] = (uint8_t)rand();
            }
            if (schema_parse(&sa, m.b, m.n) == 0) {
                char     why[SCHEMA_WHY_MAX];
                uint32_t more;
                uint8_t  u[SCHEMA_BYTES_MAX];
                CHECK(schema_compare(&sa, &sa, "x", "entry", why, &more) == 0 && more == 0);
                CHECK(schema_union(&sa, &sa, u, sizeof u) == (int64_t)m.n);
                if (!sa.nodes[1].var && sa.nodes[1].size <= 1 << 16) {
                    static uint8_t v[1 << 16];
                    static uint8_t out[1 << 16];
                    memset(v, 0, sa.nodes[1].size);
                    if (schema_check(&sa, v, sa.nodes[1].size) == 0) {
                        memset(out, 0, sa.nodes[1].size);
                        CHECK(schema_convert(&sa, v, &sa, out, "x", why) == 0);
                    }
                }
            }
        }
    }
    for (uint32_t round = 0; round < 200000; round++) {
        uint8_t  b[64];
        uint32_t len = 1 + (uint32_t)rand() % sizeof b;
        for (uint32_t i = 0; i < len; i++) {
            b[i] = (uint8_t)(rand() % 32);
        }
        (void)schema_parse(&sb, b, len);
    }
    /* deeper than the limit */
    struct w deep = { .n = 0 };
    for (uint32_t i = 0; i < SCHEMA_DEPTH_MAX + 1; i++) {
        k(&deep, SCHEMA_OPT);
    }
    k(&deep, SCHEMA_INT);
    CHECK(schema_parse(&sa, deep.b, deep.n) == SCHEMA_E_FORM);
    /* a slice is not read yet */
    struct w slice = { .n = 0 };
    k(&slice, SCHEMA_SLICE);
    k(&slice, SCHEMA_BYTE);
    CHECK(schema_parse(&sa, slice.b, slice.n) == SCHEMA_E_SLICE);
    /* a back reference outside a link */
    struct w back = { .n = 0 };
    rec(&back, 1);
    nm(&back, "x");
    k(&back, SCHEMA_BACK);
    u16(&back, 0);
    CHECK(schema_parse(&sa, back.b, back.n) == SCHEMA_E_FORM);
}

int main(void) {
    layouts();
    users();
    moved();
    variants();
    links();
    many();
    mutual();
    wide();
    differences();
    hostile();
    if (failed) {
        return 1;
    }
    printf("schema_test: ok\n");
    return 0;
}
