/* lang/test/num_test.c: lang/num.c against the host's C library, built with
 * the host clang under ASan and UBSan and run by the Makefile on every
 * build. num_parse and num_parse32 must match strtod and strtof bit for
 * bit. num_g17 must match snprintf for "%.17g" and num_fmod must match
 * fmod, NaNs included.
 *
 * The texts read are in the literal syntax lang reads (lang/lex.c),
 * digits, a point and digits, so a text of printf's with an exponent is
 * written out in full first. They are: the edge cases; every random
 * double's "%.17g", "%.20g" and "%.40g"; random strings of 1 to 40 digits
 * at random powers of ten from below the subnormals to above the largest
 * double; and the exact point halfway between random neighbours, at it,
 * a digit above and below it, and the same past the 800 digits a read
 * keeps. The values written are the edge cases, random bit patterns,
 * random decimals and values whose 18th digit is a 5 with nothing after.
 * The fmod pairs are random bit patterns, which are mostly far apart, and
 * pairs whose exponents are near, subnormals and the special values. A
 * failure prints the input and both results; the run exits 1 after them. */
#include <float.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "lang/num.h"

/* The counts keep a run under a second under the sanitizers, most of it
 * the host's printf and strtod. */
#define RANDOM_DOUBLES 100000u
#define RANDOM_TEXTS   100000u
#define HALFWAYS       1000u
#define FMOD_PAIRS     200000u
#define FAILURES_SHOWN 20u

/* A literal's text: "0." and 323 zeros before the 40 digits of the
 * smallest "%.40g", or the 309 digits of the largest double; a halfway
 * point's 1,100 fraction digits and a tail of 900 more. */
#define TEXT_MAX 4096u

static uint32_t failures;

static uint64_t bits_of(double v) {
    uint64_t b;
    memcpy(&b, &v, sizeof b);
    return b;
}

static double of_bits(uint64_t b) {
    double v;
    memcpy(&v, &b, sizeof v);
    return v;
}

/* xorshift64*, from a fixed seed: every run tests the same inputs. */
static uint64_t rng = 0x9e3779b97f4a7c15ull;

static uint64_t rnd(void) {
    rng ^= rng >> 12;
    rng ^= rng << 25;
    rng ^= rng >> 27;
    return rng * 0x2545f4914f6cdd1dull;
}

static void fail(void) {
    failures++;
}

static int shown(void) {
    return failures < FAILURES_SHOWN;
}

/* ---- the three checks ------------------------------------------------- */

static void check_parse(const char* text) {
    float want32 = strtof(text, NULL);
    float got32 = num_parse32(text, (uint32_t)strlen(text));
    if (memcmp(&got32, &want32, sizeof got32) != 0) {
        if (shown())
            printf("num_parse32(\"%s\") = %a, strtof %a\n", text, got32, want32);
        fail();
    }
    double want = strtod(text, NULL);
    double got = num_parse(text, (uint32_t)strlen(text));
    if (bits_of(got) != bits_of(want)) {
        if (shown()) {
            printf("num_parse(\"%s\") = %a, strtod %a\n", text, got, want);
        }
        fail();
    }
}

static void check_g17(double v) {
    char     want[64];
    char     got[NUM_G17_MAX];
    uint32_t len = num_g17(v, got);
    snprintf(want, sizeof want, "%.17g", v);
    if (strcmp(got, want) != 0 || len != strlen(got)) {
        if (shown()) {
            printf("num_g17(%a) = \"%s\" (%u), snprintf \"%s\"\n", v, got, len, want);
        }
        fail();
    }
}

