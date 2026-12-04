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

/* Both names are expanded wire names. A zone can start at any label. */
static int dns_in_zone(const uint8_t* name, size_t len, const uint8_t* zone, size_t zlen) {
    size_t p = 0;
    while (len - p > zlen)
        p += 1 + name[p];
    return len - p == zlen && !memcmp(name + p, zone, zlen);
}

/* RFC 6891 section 6.1.2: skip each option's code, length and opaque data. */
static int dns_options(const uint8_t* data, size_t len) {
    size_t p = 0;
    while (p < len) {
        if (len - p < 4)
            return 0;
        p += 4 + dns_word(data + p + 2);
    }
    return p == len;
}

/* RFC 2308 section 2.2 and RFC 6891 section 7. For NOERROR the answer
 * section has been consumed and name is the final CNAME target. Error
 * replies can also have answer records, which still precede Authority. */
static enum dns_result dns_negative(
    const uint8_t* msg, size_t n, size_t p, const uint8_t* name, size_t len) {
    unsigned        rcode = msg[3] & 15;
    enum dns_result result = DNS_IGNORE;
    if (rcode)
        result = rcode == 1 && lookup.query[11] ? DNS_RETRY_PLAIN : DNS_FAILED;
    int     allow_opt = lookup.query[11] != 0;
    size_t  additional = dns_word(msg + 6) + dns_word(msg + 8);
    size_t  records = additional + dns_word(msg + 10);
    uint8_t owner[255];
    for (size_t i = rcode ? 0 : dns_word(msg + 6); i < records; i++) {
        size_t start = p;
        size_t olen = dns_name(msg, n, &p, owner);
        if (!olen || n - p < 10)
            return DNS_IGNORE;
        size_t kind = dns_word(msg + p), class = dns_word(msg + p + 2);
        size_t end = p + 10 + dns_word(msg + p + 8);
        if (end > n)
            return DNS_IGNORE;
        if (kind == 41) {
            if (!rcode) {
                /* One solicited root OPT in Additional, EDNS(0) NOERROR. */
                if (!allow_opt || i < additional || msg[start] != 0 || dns_word(msg + p + 4) != 0
                    || !dns_options(msg + p + 10, end - p - 10))
                    return DNS_IGNORE;
                allow_opt = 0;
            } else if (i >= additional && result == DNS_RETRY_PLAIN) {
                result = DNS_FAILED;
            }
        } else if (!rcode && i < additional && kind == 6 && class == 1) {
            int covers = dns_in_zone(name, len, owner, olen);
            p += 10;
            /* MNAME, RNAME, then five 32-bit integers. */
            if (!dns_name(msg, end, &p, owner) || !dns_name(msg, end, &p, owner) || end - p != 20)
                return DNS_IGNORE;
            if (covers)
                result = DNS_FAILED;
        }
        p = end;
    }
    return p == n ? result : DNS_IGNORE;
}

static enum dns_result dns_answer(const uint8_t* msg, size_t n, uint8_t ip[4]) {
    if (n < 12 || n > DNS_UDP_MAX || memcmp(msg, lookup.query, 2) || (msg[2] & 0xf8) != 0x80)
        return DNS_IGNORE;
    unsigned rcode = msg[3] & 15;
    if (dns_word(msg + 4) == 0 && rcode == 1 && !(msg[2] & 2))
        return dns_negative(msg, n, 12, NULL, 0);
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
    if (rcode == 1 || rcode == 3)
        return dns_negative(msg, n, p, wanted, len);
    if (rcode)
        return DNS_IGNORE;
    /* An earlier answer can belong to a later alias. Each followed CNAME
     * consumes one hop from the answer count, including on a rescan. */
    size_t answers = dns_word(msg + 6), remaining = answers, start = p;
    for (;;) {
        size_t before = remaining;
        p = start;
        for (size_t i = 0; i < answers; i++) {
            size_t owner = dns_name(msg, n, &p, actual);
            if (!owner || n - p < 10)
                return DNS_IGNORE;
            size_t kind = dns_word(msg + p), class = dns_word(msg + p + 2),
                   size = dns_word(msg + p + 8);
            p += 10;
            if (size > n - p || kind == 41)
                return DNS_IGNORE;
            if (class == 1 && owner == len && !memcmp(wanted, actual, len)) {
                if (kind == 1) {
                    if (size != 4)
                        return DNS_IGNORE;
                    memcpy(ip, msg + p, 4);
                    return DNS_ADDRESS;
                }
                if (kind == 5) {
                    size_t end = p;
                    if (!remaining)
                        return DNS_IGNORE; /* CNAME loop */
                    remaining--;
                    len = dns_name(msg, p + size, &end, wanted);
                    if (!len || end != p + size)
                        return DNS_IGNORE;
                }
            }
            p += size;
        }
        if (remaining == before)
            return dns_negative(msg, n, p, wanted, len);
    }
}
