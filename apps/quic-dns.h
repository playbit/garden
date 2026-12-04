/* RFC 1035 sections 4.1–4.2 and RFC 6891 section 6. A single recursive
 * IPv4 lookup. TLS authenticates the original DNS name after resolution. */
enum { DNS_UDP_MAX = 1232 }; /* fits a 1280-byte path even with IPv6 + UDP */
_Static_assert(DNS_UDP_MAX <= SYS_UDP_MAX, "advertise a receivable DNS payload");
static const uint8_t dns_opt[] = {
    0, 0, 41, DNS_UDP_MAX >> 8, DNS_UDP_MAX & 255, 0, 0, 0, 0, 0, 0
};
struct dns_dial {
    int64_t             reply;
    struct quic_connect request;
};
struct dns_lookup {
    struct dns_dial dials[CONNECTIONS];
    unsigned        count;
    uint64_t        retry, expires;
    uint8_t         query[12 + 255 + 4 + sizeof dns_opt];
    size_t          length;
};
static struct dns_lookup lookup;
static uint8_t           resolver[4];

static uint8_t dns_lower(uint8_t c) {
    return c >= 'A' && c <= 'Z' ? c + ('a' - 'A') : c;
}

static int dns_same_name(const uint8_t* a, const uint8_t* b, size_t n) {
    for (size_t i = 0; i < n; i++)
        if (dns_lower(a[i]) != dns_lower(b[i]))
            return 0;
    return 1;
}

static void dns_begin(const struct quic_connect* q, uint64_t deadline) {
    lookup.retry = 0;
    lookup.expires = deadline;
    lookup.query[2] = lookup.query[5] = 1; /* recursion desired, one question */
    lookup.query[11] = 1;                  /* one additional record, EDNS(0) OPT */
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
    memcpy(lookup.query + pos + 4, dns_opt, sizeof dns_opt);
    lookup.length = pos + 4 + sizeof dns_opt;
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

enum dns_result { DNS_IGNORE, DNS_FAILED, DNS_ADDRESS, DNS_RETRY_PLAIN };

/* RFC 6891 section 7: FORMERR without OPT means the resolver may only
 * understand ordinary DNS. An EDNS-aware resolver includes OPT in its error. */
static enum dns_result dns_error(const uint8_t* msg, size_t n, size_t p, int plain) {
    size_t  answers = dns_word(msg + 6) + dns_word(msg + 8);
    size_t  records = answers + dns_word(msg + 10);
    uint8_t owner[255];
    for (size_t i = 0; i < records; i++) {
        if (!dns_name(msg, n, &p, owner) || n - p < 10)
            return DNS_IGNORE;
        if (i >= answers && dns_word(msg + p) == 41)
            plain = 0;
        size_t size = dns_word(msg + p + 8);
        p += 10;
        if (size > n - p)
            return DNS_IGNORE;
        p += size;
    }
    if (p != n)
        return DNS_IGNORE;
    return plain ? DNS_RETRY_PLAIN : DNS_FAILED;
}

static enum dns_result dns_answer(const uint8_t* msg, size_t n, uint8_t ip[4]) {
    if (n < 12 || n > DNS_UDP_MAX || memcmp(msg, lookup.query, 2) || (msg[2] & 0xf8) != 0x80)
        return DNS_IGNORE;
    unsigned rcode = msg[3] & 15;
    if (dns_word(msg + 4) == 0 && rcode == 1 && !(msg[2] & 2))
        return dns_error(msg, n, 12, lookup.query[11] != 0);
    if (dns_word(msg + 4) != 1)
        return DNS_IGNORE;
    uint8_t wanted[255], actual[255];
    size_t  p = 12, len = dns_name(msg, n, &p, wanted);
    size_t  opt = lookup.query[11] ? sizeof dns_opt : 0;
    if (len != lookup.length - opt - 16 || memcmp(wanted, lookup.query + 12, len) || n - p < 4
        || dns_word(msg + p) != 1 || dns_word(msg + p + 2) != 1)
        return DNS_IGNORE;
    p += 4;
    if (msg[2] & 2)
        return DNS_FAILED;
    if (rcode == 1 || rcode == 3) /* FORMERR or NXDOMAIN */
        return dns_error(msg, n, p, rcode == 1 && opt);
    if (rcode)
        return DNS_IGNORE;
    for (size_t i = 0; i < dns_word(msg + 6); i++) {
        size_t owner = dns_name(msg, n, &p, actual);
        if (!owner || n - p < 10)
            return DNS_IGNORE;
        size_t kind = dns_word(msg + p), class = dns_word(msg + p + 2),
               size = dns_word(msg + p + 8);
        p += 10;
        if (size > n - p)
            return DNS_IGNORE;
        if (class == 1 && owner == len && !memcmp(wanted, actual, len)) {
            if (kind == 1 && size == 4) {
                memcpy(ip, msg + p, 4);
                return DNS_ADDRESS;
            }
            if (kind == 5) {
                size_t end = p;
                len = dns_name(msg, n, &end, wanted);
                if (!len || end != p + size)
                    return DNS_IGNORE;
            }
        }
        p += size;
    }
    return DNS_IGNORE;
}
