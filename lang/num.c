/* lang/num.c: a decimal text to binary32 or binary64, a double to the text
 * "%.17g" writes, and fmod, in exact integer arithmetic on fixed arrays
 * (lang/num.h). A read is the text's digits as a big integer D and a power
 * of ten: D * 5^E shifted by E bits, or D shifted left over 5^-E with the
 * remainder kept as one bit. A write is the double's exact decimal digits,
 * of the integer m * 2^e, or of the fraction m / 2^-e multiplied out by ten
 * nine digits at a time. Either way the result is rounded once, half to
 * even, from a round bit or digit and whether anything after it is not
 * zero. Nothing is allocated; every loop has the bound its comment gives. */
#include <string.h>
#include "lang/num.h"

#define SIGN     0x8000000000000000ull
#define EXP_ALL  0x7ff0000000000000ull /* infinity; a NaN is above it */
#define QUIET    0x0008000000000000ull /* the bit that makes a NaN quiet */
#define NAN_BITS 0x7ff8000000000000ull /* the quiet NaN with no payload */
#define HIDDEN   (1ull << 52)          /* the significand's implicit bit */

static uint64_t to_bits(double v) {
    uint64_t b;
    memcpy(&b, &v, sizeof b);
    return b;
}

static double from_bits(uint64_t b) {
    double v;
    memcpy(&v, &b, sizeof v);
    return v;
}

/* ---- big integers ------------------------------------------------------ */

/* The significant digits a read keeps. A rounding boundary of a double, the
 * point halfway between two neighbours or between the largest and 2^1024,
 * is an odd multiple of a power of two in [2^-1075, 2^970] and has at most
 * 768 significant digits. A text that agrees with the true value in its
 * first 800 and says only whether a digit after them is not zero lies
 * strictly on the same side of every boundary, so it rounds the same. */
#define NUM_DIGITS 800u

/* The limbs of the largest big integer, a read's dividend: NUM_DIGITS + 1
 * digits (2,661 bits), or 5^1124 shifted left 56 bits (2,666), is 84 limbs,
 * and the division's normalization shifts it into one more. */
#define NUM_LIMBS 88u

/* 5^13, the largest power of five in a limb, and the powers of ten that are
 * in one. */
#define POW5_13 1220703125u
#define TEN9    1000000000u

static const uint32_t pow10_limb[10] = {
    1u, 10u, 100u, 1000u, 10000u, 100000u, 1000000u, 10000000u, 100000000u, TEN9,
};

struct big {
    uint32_t n;            /* limbs in use: the top one is not zero; zero has none */
    uint32_t d[NUM_LIMBS]; /* least significant first */
};

/* A limb count past NUM_LIMBS is a bug in the bounds above, not a text the
 * compiler was given: stop. */
static void big_fits(uint32_t n) {
    if (n > NUM_LIMBS) {
        __builtin_trap();
    }
}

static void big_trim(struct big* b) {
    /* Bound: b->n limbs. */
    while (b->n > 0 && b->d[b->n - 1] == 0) {
        b->n--;
    }
}

static void big_set(struct big* b, uint64_t v) {
    b->d[0] = (uint32_t)v;
    b->d[1] = (uint32_t)(v >> 32);
    b->n = 2;
    big_trim(b);
}

/* b = b * f + add. */
static void big_muladd(struct big* b, uint32_t f, uint32_t add) {
    uint64_t carry = add;
    for (uint32_t i = 0; i < b->n; i++) {
        uint64_t p = (uint64_t)b->d[i] * f + carry; /* at most 2^64 - 2^32 */
        b->d[i] = (uint32_t)p;
        carry = p >> 32;
    }
    if (carry != 0) {
        big_fits(b->n + 1);
        b->d[b->n++] = (uint32_t)carry;
    }
}

