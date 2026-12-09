// tok.c: the Qwen4 tokenizer (tok.h). Text is first cut at control tokens written as text; each
// run of other text is split into words by the pre-tokenizer, tokenizer.json's regex
//   (?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\r\n\p{L}\p{N}]?[\p{L}\p{M}]+|\p{N}|
//   ?[^\s\p{L}\p{M}\p{N}]+[\r\n]*
//   |\s*[\r\n]+|\s+(?!\S)|\s+
// written out as llama.cpp's unicode_regex_split_custom_qwen35 matches it. A word whose byte-level
// text is a token is that token ("ignore_merges"); otherwise its bytes start as the 256 byte tokens
// and the adjacent pair with the lowest merge rank merges, the leftmost on a tie, until none does.
#include "tok.h"
#include <stdlib.h>
#include <string.h>
#include "unicode.h"

enum { TT_NORMAL = 1, TT_CONTROL = 3, TT_USER = 4 };
// code point flags as unicode.h holds them, and U_IN for a position inside the run being split
enum { U_L = 1, U_N = 2, U_M = 4, U_S = 8, U_IN = 16 };

static TokVocab  V;
static int32_t*  vtab; // token ids by text, open addressing, -1 empty
static uint32_t  vmask;
static uint64_t* mkey; // merges by left << 32 | right
static int32_t * mrank, *mres;
static uint32_t  mmask;
static uint16_t  byte_cp[256]; // GPT-2's byte-level code point for each byte
static int16_t   cp_byte[512]; // and back, -1 for none
static int32_t   byte_tok[256];
static int32_t*  special; // control tokens, longest text first
static int       nspecial;
static int32_t   eog[8];
static int       neog;

static const uint8_t* str_of(uint32_t id, uint64_t* len) {
    memcpy(len, V.tokens[id], 8);
    return V.tokens[id] + 8;
}
static int32_t type_of(uint32_t id) {
    int32_t t;
    memcpy(&t, V.types + 4 * (size_t)id, 4);
    return t;
}
static uint64_t hash(const uint8_t* p, size_t n) {
    uint64_t h = 1469598103934665603ull;
    for (size_t i = 0; i < n; i++)
        h = (h ^ p[i]) * 1099511628211ull;
    return h ^ (h >> 29);
}

// the slot of a text in vtab: where it is, or the empty slot where it would go
static uint32_t vslot(const uint8_t* p, size_t n) {
    for (uint32_t i = (uint32_t)hash(p, n) & vmask;; i = (i + 1) & vmask) {
        if (vtab[i] < 0)
            return i;
        uint64_t       len;
        const uint8_t* s = str_of((uint32_t)vtab[i], &len);
        if (len == n && !memcmp(s, p, n))
            return i;
    }
}
static int32_t lookup(const uint8_t* p, size_t n) {
    return vtab[vslot(p, n)];
}

static uint32_t mslot(uint64_t key) {
    uint64_t h = key * 0x9e3779b97f4a7c15ull;
    for (uint32_t i = (uint32_t)(h >> 32) & mmask;; i = (i + 1) & mmask)
        if (mrank[i] < 0 || mkey[i] == key)
            return i;
}

static size_t utf8_put(uint32_t c, uint8_t* o) {
    if (c < 0x80) {
        o[0] = (uint8_t)c;
        return 1;
    }
    if (c < 0x800) {
        o[0] = (uint8_t)(0xc0 | c >> 6);
        o[1] = (uint8_t)(0x80 | (c & 63));
        return 2;
    }
    if (c < 0x10000) {
        o[0] = (uint8_t)(0xe0 | c >> 12);
        o[1] = (uint8_t)(0x80 | (c >> 6 & 63));
        o[2] = (uint8_t)(0x80 | (c & 63));
        return 3;
    }
    o[0] = (uint8_t)(0xf0 | c >> 18);
    o[1] = (uint8_t)(0x80 | (c >> 12 & 63));
    o[2] = (uint8_t)(0x80 | (c >> 6 & 63));
    o[3] = (uint8_t)(0x80 | (c & 63));
    return 4;
}