/* The text means v again, and one digit fewer does not. */
static void check_shortest(double v, int single) {
    char     got[NUM_G17_MAX], less[64];
    uint32_t len = num_shortest(v, single, got);
    if (single)
        v = (float)v;
    double back = single ? (double)strtof(got, NULL) : strtod(got, NULL);
    int    digits = 0;
    for (uint32_t i = 0; i < len && got[i] != 'e'; i++)
        digits += got[i] >= '0' && got[i] <= '9' && (digits || got[i] != '0');
    int end = (int)strcspn(got, "e");
    if (!memchr(got, '.', (size_t)end)) /* zeros that only place the point */
        while (digits > 1 && got[--end] == '0')
            digits--;
    snprintf(less, sizeof less, "%.*e", digits - 2, v);
    double coarse = single ? (double)strtof(less, NULL) : strtod(less, NULL);
    if (len != strlen(got) || bits_of(back) != bits_of(v)
        || (digits > 1 && bits_of(coarse) == bits_of(v)))
    {
        if (shown()) {
            printf("num_shortest(%a, %d) = \"%s\"\n", v, single, got);
        }
        fail();
    }
}

static void check_fmod(double x, double y) {
    double want = fmod(x, y);
    double got = num_fmod(x, y);
    if (bits_of(got) != bits_of(want)) {
        if (shown()) {
            printf(
                "num_fmod(%a, %a) = %a (%016llx), fmod %a (%016llx)\n",
                x,
                y,
                got,
                (unsigned long long)bits_of(got),
                want,
                (unsigned long long)bits_of(want));
        }
        fail();
    }
}

/* ---- texts in the literal syntax ---------------------------------------- */

/* The digits of a printf text, "-1.25e-05", "inf" not being one, as lang's
 * literal of its magnitude: "0.0000125". */
static void to_literal(const char* in, char* out) {
    char     digits[TEXT_MAX];
    uint32_t nd = 0;
    int32_t  point = -1;
    int32_t  x = 0;
    uint32_t i = in[0] == '-' ? 1 : 0;
    for (; in[i] != 0 && in[i] != 'e'; i++) {
        if (in[i] == '.') {
            point = (int32_t)nd;
        } else {
            digits[nd++] = in[i];
        }
    }
    if (in[i] == 'e') {
        x = atoi(in + i + 1);
    }
    int32_t  at = (point < 0 ? (int32_t)nd : point) + x; /* the point's place in the digits */
    uint32_t len = 0;
    if (at <= 0) {
        out[len++] = '0';
        out[len++] = '.';
        for (int32_t k = 0; k < -at; k++) {
            out[len++] = '0';
        }
        memcpy(out + len, digits, nd);
        len += nd;
    } else if (at >= (int32_t)nd) {
        memcpy(out + len, digits, nd);
        len += nd;
        for (int32_t k = (int32_t)nd; k < at; k++) {
            out[len++] = '0';
        }
        out[len++] = '.';
        out[len++] = '0';
    } else {
        memcpy(out + len, digits, (size_t)at);
        len += (uint32_t)at;
        out[len++] = '.';
        memcpy(out + len, digits + at, nd - (uint32_t)at);
        len += nd - (uint32_t)at;
    }
    out[len] = 0;
}

static void check_printed(double v, const char* format) {
    char printed[TEXT_MAX];
    char literal[TEXT_MAX];
    snprintf(printed, sizeof printed, format, v);
    to_literal(printed, literal);
    check_parse(literal);
}

/* ---- exact decimals, for halfway points ------------------------------- */

/* A number with 320 integer digits and 1,101 fraction digits, one digit a
 * byte: every double's exact value and the point halfway between two. */
#define DEC_INT  320u
#define DEC_FRAC 1101u
#define DEC_W    (DEC_INT + DEC_FRAC)

struct dec {
    uint8_t d[DEC_W];
};

/* v's exact value, which "%.1100f" prints: a double has at most 1,074
 * fraction digits. */
static void dec_of(double v, struct dec* out) {
    static char text[DEC_INT + DEC_FRAC + 8];
    snprintf(text, sizeof text, "%.1100f", v);
    const char* point = strchr(text, '.');
    uint32_t    whole = (uint32_t)(point - text);
    memset(out, 0, sizeof *out);
    for (uint32_t i = 0; i < whole; i++) {
        out->d[DEC_INT - whole + i] = (uint8_t)(text[i] - '0');
    }
    for (uint32_t i = 0; i < 1100; i++) {
        out->d[DEC_INT + i] = (uint8_t)(point[1 + i] - '0');
    }
}