/* b = b * 5^q. Bound: q / 13 + 1 multiplications. */
static void big_mul_pow5(struct big* b, uint32_t q) {
    for (; q >= 13; q -= 13) {
        big_muladd(b, POW5_13, 0);
    }
    uint32_t f = 1;
    for (uint32_t i = 0; i < q; i++) {
        f *= 5;
    }
    big_muladd(b, f, 0);
}

/* b = b * 2^k. */
static void big_shl(struct big* b, uint32_t k) {
    uint32_t limbs = k / 32;
    uint32_t bits = k % 32;
    uint32_t n = b->n;
    if (n == 0) {
        return;
    }
    big_fits(n + limbs + 1);
    /* From the top down, so that no limb is read after it is written. */
    if (bits == 0) {
        for (uint32_t i = n; i-- > 0;) {
            b->d[i + limbs] = b->d[i];
        }
    } else {
        b->d[n + limbs] = b->d[n - 1] >> (32 - bits);
        for (uint32_t i = n - 1; i > 0; i--) {
            b->d[i + limbs] = b->d[i] << bits | b->d[i - 1] >> (32 - bits);
        }
        b->d[limbs] = b->d[0] << bits;
    }
    for (uint32_t i = 0; i < limbs; i++) {
        b->d[i] = 0;
    }
    b->n = n + limbs + (bits != 0);
    big_trim(b);
}

/* The number of bits of b: the index of its top bit plus one. */
static uint32_t big_bitlen(const struct big* b) {
    if (b->n == 0) {
        return 0;
    }
    return 32 * b->n - (uint32_t)__builtin_clz(b->d[b->n - 1]);
}

static int big_bit(const struct big* b, uint32_t i) {
    return i / 32 < b->n && (b->d[i / 32] >> (i % 32) & 1) != 0;
}

/* Whether a bit of b below bit i is set. */
static int big_any_below(const struct big* b, uint32_t i) {
    uint32_t limb = i / 32;
    for (uint32_t k = 0; k < limb && k < b->n; k++) {
        if (b->d[k] != 0) {
            return 1;
        }
    }
    return limb < b->n && i % 32 != 0 && (b->d[limb] & ((1u << (i % 32)) - 1)) != 0;
}

/* Bits lo to lo + 63 of b as a number; bits past its top are zero. Three
 * limbs hold 64 bits at any offset in the first. */
static uint64_t big_bits_at(const struct big* b, uint32_t lo) {
    uint64_t v = 0;
    uint32_t first = lo / 32;
    int32_t  off = (int32_t)(lo % 32);
    for (uint32_t k = 0; k < 3; k++) {
        uint64_t limb = first + k < b->n ? b->d[first + k] : 0;
        int32_t  at = 32 * (int32_t)k - off; /* where the limb's bit 0 lands */
        if (at < 0) {
            v |= limb >> -at;
        } else if (at < 64) {
            v |= limb << at;
        }
    }
    return v;
}

/* b = b / f, a limb; the remainder. */
static uint32_t big_divsmall(struct big* b, uint32_t f) {
    uint64_t r = 0;
    for (uint32_t i = b->n; i-- > 0;) {
        uint64_t cur = r << 32 | b->d[i];
        b->d[i] = (uint32_t)(cur / f);
        r = cur % f;
    }
    big_trim(b);
    return (uint32_t)r;
}

/* q = u / v and whether the remainder is not zero, by Knuth's algorithm D
 * (The Art of Computer Programming, vol. 2, 4.3.1) on 32-bit digits: each
 * digit of the quotient estimated from the top two of the remainder and
 * the top one of the divisor, shifted so that its top bit is set, and
 * corrected at most twice, then once more if the product overshoots. u is
 * at least v, and v has two limbs or more. */