// one code point as llama.cpp's unicode_cpt_from_utf8 reads it; an invalid byte is U+FFFD
static uint32_t utf8_get(const uint8_t* p, size_t n, size_t* i) {
    uint8_t b = p[*i];
    size_t  k =
        b < 0x80          ? 1
        : (b & 0x40) == 0 ? 0
        : (b & 0x20) == 0 ? 2
        : (b & 0x10) == 0 ? 3
        : (b & 0x08) == 0
            ? 4
            : 0;
    bool ok = k > 0 && *i + k <= n;
    for (size_t j = 1; ok && j < k; j++)
        ok = (p[*i + j] & 0xc0) == 0x80;
    if (!ok) {
        *i += 1;
        return 0xfffd;
    }
    uint32_t c = k == 1 ? b : k == 2 ? (b & 0x1fu) : k == 3 ? (b & 0x0fu) : (b & 0x07u);
    for (size_t j = 1; j < k; j++)
        c = c << 6 | (p[*i + j] & 0x3fu);
    *i += k;
    return c;
}

static uint8_t uflags(uint32_t c) {
    if (c >= 0x110000)
        return 0;
    uint32_t lo = 0, hi = sizeof UNI_RANGES / sizeof UNI_RANGES[0];
    while (hi - lo > 1) {
        uint32_t mid = (lo + hi) / 2;
        if ((UNI_RANGES[mid] >> 4) <= c)
            lo = mid;
        else
            hi = mid;
    }
    return (uint8_t)((UNI_RANGES[lo] & 15) | U_IN);
}

static int cmp_special(const void* a, const void* b) {
    uint64_t la, lb;
    str_of((uint32_t)*(const int32_t*)a, &la);
    str_of((uint32_t)*(const int32_t*)b, &lb);
    if (la != lb)
        return la > lb ? -1 : 1;
    return *(const int32_t*)a - *(const int32_t*)b;
}

const char* tok_init(const TokVocab* v) {
    V = *v;
    if (!V.pre || strcmp(V.pre, "qwen4"))
        return "tokenizer.ggml.pre is not qwen4";
    if (!V.tokens || !V.types || !V.merges || V.n == 0)
        return "no tokens, token types or merges";
    for (int b = 0, n = 0; b < 256; b++) {
        bool keep = (b >= 33 && b <= 126) || (b >= 161 && b <= 172) || b >= 174;
        byte_cp[b] = (uint16_t)(keep ? b : 256 + n++);
    }
    for (int c = 0; c < 512; c++)
        cp_byte[c] = -1;
    for (int b = 0; b < 256; b++)
        cp_byte[byte_cp[b]] = (int16_t)b;
    vmask = 1;
    while (vmask < 2 * V.n)
        vmask <<= 1;
    vtab = malloc((size_t)vmask * 4);
    memset(vtab, 0xff, (size_t)vmask * 4);
    vmask--;
    // a text that two tokens share is the later one, as in llama.cpp's token_to_id
    for (uint32_t i = 0; i < V.n; i++) {
        uint64_t       len;
        const uint8_t* s = str_of(i, &len);
        vtab[vslot(s, len)] = (int32_t)i;
    }
    for (int b = 0; b < 256; b++) {
        uint8_t u[2];
        byte_tok[b] = lookup(u, utf8_put(byte_cp[b], u));
        if (byte_tok[b] < 0)
            return "a byte has no token";
    }
    mmask = 1;
    while (mmask < 2 * V.nmerges)
        mmask <<= 1;
    mkey = malloc((size_t)mmask * 8);
    mrank = malloc((size_t)mmask * 4);
    mres = malloc((size_t)mmask * 4);
    memset(mrank, 0xff, (size_t)mmask * 4);
    mmask--;
    // "left right", split at the first space after the first byte; the first rank of a pair stands
    uint8_t buf[1024];
    for (uint32_t r = 0; r < V.nmerges; r++) {
        uint64_t len;
        memcpy(&len, V.merges[r], 8);
        const uint8_t *s = V.merges[r] + 8, *sp = len > 1 ? memchr(s + 1, ' ', len - 1) : 0;
        if (!sp || len - 1 > sizeof buf)
            return "a merge is not two texts";
        size_t  nl = (size_t)(sp - s), nr = len - nl - 1;
        int32_t a = lookup(s, nl), b = lookup(sp + 1, nr);
        memcpy(buf, s, nl);
        memcpy(buf + nl, sp + 1, nr);
        int32_t m = lookup(buf, nl + nr);
        if (a < 0 || b < 0 || m < 0)
            return "a merge names a text that is not a token";
        uint32_t i = mslot((uint64_t)a << 32 | (uint32_t)b);
        if (mrank[i] < 0) {
            mkey[i] = (uint64_t)a << 32 | (uint32_t)b;
            mrank[i] = (int32_t)r;
            mres[i] = m;
        }
    }
    special = malloc(V.n * 4);
    for (uint32_t i = 0; i < V.n; i++) {
        int32_t t = type_of(i);
        if (t == TT_USER)
            return "user-defined tokens are not supported";
        if (t == TT_CONTROL)
            special[nspecial++] = (int32_t)i;
    }
    qsort(special, nspecial, 4, cmp_special);
    // what ends generation, as llama.cpp decides it for this vocabulary: the EOS token, the FIM
    // pad, repo and separator tokens, and two texts
    static const char* eog_texts[] = {
        "<|im_end|>", "<|endoftext|>", "<|fim_pad|>", "<|repo_name|>", "<|file_sep|>"
    };
    eog[neog++] = (int32_t)V.eos;
    for (int k = 0; k < 5; k++) {
        int32_t id = lookup((const uint8_t*)eog_texts[k], strlen(eog_texts[k]));
        if (id >= 0 && id != (int32_t)V.eos)
            eog[neog++] = id;
    }
    return 0;
}