static void dec_add(struct dec* a, const struct dec* b) {
    uint32_t carry = 0;
    for (uint32_t i = DEC_W; i-- > 0;) {
        uint32_t s = a->d[i] + b->d[i] + carry;
        a->d[i] = (uint8_t)(s % 10);
        carry = s / 10;
    }
}

static void dec_half(struct dec* a) {
    uint32_t r = 0;
    for (uint32_t i = 0; i < DEC_W; i++) {
        uint32_t cur = r * 10 + a->d[i];
        a->d[i] = (uint8_t)(cur / 2);
        r = cur % 2;
    }
}

/* One unit of the last fraction digit fewer; a is not zero. */
static void dec_down(struct dec* a) {
    for (uint32_t i = DEC_W; i-- > 0;) {
        if (a->d[i] != 0) {
            a->d[i]--;
            return;
        }
        a->d[i] = 9;
    }
}

/* a as a literal, without its leading and trailing zeros, then tail. */
static void dec_text(const struct dec* a, const char* tail, char* out) {
    uint32_t first = 0;
    uint32_t last = DEC_W - 1;
    uint32_t len = 0;
    while (first < DEC_INT - 1 && a->d[first] == 0) {
        first++;
    }
    while (last > DEC_INT && a->d[last] == 0) {
        last--;
    }
    for (uint32_t i = first; i <= last; i++) {
        if (i == DEC_INT) {
            out[len++] = '.';
        }
        out[len++] = (char)('0' + a->d[i]);
    }
    strcpy(out + len, tail);
}

/* The texts at, above and below the point halfway between a and b, near
 * and past the digits a read keeps. */
static void check_halfway(const struct dec* a, const struct dec* b) {
    static struct dec h;
    static struct dec below;
    static char       text[TEXT_MAX];
    static char       far[1000];
    h = *a;
    dec_add(&h, b);
    dec_half(&h);
    below = h;
    dec_down(&below);
    memset(far, '0', 900);
    far[900] = 0;
    dec_text(&h, "", text);
    check_parse(text);
    dec_text(&h, "1", text);
    check_parse(text);
    dec_text(&below, "9", text);
    check_parse(text);
    dec_text(&h, far, text);
    check_parse(text);
    far[900] = '1';
    far[901] = 0;
    dec_text(&h, far, text);
    check_parse(text);
    memset(far, '9', 901);
    dec_text(&below, far, text);
    check_parse(text);
}

static void halfways(void) {
    static struct dec a;
    static struct dec b;
    /* Ties and their immediate decimal neighbours in binary32. */
    dec_of(0.0, &a);
    dec_of(0x1p-149, &b);
    check_halfway(&a, &b);
    dec_of(1, &a);
    dec_of(1 + 0x1p-23, &b);
    check_halfway(&a, &b);
    dec_of(FLT_MAX, &a);
    dec_of(0x1p128, &b);
    check_halfway(&a, &b);
    /* Zero and the smallest subnormal; the largest double and 2^1024. */
    dec_of(0.0, &a);
    dec_of(of_bits(1), &b);
    check_halfway(&a, &b);
    dec_of(DBL_MAX, &a);
    dec_of(ldexp(1.0, 1023), &b);
    dec_add(&b, &b);
    check_halfway(&a, &b);
    for (uint32_t i = 0; i < HALFWAYS; i++) {
        uint64_t r = rnd();
        /* A third subnormal or near the smallest normal, the rest anywhere. */
        uint64_t bits = i % 3 == 0 ? r % (1ull << 53) : r & 0x7fefffffffffffffull;
        bits = bits < 0x7fefffffffffffffull ? bits : bits - 1; /* a finite neighbour */
        dec_of(of_bits(bits), &a);
        dec_of(of_bits(bits + 1), &b);
        check_halfway(&a, &b);
    }
}

/* ---- the cases ------------------------------------------------------------ */