static int big_div_long(const struct big* u, const struct big* v, struct big* q) {
    uint32_t n = v->n;
    uint32_t m = u->n - n;
    uint32_t s = (uint32_t)__builtin_clz(v->d[n - 1]);
    uint32_t vn[NUM_LIMBS];
    uint32_t un[NUM_LIMBS + 1];
    for (uint32_t i = n - 1; i > 0; i--) {
        vn[i] = s == 0 ? v->d[i] : v->d[i] << s | v->d[i - 1] >> (32 - s);
    }
    vn[0] = v->d[0] << s;
    un[u->n] = s == 0 ? 0 : u->d[u->n - 1] >> (32 - s);
    for (uint32_t i = u->n - 1; i > 0; i--) {
        un[i] = s == 0 ? u->d[i] : u->d[i] << s | u->d[i - 1] >> (32 - s);
    }
    un[0] = u->d[0] << s;
    for (uint32_t j = m + 1; j-- > 0;) {
        uint64_t top = (uint64_t)un[j + n] << 32 | un[j + n - 1];
        uint64_t qhat = top / vn[n - 1];
        uint64_t rhat = top % vn[n - 1];
        /* Knuth's D3: qhat is at most two too large, and below 2^32 after. */
        for (uint32_t c = 0; c < 2 && rhat >> 32 == 0; c++) {
            if (qhat >> 32 == 0 && qhat * vn[n - 2] <= (rhat << 32 | un[j + n - 2])) {
                break;
            }
            qhat--;
            rhat += vn[n - 1];
        }
        uint64_t carry = 0;
        uint64_t borrow = 0;
        for (uint32_t i = 0; i < n; i++) {
            uint64_t p = qhat * vn[i] + carry;
            uint64_t t = (uint64_t)un[i + j] - (uint32_t)p - borrow;
            carry = p >> 32;
            un[i + j] = (uint32_t)t;
            borrow = t >> 63;
        }
        uint64_t t = (uint64_t)un[j + n] - carry - borrow;
        un[j + n] = (uint32_t)t;
        if (t >> 63 != 0) {
            /* D6: one too large, which is rare; add the divisor back. */
            qhat--;
            carry = 0;
            for (uint32_t i = 0; i < n; i++) {
                uint64_t sum = (uint64_t)un[i + j] + vn[i] + carry;
                un[i + j] = (uint32_t)sum;
                carry = sum >> 32;
            }
            un[j + n] += (uint32_t)carry;
        }
        q->d[j] = (uint32_t)qhat;
    }
    q->n = m + 1;
    big_trim(q);
    for (uint32_t i = 0; i < n; i++) {
        if (un[i] != 0) {
            return 1;
        }
    }
    return 0;
}

/* q = u / v and whether the remainder is not zero; v is not zero. */
static int big_div(struct big* u, const struct big* v, struct big* q) {
    if (u->n < v->n) {
        q->n = 0;
        return u->n != 0;
    }
    if (v->n == 1) {
        *q = *u;
        return big_divsmall(q, v->d[0]) != 0;
    }
    return big_div_long(u, v, q);
}

/* ---- reading ----------------------------------------------------------- */

/* Round b * 2^b2 once to the target format. A remainder or any
 * discarded nonzero digit sets sticky. Rounding through binary64 for
 * binary32 would lose this information near an exact halfway point. */
static uint64_t round_big(const struct big* b, int32_t b2, int sticky, int single) {
    int32_t fraction = single ? 23 : 52;
    int32_t min_bit = single ? -149 : -1074;
    int32_t top = (int32_t)big_bitlen(b) - 1 + b2;
    if (top > (single ? 127 : 1023))
        return single ? 0x7f800000u : EXP_ALL;
    int32_t  lsb = top - fraction < min_bit ? min_bit : top - fraction;
    int32_t  shift = lsb - b2;
    uint64_t m;
    int      half = 0;
    if (shift <= 0) {
        m = big_bits_at(b, 0) << -shift; /* every bit kept: 53 at most */
    } else {
        m = big_bits_at(b, (uint32_t)shift);
        half = big_bit(b, (uint32_t)shift - 1);
        sticky = sticky || big_any_below(b, (uint32_t)shift - 1);
    }
    if (half && (sticky || (m & 1) != 0)) {
        m++;
    }
    /* The biased exponent less one plus m's implicit bit is the
     * pattern. A carry can round a subnormal into the smallest normal,
     * or the largest finite number into infinity. */
    return ((uint64_t)(lsb - min_bit) << fraction) + m;
}