bool tok_eog(int32_t id) {
    for (int k = 0; k < neog; k++)
        if (eog[k] == id)
            return true;
    return false;
}

size_t tok_piece(int32_t id, char* out, size_t cap) {
    if (id < 0 || (uint32_t)id >= V.n || type_of((uint32_t)id) != TT_NORMAL)
        return 0;
    uint64_t       len;
    const uint8_t* s = str_of((uint32_t)id, &len);
    size_t         k = 0;
    for (size_t i = 0; i < len && k < cap;) {
        size_t   i0 = i;
        uint32_t c = utf8_get(s, len, &i);
        if (c < 512 && cp_byte[c] >= 0)
            out[k++] = (char)cp_byte[c];
        else
            for (size_t j = i0; j < i && k < cap; j++)
                out[k++] = (char)s[j];
    }
    return k;
}

// the tokens of one word, appended to out at *n
static void word_tokens(
    const uint8_t* w, size_t n, int32_t* out, int cap, int* nout, int32_t* sym, uint8_t* enc) {
    size_t ne = 0;
    for (size_t i = 0; i < n; i++)
        ne += utf8_put(byte_cp[w[i]], enc + ne);
    int32_t whole = lookup(enc, ne);
    int     ns = 0;
    if (whole >= 0)
        sym[ns++] = whole;
    else
        for (size_t i = 0; i < n; i++)
            sym[ns++] = byte_tok[w[i]];
    while (whole < 0 && ns > 1) {
        int     best = -1;
        int32_t br = 0, bm = 0;
        for (int i = 0; i + 1 < ns; i++) {
            uint32_t s = mslot((uint64_t)sym[i] << 32 | (uint32_t)sym[i + 1]);
            if (mrank[s] >= 0 && (best < 0 || mrank[s] < br)) {
                best = i;
                br = mrank[s];
                bm = mres[s];
            }
        }
        if (best < 0)
            break;
        sym[best] = bm;
        memmove(sym + best + 1, sym + best + 2, (size_t)(ns - best - 2) * 4);
        ns--;
    }
    for (int i = 0; i < ns; i++, (*nout)++)
        if (*nout < cap)
            out[*nout] = sym[i];
}

static uint32_t lower(uint32_t c) {
    return c >= 'A' && c <= 'Z' ? c + 32 : c;
}

