/* RFC 1035, sections 4.1 and 4.2. The temporary C provider's single
 * IPv4 lookup. TLS authenticates the original DNS name after resolution. */
struct dns_lookup {
    int64_t             reply;
    struct quic_connect request;
    uint64_t            retry, expires;
    uint8_t             query[272];
    size_t              length;
};
static struct dns_lookup lookup;
static uint8_t           resolver[4];

static uint8_t dns_lower(uint8_t c) {
    return c >= 'A' && c <= 'Z' ? c + ('a' - 'A') : c;
}

static void dns_begin(const struct quic_connect* q, int64_t reply, uint64_t deadline) {
    lookup.request = *q;
    lookup.reply = reply;
    lookup.expires = deadline;
    lookup.query[2] = lookup.query[5] = 1; /* recursion desired, one question */
    size_t pos = 12, start = 0;
    for (size_t i = 0; i <= q->name_len; i++) {
        if (i == q->name_len || q->data[i] == '.') {
            lookup.query[pos++] = (uint8_t)(i - start);
            while (start < i)
                lookup.query[pos++] = dns_lower(q->data[start++]);
            start = i + 1;
        }
    }
    pos++;                                             /* root label */
    lookup.query[pos + 1] = lookup.query[pos + 3] = 1; /* A, IN */
    lookup.length = pos + 4;
}

static size_t dns_word(const uint8_t* p) {
    return (size_t)p[0] * 256 + p[1];
}

/* Return the expanded, lower-case wire name. Compression references an
 * earlier occurrence. Consume only its encoded size in the caller's cursor. */
static size_t dns_name(const uint8_t* msg, size_t n, size_t* pos, uint8_t out[255]) {
    size_t p = *pos, used = 0;
    int    jumped = 0;
    for (size_t step = 0; step < 256 && p < n; step++) {
        size_t len = msg[p];
        if (len >= 192) {
            if (n - p < 2)
                return 0;
            size_t dest = (len - 192) * 256 + msg[p + 1];
            if (dest < 12 || dest >= p)
                return 0;
            if (!jumped)
                *pos = p + 2;
            jumped = 1;
            p = dest;
        } else {
            if (len > 63 || len >= n - p || len + 1 > 255 - used)
                return 0;
            out[used++] = (uint8_t)len;
            p++;
            for (size_t i = 0; i < len; i++)
                out[used++] = dns_lower(msg[p++]);
            if (!jumped)
                *pos = p;
            if (!len)
                return used;
        }
    }
    return 0;
}

static int dns_answer(const uint8_t* msg, size_t n, uint8_t ip[4]) {
    if (n < lookup.length || memcmp(msg, lookup.query, 2) || (msg[2] & 250) != 128 || (msg[3] & 15)
        || dns_word(msg + 4) != 1)
        return 0;
    uint8_t wanted[255], actual[255];
    size_t  p = 12, len = dns_name(msg, n, &p, wanted);
    if (len != lookup.length - 16 || memcmp(wanted, lookup.query + 12, len) || n - p < 4
        || dns_word(msg + p) != 1 || dns_word(msg + p + 2) != 1)
        return 0;
    p += 4;
    for (size_t i = 0; i < dns_word(msg + 6); i++) {
        size_t owner = dns_name(msg, n, &p, actual);
        if (!owner || n - p < 10)
            return 0;
        size_t kind = dns_word(msg + p), class = dns_word(msg + p + 2),
               size = dns_word(msg + p + 8);
        p += 10;
        if (size > n - p)
            return 0;
        if (class == 1 && owner == len && !memcmp(wanted, actual, len)) {
            if (kind == 1 && size == 4) {
                memcpy(ip, msg + p, 4);
                return 1;
            }
            if (kind == 5) {
                size_t end = p;
                len = dns_name(msg, n, &end, wanted);
                if (!len || end != p + size)
                    return 0;
            }
        }
        p += size;
    }
    return 0;
}