/* The value of the digits dig[0..kept) times 10^e10. dig[0] is not zero, the
 * value lies in [10^(x-1), 10^x) for x = kept + e10, and x is in -323..309,
 * so e10 is in -1124..308. */
static uint64_t digits_value(const uint8_t* dig, uint32_t kept, int32_t e10, int single) {
    struct big b;
    b.n = 0;
    /* Nine digits a limb: kept / 9 + 1 steps. */
    for (uint32_t i = 0; i < kept; i += 9) {
        uint32_t count = kept - i < 9 ? kept - i : 9;
        uint32_t chunk = 0;
        for (uint32_t k = 0; k < count; k++) {
            chunk = chunk * 10 + dig[i + k];
        }
        big_muladd(&b, pow10_limb[count], chunk);
    }
    if (e10 >= 0) {
        big_mul_pow5(&b, (uint32_t)e10); /* and the 2^e10 into the exponent */
        return round_big(&b, e10, 0, single);
    }
    /* D / 10^q is D * 2^k / 5^q * 2^(-k-q), with k making the quotient at
     * least 2^55: 53 bits, a round bit and more, the remainder a sticky bit. */
    struct big den;
    struct big q;
    big_set(&den, 1);
    big_mul_pow5(&den, (uint32_t)-e10);
    int32_t k = (int32_t)big_bitlen(&den) + 56 - (int32_t)big_bitlen(&b);
    k = k < 0 ? 0 : k;
    big_shl(&b, (uint32_t)k);
    int rest = big_div(&b, &den, &q);
    return round_big(&q, e10 - k, rest, single);
}

static uint64_t parse_bits(const char* s, uint32_t len, int single) {
    uint8_t  dig[NUM_DIGITS + 1];
    uint32_t kept = 0;
    int64_t  e10 = 0; /* the power of ten of the last digit kept */
    int      point = 0;
    int      beyond = 0; /* a digit not kept is not zero */
    for (uint32_t i = 0; i < len; i++) {
        char c = s[i];
        if (c == '.' && !point) {
            point = 1;
            continue;
        }
        if (c < '0' || c > '9') {
            break;
        }
        e10 -= point;
        if (kept == 0 && c == '0') {
            continue; /* a leading zero */
        }
        if (kept < NUM_DIGITS) {
            dig[kept++] = (uint8_t)(c - '0');
        } else {
            e10++;
            beyond = beyond || c != '0';
        }
    }
    if (beyond) {
        dig[kept++] = 1; /* stands for all of them, see NUM_DIGITS */
        e10--;
    }
    /* Bound: kept digits. */
    while (kept > 0 && dig[kept - 1] == 0) {
        kept--;
        e10++;
    }
    if (kept == 0) {
        return 0;
    }
    /* The value is in [10^(x-1), 10^x). At 10^309 it is above the largest
     * double by more than half a unit; below 10^-324 it is below 2^-1075,
     * half the smallest subnormal. For binary32 the corresponding bounds
     * are 10^39 and 10^-46. Between them e10 fits NUM_LIMBS. */
    int64_t x = (int64_t)kept + e10;
    if (x > (single ? 39 : 309)) {
        return single ? 0x7f800000u : EXP_ALL;
    }
    if (x < (single ? -45 : -323)) {
        return 0;
    }
    return digits_value(dig, kept, (int32_t)e10, single);
}

double num_parse(const char* s, uint32_t len) {
    return from_bits(parse_bits(s, len, 0));
}

float num_parse32(const char* s, uint32_t len) {
    uint32_t bits = (uint32_t)parse_bits(s, len, 1);
    float    f;
    memcpy(&f, &bits, sizeof f);
    return f;
}