// the words of a run of text (no control tokens inside)
static void run_tokens(const uint8_t* p, size_t len, int32_t* out, int cap, int* nout) {
    uint32_t* cp = malloc((len + 1) * 4);
    uint8_t * fl = malloc(len + 2), *w = malloc(4 * len + 4), *enc = malloc(8 * len + 8);
    int32_t*  sym = malloc((4 * len + 4) * 4);
    size_t    n = 0;
    for (size_t i = 0; i < len;) {
        cp[n] = utf8_get(p, len, &i);
        fl[n] = uflags(cp[n]);
        n++;
    }
#define F(i) ((size_t)(i) < n ? fl[i] : 0)
#define C(i) ((size_t)(i) < n ? cp[i] : 0xffffffffu)
    for (size_t pos = 0; pos < n;) {
        size_t   start = pos;
        uint32_t c = cp[pos];
        uint8_t  f = fl[pos];
        bool     done = false;
        // (?i:'s|'t|'re|'ve|'m|'ll|'d)
        if (c == '\'' && pos + 1 < n) {
            uint32_t c1 = lower(cp[pos + 1]), c2 = pos + 2 < n ? lower(cp[pos + 2]) : 0;
            if (c1 == 's' || c1 == 't' || c1 == 'm' || c1 == 'd') {
                pos += 2;
                done = true;
            } else if (
                (c1 == 'r' && c2 == 'e') || (c1 == 'v' && c2 == 'e') || (c1 == 'l' && c2 == 'l'))
            {
                pos += 3;
                done = true;
            }
        }
        // [^\r\n\p{L}\p{N}]?[\p{L}\p{M}]+
        if (!done && !(c == '\r' || c == '\n' || (f & U_N)) && ((f | F(pos + 1)) & (U_L | U_M))) {
            pos++;
            while (F(pos) & (U_L | U_M))
                pos++;
            done = true;
        }
        // \p{N}
        if (!done && (f & U_N)) {
            pos++;
            done = true;
        }
        // ' ?[^\s\p{L}\p{M}\p{N}]+[\r\n]*'
        uint8_t f2 = c == ' ' ? F(pos + 1) : f;
        if (!done && !(f2 & (U_S | U_L | U_M | U_N)) && (f & U_IN)) {
            pos += c == ' ';
            while (!(f2 & (U_S | U_L | U_M | U_N)) && (f2 & U_IN)) {
                pos++;
                f2 = F(pos);
            }
            while (C(pos) == '\r' || C(pos) == '\n')
                pos++;
            done = true;
        }
        if (!done) {
            size_t nws = 0, last_nl = 0;
            while (F(pos + nws) & U_S) {
                if (C(pos + nws) == '\r' || C(pos + nws) == '\n')
                    last_nl = pos + nws + 1;
                nws++;
            }
            if (last_nl > 0)
                pos = last_nl; // \s*[\r\n]+
            else if (nws > 1 && pos + nws < n)
                pos += nws - 1; // \s+(?!\S)
            else if (nws > 0)
                pos += nws; // \s+
            else
                pos++;
        }
        size_t wn = 0;
        for (size_t i = start; i < pos; i++)
            wn += utf8_put(cp[i], w + wn);
        word_tokens(w, wn, out, cap, nout, sym, enc);
    }
#undef F
#undef C
    free(cp);
    free(fl);
    free(w);
    free(enc);
    free(sym);
}

int tok_encode(const char* text, size_t len, bool spec, int32_t* out, int cap) {
    const uint8_t* p = (const uint8_t*)text;
    int            nout = 0;
    // the control tokens in text, as llama.cpp's tokenizer_st_partition finds them: each in turn,
    // longest first, is cut out of the runs of text that remain
    typedef struct {
        size_t  off, len;
        int32_t tok;
    } Frag;
    int   nf = 1, capf = 16;
    Frag* fr = malloc(capf * sizeof *fr);
    fr[0] = (Frag){ 0, len, -1 };
    for (int s = 0; spec && s < nspecial; s++) {
        uint64_t       sl;
        const uint8_t* st = str_of((uint32_t)special[s], &sl);
        for (int f = 0; f < nf; f++) {
            if (fr[f].tok >= 0 || fr[f].len < sl)
                continue;
            const uint8_t *base = p + fr[f].off, *m = memmem(base, fr[f].len, st, sl);
            if (!m)
                continue;
            if (nf + 2 > capf)
                fr = realloc(fr, (capf *= 2) * sizeof *fr);
            size_t before = (size_t)(m - base), after = fr[f].len - before - sl;
            Frag   rest = { fr[f].off + before + sl, after, -1 };
            int    keep = before > 0;
            memmove(fr + f + keep + 1 + (after > 0), fr + f + 1, (nf - f - 1) * sizeof *fr);
            if (keep)
                fr[f].len = before;
            fr[f + keep] = (Frag){ fr[f].off + before, sl, special[s] };
            if (after > 0)
                fr[f + keep + 1] = rest;
            nf += keep + (after > 0);
            f += keep; // the token; the rest, if any, is looked at next
        }
    }
    for (int f = 0; f < nf; f++) {
        if (fr[f].tok >= 0) {
            if (nout < cap)
                out[nout] = fr[f].tok;
            nout++;
        } else if (fr[f].len > 0)
            run_tokens(p + fr[f].off, fr[f].len, out, cap, &nout);
    }
    free(fr);
    return nout;
}