/* In printf's syntax, written out as literals by to_literal. */
static const char* const edge_texts[] = {
    "0.0",
    "0000.0000",
    "1",
    "0.1",
    "0.5",
    "00012.50000",
    "9007199254740992",
    "9007199254740993",
    "9007199254740995",
    "1e23",
    "8.98846567431158e307",
    "1.7976931348623157e308",
    "1.7976931348623158e308",
    "1.7976931348623159e308",
    "2.2250738585072011e-308",
    "2.2250738585072014e-308",
    "2.2250738585072009e-308",
    "4.9406564584124654e-324",
    "2.4703282292062327e-324",
    "2.4703282292062328e-324",
    "0.30000000000000004",
    "123456789012345678901234567890.123456789012345678901234567890",
    "1.00000000000000011102230246251565404236316680908203125",
    "1.00000000000000011102230246251565404236316680908203124",
    "1.00000000000000011102230246251565404236316680908203126",
    "1.00000000000000033306690738754696212708950042724609375",
};

static void edges(void) {
    static char text[TEXT_MAX];
    for (uint32_t i = 0; i < sizeof edge_texts / sizeof edge_texts[0]; i++) {
        to_literal(edge_texts[i], text);
        check_parse(text);
    }
    /* Near and far above the largest double and below half the smallest
     * subnormal; 2,009 digits, 4,000 and 2,000 that are a 1 at the end. */
    const uint32_t lengths[] = { 308, 309, 310, 400, 1000 };
    for (uint32_t k = 0; k < 5; k++) {
        uint32_t n = lengths[k];
        memset(text, '9', n);
        strcpy(text + n, ".0");
        check_parse(text);
        text[0] = '1';
        memset(text + 1, '0', n - 1);
        check_parse(text);
        strcpy(text, "0.");
        memset(text + 2, '0', n + 15);
        strcpy(text + 2 + n + 15, "2470328229206232720882");
        check_parse(text);
    }
    memset(text, '7', 2000);
    text[2000] = '.';
    memset(text + 2001, '3', 1999);
    text[4000] = 0;
    check_parse(text + 1990);
    check_parse(text);
    memset(text, '0', 2000);
    text[1] = '.';
    strcpy(text + 2000, "1");
    check_parse(text);
    /* The most digits a read keeps at the smallest and the largest powers
     * of ten it computes, where its dividend and its quotient are largest. */
    strcpy(text, "0.");
    memset(text + 2, '0', 323);
    text[325] = '2';
    memset(text + 326, '9', 1000);
    text[1326] = 0;
    check_parse(text);
    memset(text, '1', 309);
    text[309] = '.';
    memset(text + 310, '3', 1000);
    text[1310] = 0;
    check_parse(text);

    const double values[] = {
        0.0,
        -0.0,
        1.0,
        -1.0,
        0.1,
        0.5,
        1e23,
        8.98846567431158e307,
        9007199254740993.0,
        DBL_MAX,
        -DBL_MAX,
        DBL_MIN,
        DBL_TRUE_MIN,
        of_bits(0x000fffffffffffffull),
        1e16,
        1e17,
        99999999999999999.0,
        1e-4,
        1e-5,
        nextafter(1e-4, 0.0),
        nextafter(1e17, 0.0),
        1.0 + 1.0 / 131072.0,
        0.30000000000000004,
        HUGE_VAL,
        -HUGE_VAL,
        NAN,
        -NAN,
        of_bits(0x7ff0000000000001ull),
        of_bits(0xfff0000000000005ull),
        of_bits(0xfff8000000000123ull),
    };
    for (uint32_t i = 0; i < sizeof values / sizeof values[0]; i++) {
        check_g17(values[i]);
        if (isfinite(values[i])) {
            check_shortest(values[i], 0);
            check_printed(values[i], "%.17g");
        }
    }
    for (uint32_t i = 0; i < sizeof values / sizeof values[0]; i++) {
        for (uint32_t j = 0; j < sizeof values / sizeof values[0]; j++) {
            check_fmod(values[i], values[j]);
        }
    }
}