/* ---- writing ----------------------------------------------------------- */

/* The first 18 significant digits of a value, from the top. */
struct digits {
    uint8_t  d[18]; /* zeros after the last one put */
    uint32_t n;
    int32_t  x;      /* the power of ten of d[0] */
    int      sticky; /* a digit after the 18th is not zero */
};

static void put_digit(struct digits* g, uint32_t digit, int32_t place) {
    if (g->n == 0) {
        if (digit == 0) {
            return; /* a leading zero */
        }
        g->x = place;
    }
    if (g->n < 18) {
        g->d[g->n++] = (uint8_t)digit;
    } else if (digit != 0) {
        g->sticky = 1;
    }
}

/* The nine digits of chunk, below 10^9, the first at the power of ten top. */
static void put_chunk(struct digits* g, uint32_t chunk, int32_t top) {
    uint32_t div = TEN9 / 10;
    for (int32_t k = 0; k < 9; k++) {
        put_digit(g, chunk / div, top - k);
        chunk %= div;
        div /= 10;
    }
}

/* The digits of m * 2^e, an integer below 2^1024: 309 digits at most, 35
 * chunks of nine, taken from the bottom and put from the top. */
static void digits_int(struct digits* g, uint64_t m, uint32_t e) {
    struct big b;
    uint32_t   chunk[35];
    uint32_t   count = 0;
    big_set(&b, m);
    big_shl(&b, e);
    for (; b.n > 0 && count < 35; count++) {
        chunk[count] = big_divsmall(&b, TEN9);
    }
    for (uint32_t i = count; i-- > 0;) {
        put_chunk(g, chunk[i], 9 * (int32_t)i + 8);
    }
}

/* The limbs of a fraction of a double: 2^-1074 is its smallest bit. */
#define FRAC_LIMBS 34u

/* The digits of m / 2^s: the whole part, below 2^53 and so 16 digits, then
 * the fraction m mod 2^s multiplied by 10^9 over and over, the bits that
 * pass 2^s the next nine digits. */
static void digits_frac(struct digits* g, uint64_t m, uint32_t s) {
    uint64_t whole = s < 64 ? m >> s : 0;
    uint64_t frac = s < 64 ? m & ((1ull << s) - 1) : m;
    uint32_t f[FRAC_LIMBS];
    uint32_t nl = (s + 31) / 32;
    uint32_t r = s - 32 * (nl - 1); /* the fraction's bits in its top limb, 1 to 32 */
    put_chunk(g, (uint32_t)(whole / TEN9), 17);
    put_chunk(g, (uint32_t)(whole % TEN9), 8);
    memset(f, 0, sizeof f);
    f[0] = (uint32_t)frac;
    if (nl > 1) {
        f[1] = (uint32_t)(frac >> 32);
    }
    /* Bound: a double is at least 2^-1074, above 10^-324, so its first digit
     * is in the 36th chunk at the latest and its 18th in the 38th; the loop
     * ends there or once the fraction is zero. */
    int rest = frac != 0;
    for (int32_t k = 0; k < 40 && rest && g->n < 18; k++) {
        uint64_t carry = 0;
        for (uint32_t i = 0; i < nl; i++) {
            uint64_t p = (uint64_t)f[i] * TEN9 + carry;
            f[i] = (uint32_t)p;
            carry = p >> 32;
        }
        uint64_t chunk = carry;
        if (r < 32) {
            chunk = carry << (32 - r) | f[nl - 1] >> r;
            f[nl - 1] &= (1u << r) - 1;
        }
        put_chunk(g, (uint32_t)chunk, -1 - 9 * k);
        rest = 0;
        for (uint32_t i = 0; i < nl; i++) {
            rest = rest || f[i] != 0;
        }
    }
    g->sticky = g->sticky || rest;
}

static uint32_t put_text(char* out, uint32_t len, const char* s) {
    /* Bound: the texts are "nan", "inf" and "0". */
    for (uint32_t i = 0; s[i] != 0; i++) {
        out[len++] = s[i];
    }
    out[len] = 0;
    return len;
}

