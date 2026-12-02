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
static void bufn(struct w* w, uint32_t n) {
    k(w, SCHEMA_BUFN);
    u32(w, n);
}

static struct schema sa, sb;

/* A fixed-size value of a converted over out as one of b. */
static int64_t conv(
    const struct schema* a,
    const uint8_t*       v,
    const struct schema* b,
    uint8_t*             out,
    const char*          key,
    char*                why) {
    return schema_convert(a, v, a->nodes[1].size, b, out, b->nodes[1].size, 0, key, why, NULL);
}

static void parse_ok(struct schema* s, const struct w* w) {
    int64_t r = schema_parse(s, w->b, w->n);
    CHECK(r == 0);
}

/* ---- the forms ---------------------------------------------------------------- */

/* user: rec name buffer 16 byte, age int[, born int, email buffer 32 byte] */
static void user(struct w* w, int later) {
    rec(w, later ? 4 : 2);
    nm(w, "name");
    bufn(w, 16);
    k(w, SCHEMA_BYTE);
    nm(w, "age");
    k(w, SCHEMA_INT);
    if (later) {
        nm(w, "born");
        k(w, SCHEMA_INT);
        nm(w, "email");
        bufn(w, 32);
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

/* list: rec items buffer 4 Item, head opt link Item, where Item is rec v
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
    bufn(w, 4);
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
    CHECK(conv(&sa, (uint8_t*)&u1, &sb, (uint8_t*)&u2, "user", why) == 0);
    CHECK(u2.name.len == 3 && memcmp(u2.name.b, "ann", 3) == 0 && u2.age == 41);
    CHECK(u2.born == 0 && u2.email.len == 0);
    u2.born = 1985;
    u2.email.len = 4;
    memcpy(u2.email.b, "a@b.", 4);
    CHECK(schema_compare(&sb, &sa, "user", "entry", why, &more) == 0 && more == SCHEMA_MORE_FROM);
    memset(&back, 0, sizeof back);
    CHECK(conv(&sb, (uint8_t*)&u2, &sa, (uint8_t*)&back, "user", why) == 0);
    CHECK(memcmp(&back, &u1, sizeof back) == 0);
    /* the union is the later form; the earlier program's commit over it */
    uint8_t u[SCHEMA_BYTES_MAX];
    int64_t ul = schema_union(&sb, &sa, u, sizeof u);
    CHECK(ul == (int64_t)b.n && memcmp(u, b.b, b.n) == 0);
    struct user2 kept = u2;
    back.age = 42;
    CHECK(conv(&sa, (uint8_t*)&back, &sb, (uint8_t*)&kept, "user", why) == 0);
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
    CHECK(conv(&sa, (uint8_t*)v1, &sb, (uint8_t*)v2, "a", why) == 0);
    CHECK(v2[0] == 1 && v2[1] == 2 && v2[2] == 3 && v2[3] == 0 && v2[4] == 4);
    v2[3] = 9;
    memset(v3, 0, sizeof v3);
    CHECK(conv(&sb, (uint8_t*)v2, &sa, (uint8_t*)v3, "a", why) == 0);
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
    CHECK(conv(&sb, (uint8_t*)&s2, &sa, (uint8_t*)&s1, "s", why) == SCHEMA_E_UNKNOWN);
    CHECK(strcmp(why, "s holds Rect, a variant this program does not know") == 0);
    s1.tag = 1;
    s1.u.circle.r = 2;
    CHECK(conv(&sa, (uint8_t*)&s1, &sb, (uint8_t*)&s2, "s", why) == 0);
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
    CHECK(conv(&sa, small, &sb, wide, "e", why) == 0);
    CHECK(wide[0] == 1 && wide[8] == 7 && wide[1] == 0);
    memset(small, 0, sizeof small);
    CHECK(conv(&sb, wide, &sa, small, "e", why) == 0);
    CHECK(small[0] == 1 && small[1] == 7);
}

/* Links whose targets move when the element grows, both ways; a counted
 * buffer cut short over a kept value zeroes what lies past its length. */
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
    CHECK(conv(&sa, (uint8_t*)&l1, &sb, (uint8_t*)&l2, "list", why) == 0);
    CHECK(schema_check(&sb, (uint8_t*)&l2, sizeof l2) == 0);
    CHECK(l2.len == 3 && l2.b[2].v == 30);
    CHECK((uint8_t*)&l2.head + l2.head == (uint8_t*)&l2.b[2]);
    CHECK((uint8_t*)&l2.b[2].next + l2.b[2].next == (uint8_t*)&l2.b[1]);
    CHECK(l2.b[0].next == 0);
    for (int i = 0; i < 3; i++) {
        l2.b[i].w = 100 + i;
    }
    memset(&back, 0, sizeof back);
    CHECK(conv(&sb, (uint8_t*)&l2, &sa, (uint8_t*)&back, "list", why) == 0);
    CHECK(memcmp(&back, &l1, sizeof back) == 0);
    /* the earlier program cuts the list to two and points head at the
     * first: its commit over the kept value */
    back.len = 2;
    back.head = (int32_t)((uint8_t*)&back.b[0] - (uint8_t*)&back.head);
    CHECK(conv(&sa, (uint8_t*)&back, &sb, (uint8_t*)&l2, "list", why) == 0);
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
        CHECK(conv(&sa, v1, &sb, v2, "x", why) == 0);
        CHECK(schema_check(&sb, v2, sb.nodes[1].size) == 0);
        memset(back, 0, sizeof back);
        CHECK(conv(&sb, v2, &sa, back, "x", why) == 0);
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
    CHECK(conv(&sa, v, &sb, out, "r", why) == 0);
    CHECK(schema_check(&sb, out, sizeof out) == 0);
    CHECK(memcmp(out, v, sizeof v) == 0);
    memset(back, 0, sizeof back);
    CHECK(conv(&sb, out, &sa, back, "r", why) == 0);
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

/* chain: rec boots int[, wide int], entries buffer Entry, where Entry is rec
 * boot int, n int, prev opt link Entry[, weight int]: an object's value,
 * which grows (docs/lang.md 3, "A root that is an object"). */
static void chain(struct w* w, int later) {
    rec(w, later ? 3 : 2);
    nm(w, "boots");
    k(w, SCHEMA_INT);
    if (later) {
        nm(w, "wide");
        k(w, SCHEMA_INT);
    }
    nm(w, "entries");
    k(w, SCHEMA_BUF);
    rec(w, later ? 4 : 3);
    nm(w, "boot");
    k(w, SCHEMA_INT);
    nm(w, "n");
    k(w, SCHEMA_INT);
    nm(w, "prev");
    k(w, SCHEMA_OPT);
    k(w, SCHEMA_LINK);
    k(w, SCHEMA_BACK);
    u16(w, 0);
    if (later) {
        nm(w, "weight");
        k(w, SCHEMA_INT);
    }
}
struct entry1 {
    int64_t boot, n;
    int32_t prev;
};
struct entry2 {
    int64_t boot, n;
    int32_t prev;
    int64_t weight;
};

/* An object's value converted between two forms, both ways: a field
 * before the growing one, an element that grew, links between elements,
 * the lengths bounded by the bytes, a link left on an element past the
 * length, the measure; and a packed enum that gained a variant. */
static void objects(void) {
    struct w a = { .n = 0 }, b = { .n = 0 };
    char     why[SCHEMA_WHY_MAX];
    uint32_t more;
    chain(&a, 0);
    chain(&b, 1);
    parse_ok(&sa, &a);
    parse_ok(&sb, &b);
    CHECK(sa.nodes[1].var && sa.nodes[1].size == 16 && sb.nodes[1].size == 24);
    CHECK(schema_compare(&sa, &sb, "chain", "object", why, &more) == 0 && more == SCHEMA_MORE_TO);
    CHECK(schema_compare(&sb, &sa, "chain", "object", why, &more) == 0 && more == SCHEMA_MORE_FROM);
    uint8_t u[SCHEMA_BYTES_MAX];
    CHECK(schema_union(&sa, &sb, u, sizeof u) == (int64_t)b.n && memcmp(u, b.b, b.n) == 0);
    struct {
        int64_t       boots, len;
        struct entry1 e[3];
    } v1;
    memset(&v1, 0, sizeof v1);
    v1.boots = 2;
    v1.len = 3;
    for (int i = 0; i < 3; i++) {
        v1.e[i].n = i;
        v1.e[i].prev = i == 0 ? 0 : (int32_t)((uint8_t*)&v1.e[i - 1] - (uint8_t*)&v1.e[i].prev);
    }
    struct schema_conv r;
    CHECK(
        schema_convert(&sa, (uint8_t*)&v1, sizeof v1, &sb, NULL, UINT64_MAX, 0, "chain", why, &r)
        == 0);
    CHECK(r.end == 24 + 3 * sizeof(struct entry2) && r.elements == 3 && r.loose == 0);
    struct {
        int64_t       boots, wide, len;
        struct entry2 e[3];
    } v2;
    memset(&v2, 0xEE, sizeof v2);
    memset(&v2, 0, 24);
    CHECK(
        schema_convert(
            &sa, (uint8_t*)&v1, sizeof v1, &sb, (uint8_t*)&v2, sizeof v2, 0, "chain", why, &r)
        == 0);
    CHECK(v2.boots == 2 && v2.wide == 0 && v2.len == 3 && v2.e[2].n == 2);
    CHECK((uint8_t*)&v2.e[2].prev + v2.e[2].prev == (uint8_t*)&v2.e[1]);
    CHECK(v2.e[0].prev == 0);
    /* back, the later fields dropped: the value as it was */
    uint8_t back[sizeof v1];
    memset(back, 0, sizeof back);
    CHECK(
        schema_convert(&sb, (uint8_t*)&v2, sizeof v2, &sa, back, sizeof back, 0, "chain", why, &r)
        == 0);
    CHECK(memcmp(back, &v1, sizeof v1) == 0);
    /* a length past the bytes, a negative one, and too little room */
    v1.len = 4;
    CHECK(
        schema_convert(&sa, (uint8_t*)&v1, sizeof v1, &sb, NULL, UINT64_MAX, 0, "chain", why, &r)
        == SCHEMA_E_VALUE);
    v1.len = -1;
    CHECK(
        schema_convert(&sa, (uint8_t*)&v1, sizeof v1, &sb, NULL, UINT64_MAX, 0, "chain", why, &r)
        == SCHEMA_E_VALUE);
    v1.len = 3;
    CHECK(
        schema_convert(
            &sa, (uint8_t*)&v1, sizeof v1, &sb, (uint8_t*)&v2, sizeof v2 - 8, 0, "chain", why, &r)
        == SCHEMA_E_LIMIT);
    /* a link left on an element past the length, after a trim: refused,
     * or with SCHEMA_LOOSE written 0 and counted */
    v1.len = 2;
    v1.e[1].prev = (int32_t)((uint8_t*)&v1.e[2] - (uint8_t*)&v1.e[1].prev);
    CHECK(
        schema_convert(&sa, (uint8_t*)&v1, sizeof v1, &sb, NULL, UINT64_MAX, 0, "chain", why, &r)
        == SCHEMA_E_VALUE);
    memset(&v2, 0, sizeof v2);
    CHECK(
        schema_convert(
            &sa,
            (uint8_t*)&v1,
            sizeof v1,
            &sb,
            (uint8_t*)&v2,
            sizeof v2,
            SCHEMA_LOOSE,
            "chain",
            why,
            &r)
        == 0);
    CHECK(r.loose == 1 && v2.len == 2 && v2.e[1].prev == 0);
    /* a rec that grows against one that does not */
    a.n = 0;
    rec(&a, 1);
    nm(&a, "boots");
    k(&a, SCHEMA_INT);
    parse_ok(&sa, &a);
    CHECK(schema_compare(&sb, &sa, "chain", "object", why, &more) == SCHEMA_E_SHAPE);
    CHECK(strcmp(why, "chain grows in its object and is fixed-size in the program") == 0);
    /* packed enum Dot | Circle r float, gaining Rect w float, h float */
    a.n = 0;
    b.n = 0;
    k(&a, SCHEMA_PACKED);
    shape(&a, 0);
    k(&b, SCHEMA_PACKED);
    shape(&b, 1);
    parse_ok(&sa, &a);
    parse_ok(&sb, &b);
    struct shape1 s1 = { 1, { { 2.5 } } };
    struct shape2 s2;
    memset(&s2, 0, sizeof s2);
    CHECK(
        schema_convert(
            &sa, (uint8_t*)&s1, sizeof s1, &sb, (uint8_t*)&s2, sizeof s2, 0, "s", why, &r)
        == 0);
    CHECK(s2.tag == 1 && s2.u.circle.r == 2.5);
    s2.tag = 2;
    CHECK(
        schema_convert(
            &sb, (uint8_t*)&s2, sizeof s2, &sa, (uint8_t*)&s1, sizeof s1, 0, "s", why, &r)
        == SCHEMA_E_UNKNOWN);
}

/* The review of #176's cases: a variable-size enum at the root whose
 * value is its tag alone, a packed enum cut at its live variant with no
 * byte more, a bare link left on no value, and a measure past its bound. */
static void cut(void) {
    struct w           a = { .n = 0 }, b = { .n = 0 };
    char               why[SCHEMA_WHY_MAX];
    struct schema_conv r;
    /* enum A a int, b int | B v buffer int, gaining C: one byte, tag 0 */
    for (int later = 0; later < 2; later++) {
        struct w* x = later ? &b : &a;
        k(x, SCHEMA_ENUM);
        u16(x, later ? 3 : 2);
        nm(x, "A");
        u16(x, 2);
        nm(x, "a");
        k(x, SCHEMA_INT);
        nm(x, "b");
        k(x, SCHEMA_INT);
        nm(x, "B");
        u16(x, 1);
        nm(x, "v");
        k(x, SCHEMA_BUF);
        k(x, SCHEMA_INT);
        if (later) {
            nm(x, "C");
            u16(x, 0);
        }
    }
    parse_ok(&sa, &a);
    parse_ok(&sb, &b);
    uint8_t* one = malloc(1);
    one[0] = 0;
    CHECK(
        schema_convert(&sa, one, 1, &sb, NULL, UINT64_MAX, SCHEMA_LOOSE, "e", why, &r)
        == SCHEMA_E_VALUE);
    free(one);
    /* rec x int, p packed (Dot | Rect w int, h int), gaining y int before
     * the growing p: x and Dot are 9 bytes, as the value is cut */
    a.n = 0;
    b.n = 0;
    for (int later = 0; later < 2; later++) {
        struct w* x = later ? &b : &a;
        rec(x, later ? 3 : 2);
        nm(x, "x");
        k(x, SCHEMA_INT);
        if (later) {
            nm(x, "y");
            k(x, SCHEMA_INT);
        }
        nm(x, "p");
        k(x, SCHEMA_PACKED);
        k(x, SCHEMA_ENUM);
        u16(x, 2);
        nm(x, "Dot");
        u16(x, 0);
        nm(x, "Rect");
        u16(x, 2);
        nm(x, "w");
        k(x, SCHEMA_INT);
        nm(x, "h");
        k(x, SCHEMA_INT);
    }
    parse_ok(&sa, &a);
    parse_ok(&sb, &b);
    uint8_t* nine = malloc(9);
    int64_t  x7 = 7;
    memcpy(nine, &x7, 8);
    nine[8] = 0;
    uint8_t out[48];
    memset(out, 0, sizeof out);
    CHECK(schema_convert(&sa, nine, 9, &sb, out, 17, 0, "c", why, &r) == 0);
    CHECK(memcmp(out, &x7, 8) == 0 && out[16] == 0 && r.end <= 17);
    free(nine);
    /* the reach of a variable-size enum or opt that is not cut: its whole
     * fixed part, as the program's own check of an extent wants it (found
     * by review: it reached its tag alone) */
    a.n = 0;
    b.n = 0;
    for (int later = 0; later < 2; later++) {
        struct w* x = later ? &b : &a;
        rec(x, later ? 3 : 2);
        nm(x, "x");
        k(x, SCHEMA_INT);
        if (later) {
            nm(x, "y");
            k(x, SCHEMA_INT);
        }
        nm(x, "t");
        k(x, SCHEMA_OPT);
        k(x, SCHEMA_BUF);
        k(x, SCHEMA_INT);
    }
    parse_ok(&sa, &a);
    parse_ok(&sb, &b);
    uint8_t none[24];
    memset(none, 0, sizeof none);
    CHECK(schema_convert(&sa, none, sizeof none, &sb, NULL, UINT64_MAX, 0, "t", why, &r) == 0);
    CHECK(r.end == sb.nodes[1].size && r.end == 32);
    /* enum A | B v buffer int | C big arr 4 int gaining D, live A: the whole
     * enum, 40 bytes, as the program's check wants a fixed variant's */
    a.n = 0;
    b.n = 0;
    for (int later = 0; later < 2; later++) {
        struct w* x = later ? &b : &a;
        k(x, SCHEMA_ENUM);
        u16(x, later ? 4 : 3);
        nm(x, "A");
        u16(x, 0);
        nm(x, "B");
        u16(x, 1);
        nm(x, "v");
        k(x, SCHEMA_BUF);
        k(x, SCHEMA_INT);
        nm(x, "C");
        u16(x, 1);
        nm(x, "big");
        k(x, SCHEMA_ARRN);
        u32(x, 4);
        k(x, SCHEMA_INT);
        if (later) {
            nm(x, "D");
            u16(x, 0);
        }
    }
    parse_ok(&sa, &a);
    parse_ok(&sb, &b);
    uint8_t ea[40];
    memset(ea, 0, sizeof ea);
    CHECK(schema_convert(&sa, ea, sizeof ea, &sb, NULL, UINT64_MAX, 0, "e", why, &r) == 0);
    CHECK(r.end == 40 && sb.nodes[1].size == 40);
    /* a bare link left on no value: no None to write */
    a.n = 0;
    rec(&a, 2);
    nm(&a, "xs");
    bufn(&a, 2);
    rec(&a, 1);
    nm(&a, "v");
    k(&a, SCHEMA_INT);
    nm(&a, "l");
    k(&a, SCHEMA_LINK);
    rec(&a, 1);
    nm(&a, "v");
    k(&a, SCHEMA_INT);
    parse_ok(&sa, &a);
    struct {
        int64_t len, v[2];
        int32_t l;
    } lv = { 1, { 1, 2 }, -8 }; /* to xs[1], past the length */
    uint8_t lo[32];
    memset(lo, 0, sizeof lo);
    CHECK(
        schema_convert(
            &sa, (uint8_t*)&lv, sizeof lv, &sa, lo, sizeof lo, SCHEMA_LOOSE, "s", why, &r)
        == SCHEMA_E_UNKNOWN);
    CHECK(strcmp(why, "s.l is a link on no value, which only an opt link can hold") == 0);
    /* a measure past its bound */
    chain(&a, 0);
    a.n = 0;
    chain(&a, 0);
    parse_ok(&sa, &a);
    struct {
        int64_t       boots, len;
        struct entry1 e[3];
    } v1;
    memset(&v1, 0, sizeof v1);
    v1.len = 3;
    CHECK(
        schema_convert(&sa, (uint8_t*)&v1, sizeof v1, &sa, NULL, 40, 0, "c", why, &r)
        == SCHEMA_E_LIMIT);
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
    bufn(&b, 16);
    k(&b, SCHEMA_BYTE);
    nm(&b, "born");
    k(&b, SCHEMA_INT);
    parse_ok(&sb, &b);
    CHECK(schema_compare(&sa, &sb, "user", "entry", why, &more) == SCHEMA_E_SHAPE);
    CHECK(strcmp(why, "user has age in its entry where the program has born") == 0);
    b.n = 0;
    rec(&b, 2);
    nm(&b, "name");
    bufn(&b, 32);
    k(&b, SCHEMA_BYTE);
    nm(&b, "age");
    k(&b, SCHEMA_FLOAT);
    parse_ok(&sb, &b);
    CHECK(schema_compare(&sa, &sb, "user", "entry", why, &more) == SCHEMA_E_SHAPE);
    CHECK(strcmp(why, "user.name is buffer 16 in its entry and buffer 32 in the program") == 0);
    b.n = 0;
    rec(&b, 2);
    nm(&b, "name");
    bufn(&b, 16);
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
    chain(&forms[n++], 1);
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
                if (sa.nodes[1].var) {
                    /* random bytes as a value of an object's: every length
                     * bounded by them, every write by the room */
                    static uint8_t     v[4096];
                    static uint8_t     out[1 << 16];
                    struct schema_conv r;
                    for (uint32_t i = 0; i < sizeof v; i++) {
                        v[i] = (uint8_t)(rand() % 4 == 0 ? rand() : 0);
                    }
                    (void)schema_convert(
                        &sa, v, sizeof v, &sa, NULL, UINT64_MAX, SCHEMA_LOOSE, "x", why, &r);
                    (void)schema_convert(
                        &sa, v, sizeof v, &sa, out, sizeof out, SCHEMA_LOOSE, "x", why, &r);
                }
                if (!sa.nodes[1].var && sa.nodes[1].size <= 1 << 16) {
                    static uint8_t v[1 << 16];
                    static uint8_t out[1 << 16];
                    memset(v, 0, sa.nodes[1].size);
                    if (schema_check(&sa, v, sa.nodes[1].size) == 0) {
                        memset(out, 0, sa.nodes[1].size);
                        CHECK(conv(&sa, v, &sa, out, "x", why) == 0);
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
    /* A slice contributes its header to the fixed layout. */
    struct w slice = { .n = 0 };
    k(&slice, SCHEMA_SLICE);
    k(&slice, SCHEMA_BYTE);
    CHECK(schema_parse(&sa, slice.b, slice.n) == 0 && sa.nodes[1].size == 16);
    /* a back reference outside a link */
    struct w back = { .n = 0 };
    rec(&back, 1);
    nm(&back, "x");
    k(&back, SCHEMA_BACK);
    u16(&back, 0);
    CHECK(schema_parse(&sa, back.b, back.n) == SCHEMA_E_FORM);
}

/* Explicit tags have four bytes and compare by name and number across stored versions. */
static void tagged(void) {
    struct w old = { 0 };
    k(&old, SCHEMA_ENUM_U32);
    u16(&old, 2);
    nm(&old, "Circle");
    u32(&old, 100);
    nm(&old, "Rect");
    u32(&old, 512);
    struct w later = old;
    later.b[1] = 3;
    nm(&later, "Dot");
    u32(&later, UINT32_MAX);
    parse_ok(&sa, &old);
    parse_ok(&sb, &later);
    CHECK(sa.nodes[1].size == 4 && sa.nodes[1].align == 4);
    char     why[SCHEMA_WHY_MAX];
    uint32_t more;
    CHECK(schema_compare(&sa, &sb, "shape", "entry", why, &more) == 0 && more == SCHEMA_MORE_TO);
    uint8_t both[SCHEMA_BYTES_MAX];
    CHECK(schema_union(&sa, &sb, both, sizeof both) == later.n);
    CHECK(memcmp(both, later.b, later.n) == 0);
    uint8_t rect[] = { 0, 2, 0, 0 }, out[4] = { 0 };
    CHECK(schema_check(&sa, rect, 4) == 0);
    CHECK(conv(&sa, rect, &sb, out, "shape", why) == 0 && memcmp(out, rect, 4) == 0);
    uint8_t dot[] = { 255, 255, 255, 255 };
    CHECK(schema_check(&sb, dot, 4) == 0 && schema_check(&sa, dot, 4) == SCHEMA_E_VALUE);
    CHECK(conv(&sb, dot, &sa, out, "shape", why) == SCHEMA_E_UNKNOWN && strstr(why, "Dot"));
    rect[2] = 1;
    CHECK(schema_check(&sa, rect, 4) == SCHEMA_E_VALUE);
    CHECK(conv(&sa, rect, &sb, out, "shape", why) == SCHEMA_E_VALUE);
    CHECK(schema_parse(&sb, later.b, later.n - 1) == SCHEMA_E_FORM);
    old.b[old.n - 4] = 1; /* Rect#513 */
    parse_ok(&sa, &old);
    parse_ok(&sb, &later);
    CHECK(schema_compare(&sa, &sb, "shape", "entry", why, &more) == SCHEMA_E_SHAPE);
    struct w before = { 0 }, after = { 0 };
    bufn(&before, 8);
    rec(&before, 0);
    bufn(&after, 8);
    rec(&after, 1);
    nm(&after, "shape");
    memcpy(after.b + after.n, old.b, old.n);
    after.n += old.n;
    parse_ok(&sa, &before);
    parse_ok(&sb, &after);
    CHECK(schema_compare(&sa, &sb, "rows", "entry", why, &more) == SCHEMA_E_SHAPE);
    memset(after.b + after.n - 4, 0, 4); /* The later field can now start at zero. */
    parse_ok(&sb, &after);
    CHECK(schema_compare(&sa, &sb, "rows", "entry", why, &more) == 0 && more == SCHEMA_MORE_TO);
    old.b[old.n - 4] = 100;
    old.b[old.n - 3] = 0; /* Rect and Circle now both have tag 100 */
    CHECK(schema_parse(&sa, old.b, old.n) == SCHEMA_E_FORM);
}

/* A fieldless variant gains a bool. A wider variant moves that bool to
 * offset eight, and changing only the tag's high byte clears its old bytes. */
static void tagged_fields(void) {
    struct w old = { 0 }, later = { 0 };
    for (uint32_t version = 0; version < 2; version++) {
        struct w* w = version ? &later : &old;
        k(w, SCHEMA_ENUM_U32);
        u16(w, version ? 3 : 2);
        if (version) {
            k(w, 0);
        }
        nm(w, "On");
        u32(w, 256);
        if (version) {
            u16(w, 1);
            nm(w, "on");
            k(w, SCHEMA_BOOL);
        }
        nm(w, "Off");
        u32(w, 0);
        if (version) {
            k(w, 0);
            nm(w, "Wide");
            u32(w, UINT32_MAX);
            u16(w, 1);
            nm(w, "r");
            k(w, SCHEMA_FLOAT);
        }
    }
    parse_ok(&sa, &old);
    parse_ok(&sb, &later);
    char     why[SCHEMA_WHY_MAX];
    uint32_t more;
    uint8_t  merged[SCHEMA_BYTES_MAX];
    CHECK(sb.nodes[1].align == 8 && sb.nodes[1].size == 16);
    CHECK(schema_compare(&sa, &sb, "s", "entry", why, &more) == 0 && more == SCHEMA_MORE_TO);
    CHECK(schema_union(&sa, &sb, merged, sizeof merged) == later.n);
    CHECK(memcmp(merged, later.b, later.n) == 0);
    CHECK(schema_union(&sb, &sa, merged, sizeof merged) == later.n);
    CHECK(memcmp(merged, later.b, later.n) == 0);
    uint8_t on[4] = { 0, 1 }, value[16] = { 0 };
    value[8] = 7;
    CHECK(schema_check(&sb, value, sizeof value) == 0); /* Off has no fields */
    CHECK(conv(&sa, on, &sb, value, "s", why) == 0 && value[1] == 1 && value[8] == 0);
    value[8] = 1;
    CHECK(conv(&sa, on, &sb, value, "s", why) == 0 && value[8] == 1); /* same tag keeps fields */
    value[8] = 2;
    CHECK(schema_check(&sb, value, sizeof value) == SCHEMA_E_VALUE);
    struct w packed = { 0 };
    k(&packed, SCHEMA_PACKED);
    memcpy(packed.b + packed.n, later.b, later.n);
    packed.n += later.n;
    parse_ok(&sb, &packed);
    struct schema_conv r;
    uint8_t            out[16] = { 0 };
    value[8] = 1;
    CHECK(schema_convert(&sb, value, 9, &sb, out, 9, 0, "s", why, &r) == 0 && r.end == 9);
    CHECK(out[1] == 1 && out[8] == 1);
    CHECK(schema_convert(&sb, value, 8, &sb, out, 9, 0, "s", why, &r) == SCHEMA_E_VALUE);
    memset(value, 0, sizeof value);
    CHECK(schema_convert(&sb, value, 4, &sb, out, 4, 0, "s", why, &r) == 0 && r.end == 4);
    CHECK(schema_convert(&sb, value, 3, &sb, out, 4, 0, "s", why, &r) == SCHEMA_E_VALUE);
    CHECK(schema_convert(&sb, value, 4, &sb, out, 3, 0, "s", why, &r) == SCHEMA_E_LIMIT);
    later.b[later.n - 5] = 0; /* a payload marker needs a nonzero count */
    CHECK(schema_parse(&sb, later.b, later.n) == SCHEMA_E_FORM);
}

/* The zero tag exists, but its payload also needs a zero when a live
 * element of a stored buffer gains this field. An optional link has one. */
static void tagged_zero_payload(void) {
    struct w before = { 0 };
    bufn(&before, 1);
    rec(&before, 1);
    nm(&before, "number");
    k(&before, SCHEMA_INT);
    parse_ok(&sa, &before);
    for (uint32_t optional = 0; optional <= 1; optional++) {
        struct w after = { 0 };
        bufn(&after, 1);
        rec(&after, 2);
        nm(&after, "number");
        k(&after, SCHEMA_INT);
        nm(&after, "added");
        k(&after, SCHEMA_ENUM_U32);
        u16(&after, 1);
        k(&after, 0);
        nm(&after, "Pick");
        u32(&after, 0);
        u16(&after, 1);
        nm(&after, "target");
        if (optional) {
            k(&after, SCHEMA_OPT);
        }
        k(&after, SCHEMA_LINK);
        k(&after, SCHEMA_INT);
        parse_ok(&sb, &after);
        uint32_t more;
        char     why[SCHEMA_WHY_MAX];
        int64_t  result = schema_compare(&sa, &sb, "items", "entry", why, &more);
        if (optional) {
            CHECK(result == 0 && more == SCHEMA_MORE_TO);
        } else {
            CHECK(
                result == SCHEMA_E_SHAPE && strstr(why, "added is a new field with no zero value"));
        }
        /* An older program can project an existing item, then commit a
         * changed number while preserving the unknown link back to it. */
        struct {
            int64_t  len, number;
            uint32_t tag;
            int32_t  target;
        } kept = { 1, 42, 0, -12 };
        int64_t known[2] = { 0 };
        CHECK(
            schema_compare(&sb, &sa, "items", "entry", why, &more) == 0
            && more == SCHEMA_MORE_FROM);
        CHECK(schema_check(&sb, (uint8_t*)&kept, sizeof kept) == 0);
        CHECK(conv(&sb, (uint8_t*)&kept, &sa, (uint8_t*)known, "items", why) == 0);
        CHECK(known[0] == 1 && known[1] == 42);
        known[1] = 7;
        CHECK(conv(&sa, (uint8_t*)known, &sb, (uint8_t*)&kept, "items", why) == 0);
        CHECK(kept.number == 7 && kept.target == -12);
        CHECK(schema_check(&sb, (uint8_t*)&kept, sizeof kept) == 0);
    }
}

/* A stored signed word must name a tag before narrowing, in both the
 * measuring walk and the write. An enum with any payload stays incompatible. */
static void int_tags(void) {
    struct w old = { 0 }, tags = { 0 };
    k(&old, SCHEMA_INT);
    k(&tags, SCHEMA_ENUM_U32);
    u16(&tags, 2);
    nm(&tags, "Person");
    u32(&tags, 0);
    nm(&tags, "Last");
    u32(&tags, UINT32_MAX);
    parse_ok(&sa, &old);
    parse_ok(&sb, &tags);
    char     why[SCHEMA_WHY_MAX];
    uint32_t more;
    CHECK(schema_compare(&sa, &sb, "who", "entry", why, &more) == 0 && more == SCHEMA_MORE_TO);
    CHECK(schema_compare(&sb, &sa, "who", "entry", why, &more) == SCHEMA_E_SHAPE);
    uint8_t merged[SCHEMA_BYTES_MAX];
    CHECK(schema_union(&sa, &sb, merged, sizeof merged) == tags.n);
    CHECK(memcmp(merged, tags.b, tags.n) == 0);
    int64_t values[] = { 0, UINT32_MAX, 1, -1, INT64_MIN, (int64_t)UINT32_MAX + 1 };
    for (size_t i = 0; i < sizeof values / sizeof values[0]; i++) {
        uint32_t tag = 42;
        for (int write = 0; write < 2; write++) {
            struct schema_conv r;
            int64_t            result = schema_convert(
                &sa,
                (uint8_t*)&values[i],
                sizeof values[i],
                &sb,
                write ? (uint8_t*)&tag : NULL,
                sizeof tag,
                0,
                "who",
                why,
                &r);
            if (i < 2) {
                CHECK(result == 0 && r.end == sizeof tag);
                CHECK(!write || tag == (uint32_t)values[i]);
            } else {
                CHECK(result == SCHEMA_E_UNKNOWN && tag == 42);
                char message[96];
                snprintf(
                    message,
                    sizeof message,
                    "who holds %lld, not a declared enum#u32 tag",
                    (long long)values[i]);
                CHECK(strcmp(why, message) == 0);
            }
        }
    }
    tags.b[1]++;
    k(&tags, 0);
    nm(&tags, "WithField");
    u32(&tags, 1);
    u16(&tags, 1);
    nm(&tags, "field");
    k(&tags, SCHEMA_BYTE);
    parse_ok(&sb, &tags);
    CHECK(schema_compare(&sa, &sb, "who", "entry", why, &more) == SCHEMA_E_SHAPE);
}

/* Two int fields used to have the same type. A link must still land on a
 * field of its target type after one of the two becomes an enum. */
static void int_tag_links(void) {
    struct w old = { 0 }, later = { 0 };
    for (int version = 0; version < 2; version++) {
        struct w* w = version ? &later : &old;
        rec(w, 3);
        nm(w, "number");
        k(w, SCHEMA_INT);
        nm(w, "tag");
        if (version) {
            k(w, SCHEMA_ENUM_U32);
            u16(w, 1);
            nm(w, "Only");
            u32(w, 0);
        } else
            k(w, SCHEMA_INT);
        nm(w, "pointer");
        k(w, SCHEMA_LINK);
        k(w, SCHEMA_INT);
    }
    parse_ok(&sa, &old);
    parse_ok(&sb, &later);
    char     why[SCHEMA_WHY_MAX];
    uint32_t more;
    CHECK(schema_compare(&sa, &sb, "r", "entry", why, &more) == 0);
    struct {
        int64_t number, tag;
        int32_t pointer;
    } value = { 2, 0, -16 };
    struct {
        int64_t  number;
        uint32_t tag;
        int32_t  pointer;
    } out = { 0 };
    CHECK(conv(&sa, (uint8_t*)&value, &sb, (uint8_t*)&out, "r", why) == 0);
    CHECK(out.number == 2 && out.tag == 0 && out.pointer == -12);
    value.pointer = -8;
    CHECK(conv(&sa, (uint8_t*)&value, &sb, (uint8_t*)&out, "r", why) == SCHEMA_E_UNKNOWN);
    CHECK(strstr(why, "r.pointer links to a value of a different type"));
}

/* Only live elements of a buffer need a tag. A refused object identifies
 * the element and field before the writer opens. */
static void int_tag_buffer(void) {
    struct w old = { 0 }, later = { 0 };
    for (int version = 0; version < 2; version++) {
        struct w* w = version ? &later : &old;
        k(w, SCHEMA_BUF);
        rec(w, 1);
        nm(w, "who");
        if (version) {
            k(w, SCHEMA_ENUM_U32);
            u16(w, 1);
            nm(w, "Agent");
            u32(w, 2);
        } else {
            k(w, SCHEMA_INT);
        }
    }
    parse_ok(&sa, &old);
    parse_ok(&sb, &later);
    int64_t            messages[] = { 1, 2, 1 }; /* length, then authors */
    char               why[SCHEMA_WHY_MAX];
    struct schema_conv r;
    uint32_t           more;
    CHECK(schema_compare(&sa, &sb, "data.messages", "object", why, &more) == 0);
    CHECK(
        schema_convert(
            &sa,
            (uint8_t*)messages,
            sizeof messages,
            &sb,
            NULL,
            sizeof messages,
            0,
            "data.messages",
            why,
            &r)
            == 0
        && r.elements == 1);
    messages[0] = 2;
    CHECK(
        schema_convert(
            &sa,
            (uint8_t*)messages,
            sizeof messages,
            &sb,
            NULL,
            sizeof messages,
            0,
            "data.messages",
            why,
            &r)
        == SCHEMA_E_UNKNOWN);
    CHECK(strcmp(why, "data.messages[1].who holds 1, not a declared enum#u32 tag") == 0);
    char key[SCHEMA_WHY_MAX];
    memset(key, 'k', sizeof key - 1);
    key[sizeof key - 1] = 0;
    CHECK(
        schema_convert(
            &sa, (uint8_t*)messages, sizeof messages, &sb, NULL, sizeof messages, 0, key, why, &r)
        == SCHEMA_E_UNKNOWN);
    CHECK(strncmp(why, "...", 3) == 0);
    CHECK(strstr(why, "[1].who holds 1, not a declared enum#u32 tag"));
}

/* Map only through the live end, even when the allocation was once much
 * larger. A tail header may straddle the first mapping. */
static void snapshot_prefix(void) {
    struct w form = { 0 };
    rec(&form, 2);
    nm(&form, "id");
    k(&form, SCHEMA_INT);
    nm(&form, "tail");
    k(&form, SCHEMA_OPT);
    k(&form, SCHEMA_BUF);
    k(&form, SCHEMA_INT);
    parse_ok(&sa, &form);
    int64_t  words[] = { 42, 1, 2, 10, 20 };
    uint8_t* v = (uint8_t*)words;
    CHECK(schema_value_prefix(&sa, v, 8, 0) == 9);
    CHECK(schema_value_prefix(&sa, v, 16, 0) == 24);
    CHECK(schema_value_prefix(&sa, v, 24, 0) == 40);
    CHECK(schema_value_prefix(&sa, v, sizeof words, 1) == 40);
    words[1] = 0;
    CHECK(schema_value_prefix(&sa, v, sizeof words, 0) == 9);
    CHECK(schema_value_prefix(&sa, v, sizeof words, 1) == 40);
}

/* The older element has no id field. Updating its scalar preserves the
 * retained id. Trimming the element or clearing its option must refuse. */
static void kept_owners(void) {
    for (int option = 0; option <= 1; option++) {
        struct w forms[2] = { 0 };
        for (int later = 0; later <= 1; later++) {
            struct w* w = &forms[later];
            if (option)
                k(w, SCHEMA_OPT);
            else
                bufn(w, 1);
            rec(w, 1 + later);
            nm(w, "n");
            k(w, SCHEMA_INT);
            if (later) {
                nm(w, "c");
                k(w, SCHEMA_OBJ);
                k(w, SCHEMA_INT);
            }
        }
        parse_ok(&sa, &forms[0]);
        parse_ok(&sb, &forms[1]);
        uint64_t prior[] = { 1, 10, 23, 90 };
        uint64_t edit[] = { 1, 11 };
        char     why[SCHEMA_WHY_MAX];
        CHECK(
            schema_convert(
                &sa,
                (uint8_t*)edit,
                sizeof edit,
                &sb,
                (uint8_t*)prior,
                sizeof prior,
                SCHEMA_KEEP_OWNERS,
                "doc",
                why,
                NULL)
            == 0);
        CHECK(prior[1] == 11 && prior[2] == 23 && prior[3] == 90);
        edit[0] = 0;
        CHECK(
            schema_convert(
                &sa,
                (uint8_t*)edit,
                sizeof edit,
                &sb,
                (uint8_t*)prior,
                sizeof prior,
                SCHEMA_KEEP_OWNERS,
                "doc",
                why,
                NULL)
            == SCHEMA_E_OWNER);
        CHECK(prior[0] == 1 && prior[2] == 23 && prior[3] == 90);
    }
}

/* Five i32s occupy 20 bytes. The second header's offset is relative to
 * that header. An extended element can move an inline slice out of line. */
static void slice_values(void) {
    struct w w = { 0 };
    rec(&w, 2);
    nm(&w, "name");
    k(&w, SCHEMA_SLICE);
    k(&w, SCHEMA_BYTE);
    nm(&w, "scores");
    k(&w, SCHEMA_SLICE);
    k(&w, SCHEMA_I32);
    parse_ok(&sa, &w);
    const uint64_t kept = UINT64_C(0x4000000000000000);
    uint64_t       record[13] = { 32, kept | 17, 40, kept | 5 };
    uint8_t*       v = (uint8_t*)record;
    CHECK(schema_check(&sa, v, 76) == 0);
    CHECK(schema_check(&sa, v, 75) == SCHEMA_E_VALUE);
    CHECK(schema_check(&sa, v, 77) == SCHEMA_E_VALUE);
    uint64_t live;
    CHECK(schema_check_holder(&sa, v, 76, 32, NULL, 0, &live) == 0 && live == 37);
    record[2] = 56;
    CHECK(schema_check_holder(&sa, v, 76, 32, NULL, 0, &live) == SCHEMA_E_VALUE);
    record[2] = UINT64_MAX;
    CHECK(schema_check(&sa, v, 76) == SCHEMA_E_VALUE);
    record[2] = 40;
    record[3] = kept | UINT64_C(0x00ffffffffffffff);
    CHECK(schema_check_holder(&sa, v, 76, 32, NULL, 0, &live) == SCHEMA_E_VALUE);
    record[3] = kept | 5;
    v[49] = 1;
    CHECK(schema_check(&sa, v, 76) == SCHEMA_E_VALUE);
    v[49] = 0;

    /* Two extents traversed in reverse allocation order. An overlapping
     * long slice is invalid even with enough dead space for both lengths. */
    uint8_t marks[2];
    record[0] = 56;
    record[2] = 16;
    CHECK(schema_check_holder(&sa, v, 96, 32, NULL, 0, &live) == SCHEMA_E_ORDER);
    CHECK(schema_check_holder(&sa, v, 96, 32, marks, sizeof marks, &live) == 0 && live == 37);
    record[0] = 32;
    CHECK(schema_check_holder(&sa, v, 96, 32, marks, sizeof marks, &live) == SCHEMA_E_VALUE);
    record[2] = 24;
    CHECK(schema_check_holder(&sa, v, 96, 32, marks, sizeof marks, &live) == SCHEMA_E_VALUE);

    struct w old = { 0 }, newer = { 0 };
    for (unsigned i = 0; i < 2; i++) {
        struct w* f = i ? &newer : &old;
        k(f, SCHEMA_SLICE);
        rec(f, i + 1);
        nm(f, "value");
        k(f, SCHEMA_BYTE);
        if (i) {
            nm(f, "flag");
            k(f, SCHEMA_BOOL);
        }
    }
    parse_ok(&sa, &old);
    parse_ok(&sb, &newer);
    uint8_t edit[16] = { 1, 2, 3, 4, 5, 6, 7, 8, 9 };
    edit[15] = 9;
    uint8_t prior[64] = { 0 };
    uint8_t scratch[16] = { 0 };
    char    why[SCHEMA_WHY_MAX];
    prior[0] = 99;
    prior[1] = 1;
    prior[15] = 1;
    memcpy(scratch, prior, 16);
    CHECK(schema_overlay_size(&sa, edit, 16, &sb, scratch, "items", why) == 34);
    struct schema_conv m;
    CHECK(
        schema_convert_tail(
            &sa, edit, 16, &sb, prior, sizeof prior, 16, SCHEMA_KEEP_OWNERS, "items", why, &m)
        == 0);
    CHECK(m.end == 34 && schema_check(&sb, prior, 34) == 0);
    CHECK(prior[16] == 1 && prior[17] == 1 && prior[32] == 9 && prior[33] == 0);
    prior[33] = 2;
    CHECK(schema_check(&sb, prior, 34) == SCHEMA_E_VALUE);
}

int main(void) {
    slice_values();
    kept_owners();
    snapshot_prefix();
    int_tags();
    int_tag_links();
    int_tag_buffer();
    tagged();
    tagged_fields();
    tagged_zero_payload();
    layouts();
    users();
    moved();
    variants();
    links();
    many();
    mutual();
    wide();
    objects();
    cut();
    differences();
    hostile();
    if (failed) {
        return 1;
    }
    printf("schema_test: ok\n");
    return 0;
}