/* Values whose 18th significant digit is a 5 with nothing after: w + o/2^s
 * with o odd, s fraction digits ending in 5 and w the other 18 - s. */
static void ties(void) {
    for (uint32_t s = 2; s <= 17; s++) {
        double lo = pow(10.0, 17.0 - s);
        double hi = fmin(10.0 * lo, ldexp(1.0, 53 - (int)s));
        for (uint32_t k = 0; k < 2000; k++) {
            double   w = floor(lo + (hi - lo) * (double)(rnd() >> 11) / ldexp(1.0, 53));
            uint64_t o = (rnd() % (1ull << s)) | 1;
            double   v = w + ldexp((double)o, -(int)s);
            check_g17(v);
            check_g17(-v);
        }
    }
}

static void random_doubles(void) {
    for (uint32_t i = 0; i < RANDOM_DOUBLES; i++) {
        uint64_t r = rnd();
        double   v;
        switch (i % 4) {
            case 0:
            case 1: v = of_bits(r); break;
            case 2:
                v = (double)(r % 100000000000000000ull) / pow(10.0, (double)(rnd() % 40));
                break;
            default: v = ldexp((double)(r >> 11), (int)(rnd() % 200) - 100); break;
        }
        check_g17(v);
        if (isfinite(v)) {
            check_shortest(v, 0);
            if (isfinite((float)v))
                check_shortest(v, 1);
            check_printed(v, "%.17g");
            check_printed(v, "%.20g");
            check_printed(v, "%.40g");
        }
    }
}

/* Strings of 1 to 40 digits, the first maybe a zero, with the point put to
 * make powers of ten from 10^-345 to 10^330. */
static void random_texts(void) {
    static char printed[TEXT_MAX];
    static char literal[TEXT_MAX];
    for (uint32_t i = 0; i < RANDOM_TEXTS; i++) {
        uint32_t n = 1 + (uint32_t)(rnd() % 40);
        int32_t  x = i % 2 == 0 ? (int32_t)(rnd() % 676) - 345 : (int32_t)(rnd() % 61) - 30;
        uint32_t len = 0;
        printed[len++] = (char)('0' + rnd() % 10);
        printed[len++] = '.';
        for (uint32_t k = 1; k < n; k++) {
            printed[len++] = (char)('0' + rnd() % 10);
        }
        snprintf(printed + len, sizeof printed - len, "e%d", x);
        to_literal(printed, literal);
        check_parse(literal);
    }
}

static double random_fmod_operand(uint64_t r, int32_t exp) {
    uint64_t field = (uint64_t)(exp < 0 ? 0 : exp > 2046 ? 2046 : exp);
    return of_bits((r & 0x800fffffffffffffull) | field << 52);
}

static void random_fmods(void) {
    for (uint32_t i = 0; i < FMOD_PAIRS; i++) {
        uint64_t a = rnd();
        uint64_t b = rnd();
        switch (i % 4) {
            case 0: check_fmod(of_bits(a), of_bits(b)); break;
            case 1: {
                /* Exponents at most 60 apart, either way. */
                int32_t ex = (int32_t)(rnd() % 2047);
                int32_t ey = ex + (int32_t)(rnd() % 121) - 60;
                check_fmod(random_fmod_operand(a, ex), random_fmod_operand(b, ey));
                break;
            }
            case 2: {
                /* Subnormals, and normals near them. */
                int32_t ex = (int32_t)(rnd() % 60);
                int32_t ey = (int32_t)(rnd() % 4);
                check_fmod(random_fmod_operand(a, ex), random_fmod_operand(b, ey));
                break;
            }
            default:
                check_fmod((double)(int64_t)(a % 2001) - 1000.0, (double)(int64_t)(b % 41) - 20.0);
                break;
        }
    }
}

int main(void) {
    edges();
    ties();
    halfways();
    random_doubles();
    random_texts();
    random_fmods();
    if (failures != 0) {
        printf("num_test: %u failures\n", failures);
        return 1;
    }
    return 0;
}