/* g's 17 digits as %g writes them, from out[len]: in the style of %e when
 * the exponent is below -4 or 17 and above, else of %f, without trailing
 * zeros and without a point that has nothing after it. */
static uint32_t put_g(const struct digits* g, char* out, uint32_t len) {
    uint32_t nd = 17;
    /* Bound: 17 digits. */
    while (nd > 1 && g->d[nd - 1] == 0) {
        nd--;
    }
    if (g->x < -4 || g->x >= 17) {
        uint32_t ax = g->x < 0 ? (uint32_t)-g->x : (uint32_t)g->x;
        out[len++] = (char)('0' + g->d[0]);
        if (nd > 1) {
            out[len++] = '.';
        }
        for (uint32_t i = 1; i < nd; i++) {
            out[len++] = (char)('0' + g->d[i]);
        }
        out[len++] = 'e';
        out[len++] = g->x < 0 ? '-' : '+';
        if (ax >= 100) {
            out[len++] = (char)('0' + ax / 100);
        }
        out[len++] = (char)('0' + ax / 10 % 10);
        out[len++] = (char)('0' + ax % 10);
    } else if (g->x >= 0) {
        uint32_t whole = (uint32_t)g->x + 1;
        for (uint32_t i = 0; i < whole; i++) {
            out[len++] = (char)('0' + g->d[i]);
        }
        if (nd > whole) {
            out[len++] = '.';
        }
        for (uint32_t i = whole; i < nd; i++) {
            out[len++] = (char)('0' + g->d[i]);
        }
    } else {
        out[len++] = '0';
        out[len++] = '.';
        for (int32_t i = -1; i > g->x; i--) {
            out[len++] = '0';
        }
        for (uint32_t i = 0; i < nd; i++) {
            out[len++] = (char)('0' + g->d[i]);
        }
    }
    out[len] = 0;
    return len;
}

/* The digits of a finite magnitude that is not zero. */
static void put_mag(struct digits* g, uint64_t mag) {
    uint32_t field = (uint32_t)(mag >> 52);
    uint64_t m = mag & (HIDDEN - 1);
    int32_t  e = -1074;
    if (field != 0) {
        m |= HIDDEN;
        e = (int32_t)field - 1075;
    }
    memset(g, 0, sizeof *g);
    if (e >= 0) {
        digits_int(g, m, (uint32_t)e);
    } else {
        digits_frac(g, m, (uint32_t)-e);
    }
}

/* Round half to even at the nd-th digit, 17 at most, with zeros after it. A
 * carry past the first makes the digits 1 and zeros, one power of ten up. */
static void round_to(struct digits* g, uint32_t nd) {
    uint32_t next = g->d[nd];
    int      rest = g->sticky;
    /* Bound: 18 digits. */
    for (uint32_t i = nd + 1; i < 18; i++) {
        rest = rest || g->d[i] != 0;
    }
    memset(&g->d[nd], 0, 18 - nd);
    if (next < 5 || (next == 5 && !rest && g->d[nd - 1] % 2 == 0)) {
        return;
    }
    int32_t i = (int32_t)nd - 1;
    /* Bound: 17 digits. */
    while (i >= 0 && g->d[i] == 9) {
        g->d[i] = 0;
        i--;
    }
    if (i < 0) {
        g->d[0] = 1;
        g->x++;
    } else {
        g->d[i]++;
    }
}

/* The first count of digits whose nearest decimal reads back as v, 17 at
 * most. */
static uint32_t shortest(const struct digits* whole, uint64_t mag, int single) {
    uint64_t want = mag;
    if (single) {
        float    f = (float)from_bits(mag);
        uint32_t bits;
        memcpy(&bits, &f, sizeof bits);
        want = bits;
    }
    /* Bound: 17 digits. */
    for (uint32_t nd = 1; nd < 17; nd++) {
        struct digits g = *whole;
        uint32_t      kept = nd;
        round_to(&g, nd);
        while (kept > 1 && g.d[kept - 1] == 0) {
            kept--;
        }
        if (digits_value(g.d, kept, g.x - (int32_t)kept + 1, single) == want) {
            return nd;
        }
    }
    return 17;
}

/* v with 17 digits, or with as few as shortest finds. */
static uint32_t put_double(double v, int fewest, int single, char* out) {
    uint64_t bits = to_bits(v);
    uint64_t mag = bits & ~SIGN;
    uint32_t len = 0;
    if (mag > EXP_ALL) {
        return put_text(out, 0, "nan");
    }
    if ((bits & SIGN) != 0) {
        out[len++] = '-';
    }
    if (mag == EXP_ALL) {
        return put_text(out, len, "inf");
    }
    if (mag == 0) {
        return put_text(out, len, "0");
    }
    struct digits g;
    put_mag(&g, mag);
    round_to(&g, fewest ? shortest(&g, mag, single) : 17);
    return put_g(&g, out, len);
}

uint32_t num_g17(double v, char* out) {
    return put_double(v, 0, 0, out);
}

uint32_t num_shortest(double v, int single, char* out) {
    return put_double(single ? (double)(float)v : v, 1, single, out);
}

/* ---- fmod -------------------------------------------------------------- */

/* The significand of a finite magnitude that is not zero, as m * 2^(*ex -
 * 1075) with m in [2^52, 2^53): a subnormal shifted up, *ex below 1. */
static uint64_t significand(uint64_t mag, int32_t* ex) {
    uint64_t m = mag & (HIDDEN - 1);
    *ex = (int32_t)(mag >> 52);
    if (*ex != 0) {
        return m | HIDDEN;
    }
    *ex = 1;
    /* Bound: 52 shifts, m not being zero. */
    while (m < HIDDEN) {
        m <<= 1;
        (*ex)--;
    }
    return m;
}

double num_fmod(double x, double y) {
    uint64_t bx = to_bits(x);
    uint64_t by = to_bits(y);
    uint64_t sign = bx & SIGN;
    uint64_t ax = bx & ~SIGN;
    uint64_t ay = by & ~SIGN;
    int      y_signals = ay > EXP_ALL && (by & QUIET) == 0;
    if (ax > EXP_ALL && ((bx & QUIET) == 0 || !y_signals)) {
        return from_bits(bx | QUIET);
    }
    if (ay > EXP_ALL) {
        return from_bits(by | QUIET);
    }
    if (ay == 0 || ax == EXP_ALL) {
        return from_bits(NAN_BITS);
    }
    if (ax < ay) {
        return x; /* an infinite y included */
    }
    if (ax == ay) {
        return from_bits(sign);
    }
    int32_t  ex;
    int32_t  ey;
    uint64_t mx = significand(ax, &ex);
    uint64_t my = significand(ay, &ey);
    /* The remainder of mx * 2^(ex - ey) by my, a bit at a time, a
     * subtraction at each of the ex - ey + 1 bits: mx stays below 2 * my,
     * and ex - ey, at least 0 since |x| > |y|, is below 2,100. */
    for (int32_t bit = ex - ey; bit >= 0; bit--) {
        if (mx >= my) {
            mx -= my;
            if (mx == 0) {
                return from_bits(sign);
            }
        }
        if (bit > 0) {
            mx <<= 1;
        }
    }
    ex = ey;
    /* Bound: 52 shifts, mx not being zero. */
    while (mx < HIDDEN) {
        mx <<= 1;
        ex--;
    }
    /* The remainder is a multiple of y's last bit and below y, so a
     * subnormal one loses only zeros in the shift. */
    if (ex > 0) {
        return from_bits(sign | (uint64_t)ex << 52 | (mx - HIDDEN));
    }
    return from_bits(sign | mx >> (1 - ex));
}
