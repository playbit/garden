/* Temporary M13 transport cell. Only its UDP Channel carries packets.
 * Connection and stream identity on the caller side is a Channel endpoint. */
#include "cell/cell.h"
#include "cell/quic.h"
#include "deps/quic/port.h"
#include <stdio.h>
#include <ngtcp2/ngtcp2_crypto_wolfssl.h>
#include <ngtcp2/ngtcp2_crypto.h>
/* 1.26.0 uses this guard in both its TLS adapter and private crypto header. */
#undef NGTCP2_CRYPTO_H
#include "ngtcp2_conn.h"
#include <wolfssl/quic.h>
#include "apps/quic-clock.h"

#define CONNECTIONS 4
#include "apps/quic-dns.h"

#define STREAMS    8            /* four slots per initiator */
#define RX_WINDOW  (512u << 10) /* per stream; 4 MiB per connection */
#define TX_QUEUE   (64u << 10)  /* initial ring and maximum queued, unsent bytes */
#define TX_MAX     (16u << 20)  /* covers 2.5 Gbit/s at 35 ms */
#define TX_BUDGET  (48u << 20)  /* mapped send buffers across all connections, including old ones */
#define TX_PACKETS 32           /* one bounded transmit turn, at most 46 KiB on the cell stack */
#define CID_LEN    12
#define DUPLEX     (SYS_RIGHT_SEND | SYS_RIGHT_RECV)

_Static_assert(
    QUIC_WRITE_WINDOW <= TX_QUEUE && QUIC_WRITE_WINDOW <= SYS_MEM_COPY_MAX,
    "one bulk write fits the local queue and a bounded Memory copy");
_Static_assert(TX_PACKETS < SYS_RING_SLOT_COUNT, "one send result per packet in the batch");

struct send_ring {
    uint8_t* bytes;
    size_t   size;
    int64_t  memory;
};

struct stream {
    int              used, detached, closed, rx_reset, tx_reset, rx_fin, tx_fin, fin_sent;
    int64_t          id, endpoint;
    uint64_t         acked, sent, written, read_deadline;
    size_t           rx_start, received;
    struct send_ring tx, old;
    uint64_t         old_end, retry_growth;
    uint8_t          initial_tx[TX_QUEUE], rx[RX_WINDOW];
};

struct connection {
    ngtcp2_conn*           transport;
    WOLFSSL_CTX*           context;
    WOLFSSL*               tls;
    ngtcp2_crypto_conn_ref ref;
    ngtcp2_sockaddr_in     local, remote;
    ngtcp2_path            path;
    int64_t                reply, endpoint, peer_streams[2];
    unsigned               cursor, connect_op;
    uint64_t               accept_deadline;
    struct stream*         prefix_stream;
    size_t                 prefix_len;
    uint8_t                prefix[QUIC_PREFIX_MAX];
    int                    verified, verify_failed, name_matched;
    char                   name[QUIC_NAME_MAX + 1];
    uint16_t               alpn_len;
    uint8_t                alpn[QUIC_ALPN_MAX];
    struct stream          stream[STREAMS];
};

static struct connection connections[CONNECTIONS];
static size_t            tx_mapped;
static int64_t           udp, udp_recv, service;
static uint64_t          armed;
static int64_t           retry_clock;
static uint64_t          retry_due;
static int               routed; /* the UDP device said datagrams have somewhere to go */

int quic_seed(unsigned char* bytes, unsigned int count) {
    while (count != 0) {
        unsigned int n = count > SYS_RANDOM_MAX ? SYS_RANDOM_MAX : count;
        if (hcall(SYS_OP_RANDOM, (uintptr_t)bytes, n, 0, 0, 0, 0) != 0)
            return -1;
        bytes += n;
        count -= n;
    }
    return 0;
}

static void random_bytes(uint8_t* p, size_t n, const ngtcp2_rand_ctx* ctx) {
    (void)ctx;
    if (n > UINT32_MAX || quic_seed(p, (unsigned)n) < 0)
        cell_exit(1);
}

static int new_cid(
    ngtcp2_conn* t, ngtcp2_cid* cid, ngtcp2_stateless_reset_token* token, size_t len, void* user) {
    (void)t;
    (void)user;
    cid->datalen = len;
    if (quic_seed(cid->data, len) || quic_seed(token->data, sizeof token->data))
        return NGTCP2_ERR_CALLBACK_FAILURE;
    return 0;
}

static ngtcp2_conn* get_conn(ngtcp2_crypto_conn_ref* ref) {
    return ((struct connection*)ref->user_data)->transport;
}

static int verify_certificate(int trusted, WOLFSSL_X509_STORE_CTX* store) {
    if (!trusted || store == NULL || store->userCtx == NULL)
        return 0;
    if (wolfSSL_X509_STORE_CTX_get_error_depth(store) != 0)
        return 1;
    struct connection* c = store->userCtx;
    WOLFSSL_X509*      leaf = wolfSSL_X509_STORE_CTX_get_current_cert(store);
    c->name_matched =
        leaf
        && wolfSSL_X509_check_host(leaf, c->name, 0, WOLFSSL_LEFT_MOST_WILDCARD_ONLY, NULL)
               == WOLFSSL_SUCCESS;
    return c->name_matched;
}

static int ap_protocol(const uint8_t* alpn, size_t size) {
    return (size == sizeof("garden-ap/2") - 1 && !memcmp(alpn, "garden-ap/2", size))
        || (size == sizeof("garden-blob/2") - 1 && !memcmp(alpn, "garden-blob/2", size))
        || (size == sizeof("garden-info/1") - 1 && !memcmp(alpn, "garden-info/1", size));
}

static int handshake(ngtcp2_conn* t, void* user) {
    (void)t;
    struct connection*   c = user;
    const unsigned char* alpn = NULL;
    unsigned             len = 0;
    wolfSSL_get0_alpn_selected(c->tls, &alpn, &len);
    if (!c->name_matched || wolfSSL_get_verify_result(c->tls) != WOLFSSL_X509_V_OK
        || len != c->alpn_len || alpn == NULL || memcmp(alpn, c->alpn, len) != 0
        || (ap_protocol(alpn, len)
            && wolfSSL_get_negotiated_group(c->tls) != WOLFSSL_X25519MLKEM768))
    {
        c->verify_failed = 1;
        return NGTCP2_ERR_CALLBACK_FAILURE;
    }
    c->verified = 1;
    return 0;
}

static struct stream* available(struct connection* c, unsigned kind) {
    unsigned first = (kind & 1) * 4;
    for (unsigned i = first; i < first + 4; i++)
        if (!c->stream[i].used) {
            c->stream[i].tx = (struct send_ring){ c->stream[i].initial_tx, TX_QUEUE, 0 };
            return &c->stream[i];
        }
    return NULL;
}

/* RFC 9000 section 2.1 opens the lower streams as well. ngtcp2 1.26.0
 * calls stream_open and creates its stream object only for the named ID.
 * Use its conn_recv_stream allocation path for an implicit ID so the
 * caller can send before the peer sends a frame naming that stream. */
static int incoming(ngtcp2_conn* t, int64_t id, void* user) {
    struct connection* c = user;
    int64_t            last = id / 4;
    int                kind = id & 3;
    int64_t*           next = &c->peer_streams[kind / 2];
    if (id < 0 || !(id & 1) || last < *next || last - *next >= 4)
        return NGTCP2_ERR_CALLBACK_FAILURE;
    for (; *next <= last; (*next)++) {
        struct stream* s = available(c, kind);
        if (!s)
            return NGTCP2_ERR_CALLBACK_FAILURE;
        s->used = 1;
        s->id = 4 * *next + kind;
        if (s->id == id) {
            if (ngtcp2_conn_set_stream_user_data(t, id, s) != 0)
                return NGTCP2_ERR_CALLBACK_FAILURE;
        } else {
            if (ngtcp2_idtr_open(kind == 1 ? &t->bidi.idtr : &t->uni.idtr, s->id) != 0)
                return NGTCP2_ERR_CALLBACK_FAILURE;
            ngtcp2_strm* strm = ngtcp2_objalloc_strm_get(&t->strm_objalloc);
            if (!strm)
                return NGTCP2_ERR_CALLBACK_FAILURE;
            /* init_stream frees its contents on failure. Return the object
             * to its pool; callback failure tears down this connection. */
            if (ngtcp2_conn_init_stream(t, strm, s->id, s) != 0) {
                ngtcp2_objalloc_strm_release(&t->strm_objalloc, strm);
                return NGTCP2_ERR_CALLBACK_FAILURE;
            }
        }
    }
    return 0;
}

static int receive(
    ngtcp2_conn*   t,
    uint32_t       flags,
    int64_t        id,
    uint64_t       offset,
    const uint8_t* bytes,
    size_t         len,
    void*          user,
    void*          stream) {
    (void)t;
    (void)id;
    (void)offset;
    (void)user;
    struct stream* s = stream;
    if (s == NULL || len > RX_WINDOW - s->received)
        return NGTCP2_ERR_CALLBACK_FAILURE;
    if (len) {
        size_t at = (s->rx_start + s->received) % RX_WINDOW;
        size_t first = RX_WINDOW - at < len ? RX_WINDOW - at : len;
        memcpy(s->rx + at, bytes, first);
        if (len > first)
            memcpy(s->rx, bytes + first, len - first);
    }
    s->received += len;
    if (flags & NGTCP2_STREAM_DATA_FLAG_FIN)
        s->rx_fin = 1;
    return 0;
}

static void release_ring(struct send_ring* r) {
    if (r->memory) {
        cell_cap_drop(r->memory);
        tx_mapped -= r->size;
    }
    *r = (struct send_ring){ 0 };
}

static int acknowledge(
    ngtcp2_conn* t, int64_t id, uint64_t offset, uint64_t len, void* user, void* stream) {
    (void)t;
    (void)id;
    (void)user;
    struct stream* s = stream;
    if (s == NULL || offset != s->acked || len > s->sent - s->acked)
        return NGTCP2_ERR_CALLBACK_FAILURE;
    s->acked += len;
    if (s->old.memory && s->acked >= s->old_end)
        release_ring(&s->old);
    return 0;
}

static int reset_received(
    ngtcp2_conn* t, int64_t id, uint64_t final, uint64_t error, void* user, void* stream) {
    (void)id;
    (void) final;
    (void)error;
    (void)user;
    struct stream* s = stream;
    if (s) {
        s->rx_reset = 1;
        ngtcp2_conn_extend_max_offset(t, s->received);
        s->received = 0;
    }
    return 0;
}

static int stop_received(ngtcp2_conn* t, int64_t id, uint64_t error, void* user, void* stream) {
    (void)t;
    (void)id;
    (void)error;
    (void)user;
    if (stream != NULL)
        ((struct stream*)stream)->tx_reset = 1;
    return 0;
}

static int stream_closed(
    ngtcp2_conn* t,
    uint32_t     flags,
    int64_t      id,
    uint64_t     rx,
    uint64_t     tx,
    void*        user,
    void*        stream) {
    (void)t;
    (void)id;
    (void)rx;
    (void)tx;
    (void)user;
    struct stream* s = stream;
    if (s != NULL) {
        s->closed = 1;
        if (flags & NGTCP2_STREAM_CLOSE2_FLAG_RX_APP_ERROR_CODE_SET)
            s->rx_reset = 1;
        if (flags & NGTCP2_STREAM_CLOSE2_FLAG_TX_APP_ERROR_CODE_SET)
            s->tx_reset = 1;
    }
    return 0;
}

static const ngtcp2_callbacks callbacks = {
    .client_initial = ngtcp2_crypto_client_initial_cb,
    .recv_crypto_data = ngtcp2_crypto_recv_crypto_data_cb,
    .encrypt = ngtcp2_crypto_encrypt_cb,
    .decrypt = ngtcp2_crypto_decrypt_cb,
    .hp_mask = ngtcp2_crypto_hp_mask_cb,
    .recv_retry = ngtcp2_crypto_recv_retry_cb,
    .update_key = ngtcp2_crypto_update_key_cb,
    .delete_crypto_aead_ctx = ngtcp2_crypto_delete_crypto_aead_ctx_cb,
    .delete_crypto_cipher_ctx = ngtcp2_crypto_delete_crypto_cipher_ctx_cb,
    .get_path_challenge_data2 = ngtcp2_crypto_get_path_challenge_data2_cb,
    .version_negotiation = ngtcp2_crypto_version_negotiation_cb,
    .rand = random_bytes,
    .get_new_connection_id2 = new_cid,
    .handshake_completed = handshake,
    .stream_open = incoming,
    .recv_stream_data = receive,
    .acked_stream_data_offset = acknowledge,
    .stream_reset = reset_received,
    .recv_stop_sending = stop_received,
    .stream_close2 = stream_closed
};

static int64_t respond(int64_t ep, unsigned op, unsigned status, const void* bytes, size_t n) {
    struct {
        struct quic_message msg;
        uint8_t             data[QUIC_DATA_MAX];
    } r = { .msg = { op, status } };
    if (op == QUIC_WAIT_RETRY || op == QUIC_CONNECT || op == QUIC_CONNECT_OPEN || op == QUIC_OPEN
        || op == QUIC_ACCEPT || op == QUIC_OPEN_UNI || op == QUIC_ACCEPT_UNI)
    {
        struct quic_offer offer = { .msg = { op, status } };
        return cell_msg_send(ep, &offer, sizeof offer, NULL, 0, SYS_MSG_NOW);
    }
    if (n)
        memcpy(r.data, bytes, n);
    return cell_msg_send(ep, &r, sizeof r.msg + n, NULL, 0, SYS_MSG_NOW);
}

/* A refused move leaves both ends here. On success the credit observes
 * the other holder's exit, even if it never sends a request. */
static int64_t give_endpoint(int64_t to, unsigned op) {
    int64_t other;
    int64_t ep = cell_channel_create(
        SYS_CHANNEL_DEPTH, DUPLEX | SYS_RIGHT_DELEGATE, DUPLEX | SYS_RIGHT_DELEGATE, &other);
    if (ep < 0) {
        (void)respond(to, op, QUIC_AGAIN, NULL, 0);
        return 0;
    }
    int64_t handles[2] = {
        cell_cap_clone(other, SYS_RIGHT_SEND | SYS_RIGHT_DELEGATE),
        cell_cap_clone(other, SYS_RIGHT_RECV | SYS_RIGHT_DELEGATE)
    };
    cell_cap_drop(other);
    struct quic_offer offer = { .msg = { op, QUIC_OK }, .send.tag = 1, .recv.tag = 1 };
    cell_msg_recv(ep, 1);
    if (handles[0] < 0 || handles[1] < 0
        || cell_msg_send(to, &offer, sizeof offer, handles, 2, SYS_MSG_NOW) < 0)
    {
        if (handles[0] >= 0)
            cell_cap_drop(handles[0]);
        if (handles[1] >= 0)
            cell_cap_drop(handles[1]);
        (void)respond(to, op, QUIC_AGAIN, NULL, 0);
        cell_cap_drop(ep);
        return 0;
    }
    return ep;
}

static void drop(int64_t* ep) {
    if (*ep) {
        cell_cap_drop(*ep);
        *ep = 0;
    }
}

static int datagrams(
    struct connection*       c,
    struct sys_udp_datagram* packets,
    const uint16_t*          lengths,
    unsigned                 count) {
    struct cell_send messages[TX_PACKETS];
    cell_assert(count > 0 && count <= TX_PACKETS);
    for (unsigned i = 0; i < count; i++) {
        struct sys_udp_datagram* d = &packets[i];
        d->kind = SYS_UDP_DATAGRAM;
        d->port = __builtin_bswap16(c->remote.sin_port);
        memcpy(d->address, &c->remote.sin_addr.s_addr, 4);
        messages[i].payload = d;
        messages[i].size = offsetof(struct sys_udp_datagram, data) + lengths[i];
    }
    cell_msg_send_batch(udp, messages, count);
    for (unsigned i = 0; i < count; i++) {
        /* A full socket drops that one datagram. ngtcp2 retains its stream
         * bytes for retransmission and runs its loss timer. */
        if (messages[i].result < 0 && messages[i].result != SYS_E_FULL)
            return -1;
    }
    return 0;
}

static void send_connection_close(struct connection* c, const ngtcp2_ccerr* error) {
    struct sys_udp_datagram d;
    ngtcp2_ssize            n = ngtcp2_conn_write_connection_close(
        c->transport, NULL, NULL, d.data, 1200, error, event_now());
    if (n > 0) {
        uint16_t len = (uint16_t)n;
        (void)datagrams(c, &d, &len, 1);
    }
}

static void finish_connection(struct connection* c, unsigned reason, int send_close) {
    if (c->transport && send_close) {
        ngtcp2_ccerr error;
        ngtcp2_ccerr_default(&error);
        if (reason != QUIC_OK)
            ngtcp2_ccerr_set_transport_error(&error, NGTCP2_INTERNAL_ERROR, NULL, 0);
        send_connection_close(c, &error);
    }
    if (c->reply)
        (void)respond(c->reply, c->connect_op, reason, NULL, 0);
    drop(&c->reply);
    drop(&c->endpoint);
    for (unsigned i = 0; i < STREAMS; i++)
        drop(&c->stream[i].endpoint);
    if (c->transport)
        ngtcp2_conn_del(c->transport);
    for (unsigned i = 0; i < STREAMS; i++) {
        release_ring(&c->stream[i].old);
        release_ring(&c->stream[i].tx);
    }
    if (c->tls)
        wolfSSL_free(c->tls);
    if (c->context)
        wolfSSL_CTX_free(c->context);
    memset(c, 0, sizeof *c);
}

static int start_tls(struct connection* c, const struct quic_connect* q, const uint8_t* name) {
    memcpy(c->name, name, q->name_len);
    c->name[q->name_len] = 0;
    const uint8_t* alpn = name + q->name_len;
    c->context = wolfSSL_CTX_new(wolfTLSv1_3_client_method());
    if (!c->context || ngtcp2_crypto_wolfssl_configure_client_context(c->context) != 0)
        return QUIC_LOST;
    wolfSSL_CTX_set_verify(c->context, WOLFSSL_VERIFY_PEER, verify_certificate);
    int ca_result = wolfSSL_CTX_load_verify_buffer(
        c->context, alpn + q->alpn_len, q->ca_len, WOLFSSL_FILETYPE_ASN1);
    if (ca_result != WOLFSSL_SUCCESS)
        return QUIC_VERIFY;
    c->tls = wolfSSL_new(c->context);
    if (!c->tls)
        return QUIC_LOST;
    /* Preserve the C provider's classical profile and its first P-256 share
     * on public origins. Enabling ML-KEM changes wolfSSL's library defaults. */
    int groups[] = {
        WOLFSSL_ECC_SECP521R1, WOLFSSL_ECC_SECP384R1, WOLFSSL_ECC_SECP256R1, WOLFSSL_ECC_SECP224R1
    };
    int    count = (int)(sizeof groups / sizeof groups[0]);
    word16 share = WOLFSSL_ECC_SECP256R1;
    if (ap_protocol(alpn, q->alpn_len)) {
        share = WOLFSSL_X25519MLKEM768;
        groups[0] = share;
        count = 1;
    }
    if (wolfSSL_set_groups(c->tls, groups, count) != WOLFSSL_SUCCESS
        || wolfSSL_UseKeyShare(c->tls, share) != WOLFSSL_SUCCESS)
        return QUIC_LOST;
    wolfSSL_SetCertCbCtx(c->tls, c);
    c->ref.get_conn = get_conn;
    c->ref.user_data = c;
    int app = wolfSSL_set_app_data(c->tls, &c->ref);
    int sni = wolfSSL_UseSNI(c->tls, WOLFSSL_SNI_HOST_NAME, c->name, q->name_len);
    if (app != WOLFSSL_SUCCESS || sni != WOLFSSL_SUCCESS) {
        return QUIC_VERIFY;
    }
    uint8_t wire_alpn[1 + QUIC_ALPN_MAX];
    wire_alpn[0] = (uint8_t)q->alpn_len;
    memcpy(wire_alpn + 1, alpn, q->alpn_len);
    if (wolfSSL_set_alpn_protos(c->tls, wire_alpn, q->alpn_len + 1) != WOLFSSL_SUCCESS)
        return QUIC_INVALID;
    c->alpn_len = q->alpn_len;
    memcpy(c->alpn, alpn, q->alpn_len);
    wolfSSL_set_connect_state(c->tls);
    wolfSSL_set_quic_transport_version(c->tls, 0x39);
    return QUIC_OK;
}

static int start_transport(struct connection* c, const struct quic_connect* q) {
    c->local.sin_family = NGTCP2_AF_INET;
    c->remote.sin_family = NGTCP2_AF_INET;
    c->remote.sin_port = __builtin_bswap16(q->port);
    memcpy(&c->remote.sin_addr.s_addr, q->address, 4);
    c->path.local = (ngtcp2_addr){ (ngtcp2_sockaddr*)&c->local, sizeof c->local };
    c->path.remote = (ngtcp2_addr){ (ngtcp2_sockaddr*)&c->remote, sizeof c->remote };
    ngtcp2_settings settings;
    ngtcp2_settings_default(&settings);
    settings.initial_ts = event_now();
    settings.handshake_timeout = 5 * NGTCP2_SECONDS;
    settings.max_tx_udp_payload_size = 1200;
    settings.no_pmtud = 1;
    ngtcp2_transport_params p;
    ngtcp2_transport_params_default(&p);
    p.initial_max_data = RX_WINDOW * STREAMS;
    p.initial_max_stream_data_bidi_local = p.initial_max_stream_data_bidi_remote = RX_WINDOW;
    p.initial_max_streams_bidi = 4;
    if (q->alpn_len == 2 && !memcmp(q->data + q->name_len, "h3", 2)) {
        p.initial_max_streams_bidi = 0;
        p.initial_max_stream_data_uni = RX_WINDOW;
        p.initial_max_streams_uni = 4;
    }
    p.max_idle_timeout = 30 * NGTCP2_SECONDS;
    p.max_udp_payload_size = SYS_UDP_MAX;
    p.disable_active_migration = 1;
    ngtcp2_cid dcid = { .datalen = CID_LEN }, scid = { .datalen = CID_LEN };
    if (quic_seed(dcid.data, CID_LEN) || quic_seed(scid.data, CID_LEN)
        || ngtcp2_conn_client_new(
               &c->transport,
               &dcid,
               &scid,
               &c->path,
               NGTCP2_PROTO_VER_V1,
               &callbacks,
               &settings,
               &p,
               NULL,
               c)
               != 0)
        return QUIC_LOST;
    ngtcp2_conn_set_tls_native_handle(c->transport, c->tls);
    return QUIC_OK;
}

static int valid_name(const uint8_t* name, size_t n) {
    size_t label = 0;
    for (size_t i = 0; i < n; i++) {
        uint8_t ch = name[i];
        if (ch == '.') {
            if (!label || name[i - 1] == '-')
                return 0;
            label = 0;
            continue;
        }
        if (!(ch >= 'A' && ch <= 'Z') && !(ch >= 'a' && ch <= 'z') && !(ch >= '0' && ch <= '9')
            && !(ch == '-' && label))
            return 0;
        if (++label > 63)
            return 0;
    }
    return label && name[n - 1] != '-';
}

static void discard_caps(const struct sys_event* e) {
    for (uint32_t i = 0; i < e->ncaps; i++)
        cell_cap_drop((int64_t)e->caps[i]);
}

static void connect_address(const struct quic_connect* q, int64_t reply) {
    unsigned op = q->msg.op;
    size_t   used = (size_t)q->name_len + q->alpn_len + q->ca_len;
    size_t   prefix =
        op == QUIC_CONNECT_OPEN ? (size_t)q->data[used] | (size_t)q->data[used + 1] << 8 : 0;
    for (unsigned i = 0; i < CONNECTIONS; i++) {
        struct connection* c = &connections[i];
        if (c->transport)
            continue;
        c->reply = reply;
        c->connect_op = op;
        c->prefix_len = prefix;
        if (prefix)
            memcpy(c->prefix, q->data + used + 34, prefix);
        int status = start_tls(c, q, q->data);
        if (status == QUIC_OK)
            status = start_transport(c, q);
        if (status != QUIC_OK)
            finish_connection(c, status, 0);
        return;
    }
    (void)respond(reply, op, QUIC_AGAIN, NULL, 0);
    drop(&reply);
    return;
}

/* Only resolution is shared. Each caller opens and verifies its own connection. */
static void dns_finish(const uint8_t ip[4]) {
    uint8_t name[QUIC_NAME_MAX];
    size_t  length = lookup.dials[0].request.name_len;
    memcpy(name, lookup.dials[0].request.data, length);
    unsigned waiting = 0;
    for (unsigned i = 0; i < lookup.count; i++) {
        struct dns_dial* dial = &lookup.dials[i];
        if (dial->request.name_len != length || !dns_same_name(dial->request.data, name, length)) {
            lookup.dials[waiting++] = *dial;
            continue;
        }
        if (ip) {
            memcpy(dial->request.address, ip, 4);
            connect_address(&dial->request, dial->reply);
        } else {
            (void)respond(dial->reply, dial->request.msg.op, QUIC_LOST, NULL, 0);
            drop(&dial->reply);
        }
    }
    lookup.count = waiting;
    lookup.expires = 0;
}

static void connect_request(const struct sys_event* e) {
    if (e->ncaps != 1) {
        discard_caps(e);
        return;
    }
    int64_t             reply = (int64_t)e->caps[0];
    unsigned            op = QUIC_CONNECT;
    struct quic_connect q;
    if (e->size != sizeof q)
        goto invalid;
    memcpy(&q, e->payload, sizeof q);
    if (q.msg.op == QUIC_WAIT_RETRY) {
        const struct quic_connect expected = { .msg.op = QUIC_WAIT_RETRY };
        if (memcmp(&q, &expected, sizeof expected))
            (void)respond(reply, QUIC_WAIT_RETRY, QUIC_INVALID, NULL, 0);
        else if (retry_clock)
            (void)respond(reply, QUIC_WAIT_RETRY, QUIC_AGAIN, NULL, 0);
        else
            retry_clock = give_endpoint(reply, QUIC_WAIT_RETRY);
        drop(&reply);
        return;
    }
    const uint8_t* name = q.data;
    size_t         used = (size_t)q.name_len + q.alpn_len + q.ca_len;
    size_t         prefix = 0;
    if (q.msg.op == QUIC_CONNECT_OPEN)
        op = QUIC_CONNECT_OPEN;
    if (q.msg.op != op || q.msg.status || !q.port || !q.ca_len || !q.alpn_len
        || q.alpn_len > QUIC_ALPN_MAX || q.name_len > QUIC_NAME_MAX || q.reply != 0
        || used > sizeof q.data || !valid_name(name, q.name_len))
        goto invalid;
    if (op == QUIC_CONNECT_OPEN) {
        if (sizeof q.data - used < 34)
            goto invalid;
        prefix = (size_t)q.data[used] | (size_t)q.data[used + 1] << 8;
        unsigned scope = 0;
        for (size_t i = used + 2; i < used + 34; i++)
            scope |= q.data[i];
        if (!scope || prefix == 0 || prefix > QUIC_PREFIX_MAX || prefix > sizeof q.data - used - 34)
            goto invalid;
        used += 34 + prefix;
    }
    for (size_t i = used; i < sizeof q.data; i++)
        if (q.data[i])
            goto invalid;
    const uint8_t zero[4] = { 0 };
    if (!memcmp(q.address, zero, 4)) {
        if (lookup.count < CONNECTIONS) {
            lookup.dials[lookup.count++] = (struct dns_dial){ .reply = reply, .request = q };
        } else {
            (void)respond(reply, op, QUIC_AGAIN, NULL, 0);
            drop(&reply);
        }
    } else
        connect_address(&q, reply);
    return;
invalid:
    (void)respond(reply, op, QUIC_INVALID, NULL, 0);
    drop(&reply);
}

/* After a restart the peer need not know our CID. RFC 9000 section 10.3.1
 * matches the UDP datagram tail even when the header cannot be decoded.
 * The single-path client uses the token for its current destination CID. */
static int matches_reset(ngtcp2_conn* t, const uint8_t* bytes, size_t n) {
    if (n < NGTCP2_MIN_STATELESS_RESET_RANDLEN + NGTCP2_STATELESS_RESET_TOKENLEN)
        return 0;
    ngtcp2_cid_token2 tokens[16];
    size_t            count = ngtcp2_conn_get_active_dcid3(t, NULL);
    if (count > sizeof tokens / sizeof tokens[0])
        return 0;
    ngtcp2_conn_get_active_dcid3(t, tokens);
    const uint8_t*    tail = bytes + n - NGTCP2_STATELESS_RESET_TOKENLEN;
    const ngtcp2_cid* current = ngtcp2_conn_get_dcid2(t);
    unsigned          match = 0;
    for (size_t i = 0; i < count; i++) {
        if (!ngtcp2_cid_eq(&tokens[i].cid, current))
            continue;
        unsigned diff = 0;
        for (size_t j = 0; j < NGTCP2_STATELESS_RESET_TOKENLEN; j++)
            diff |= tokens[i].token.data[j] ^ tail[j];
        match |= (diff == 0) & (tokens[i].token_present != 0);
    }
    return match != 0;
}

static void read_packet(struct connection* c, const uint8_t* bytes, size_t n) {
    int rv = ngtcp2_conn_read_pkt(c->transport, &c->path, NULL, bytes, n, event_now());
    if (rv < 0 && rv != NGTCP2_ERR_DISCARD_PKT) {
        int verify = c->verify_failed || (!c->verified && rv == NGTCP2_ERR_CRYPTO);
        finish_connection(
            c,
            verify ? QUIC_VERIFY : QUIC_LOST,
            rv != NGTCP2_ERR_DRAINING && rv != NGTCP2_ERR_IDLE_CLOSE);
    }
}

static void packet(const struct sys_event* e) {
    struct sys_udp_datagram d;
    size_t                  header = offsetof(struct sys_udp_datagram, data);
    if (e->size < header || e->size > sizeof d)
        return;
    memcpy(&d, e->payload, e->size);
    if (d.kind == SYS_UDP_TIMER) {
        struct sys_udp_timer timer;
        if (e->size == sizeof timer) {
            memcpy(&timer, e->payload, sizeof timer);
            if (timer.deadline_ns == armed)
                armed = 0;
        }
        return;
    }
    if (d.kind == SYS_UDP_ROUTE) {
        if (e->size == sizeof(struct sys_udp_route)) {
            memcpy(resolver, d.address, 4);
            routed = 1;
        }
        return;
    }
    if (d.kind != SYS_UDP_DATAGRAM)
        return;
    if (lookup.expires && d.port == 53 && !memcmp(resolver, d.address, 4)) {
        uint8_t         ip[4] = { 0 };
        enum dns_result result = dns_answer(d.data, e->size - header, ip);
        if (result == DNS_RETRY_PLAIN) {
            uint8_t id[2];
            if (quic_seed(id, sizeof id) == 0) {
                if (!memcmp(id, lookup.query, 2))
                    id[0] ^= 1;
                memcpy(lookup.query, id, 2);
                lookup.query[11] = 0;
                lookup.length -= sizeof dns_opt;
                lookup.retry = 0;
                return;
            }
        }
        if (result != DNS_IGNORE) {
            const uint8_t zero[4] = { 0 };
            dns_finish(result == DNS_ADDRESS && memcmp(ip, zero, 4) ? ip : NULL);
            return;
        }
    }
    ngtcp2_version_cid ids;
    size_t             n = e->size - header;
    int                decoded =
        ngtcp2_pkt_decode_version_cid(&ids, d.data, n, CID_LEN) == 0 && ids.dcidlen == CID_LEN;
    struct connection* reset = NULL;
    for (unsigned i = 0; i < CONNECTIONS; i++) {
        struct connection* c = &connections[i];
        if (!c->transport || c->remote.sin_port != __builtin_bswap16(d.port)
            || memcmp(d.address, &c->remote.sin_addr.s_addr, 4))
            continue;
        ngtcp2_cid scids[16];
        size_t     count = decoded ? ngtcp2_conn_get_scid2(c->transport, NULL) : 0;
        if (count > sizeof scids / sizeof scids[0])
            continue;
        if (count)
            ngtcp2_conn_get_scid2(c->transport, scids);
        for (size_t j = 0; j < count; j++) {
            if (scids[j].datalen == ids.dcidlen && !memcmp(scids[j].data, ids.dcid, ids.dcidlen)) {
                read_packet(c, d.data, n);
                return;
            }
        }
        if (matches_reset(c->transport, d.data, n))
            reset = c;
    }
    if (reset)
        finish_connection(reset, QUIC_LOST, 0);
}

static void release_stream(struct connection* c, struct stream* s) {
    if (s->used && s->detached && s->closed) {
        if ((s->id & 3) == 3)
            ngtcp2_conn_extend_max_streams_uni(c->transport, 1);
        else if ((s->id & 3) == 1)
            ngtcp2_conn_extend_max_streams_bidi(c->transport, 1);
        release_ring(&s->old);
        release_ring(&s->tx);
        memset(s, 0, sizeof *s);
    }
}

static void detach(struct connection* c, struct stream* s) {
    drop(&s->endpoint);
    ngtcp2_conn_extend_max_offset(c->transport, s->received);
    s->received = 0;
    s->detached = 1;
    if (!s->closed && ngtcp2_conn_shutdown_stream(c->transport, 0, s->id, 0) < 0) {
        finish_connection(c, QUIC_LOST, 1);
        return;
    }
    release_stream(c, s);
}

static struct stream* open_local_stream(struct connection* c, int uni) {
    struct stream* s = available(c, uni ? 2 : 0);
    if (!s)
        return NULL;
    int rv = uni ? ngtcp2_conn_open_uni_stream(c->transport, &s->id, s)
                 : ngtcp2_conn_open_bidi_stream(c->transport, &s->id, s);
    if (rv == NGTCP2_ERR_STREAM_ID_BLOCKED)
        return NULL;
    if (rv != 0) {
        finish_connection(c, QUIC_LOST, 1);
        return NULL;
    }
    s->used = 1;
    if (!uni && c->prefix_len) {
        // QUIC stream 0 belongs to CONNECT_OPEN until its first OPEN.
        memcpy(s->tx.bytes, c->prefix, c->prefix_len);
        s->written = c->prefix_len;
        memset(c->prefix, 0, c->prefix_len);
        c->prefix_len = 0;
        c->prefix_stream = s;
    }
    return s;
}

static void open_stream(struct connection* c, unsigned op) {
    struct stream* s = NULL;
    if (op == QUIC_OPEN || op == QUIC_OPEN_UNI) {
        s = op == QUIC_OPEN && c->prefix_stream
              ? c->prefix_stream
              : open_local_stream(c, op == QUIC_OPEN_UNI);
        if (!c->transport)
            return;
    } else {
        unsigned kind = op == QUIC_ACCEPT_UNI ? 3 : 1;
        for (unsigned i = 4; i < STREAMS; i++) {
            struct stream* p = &c->stream[i];
            if (p->used && (unsigned)(p->id & 3) == kind && !p->endpoint && !p->detached
                && (!s || p->id < s->id))
                s = p;
        }
    }
    if (!s) {
        if (op == QUIC_ACCEPT_UNI) {
            if (!c->accept_deadline) {
                c->accept_deadline = deadline_after_ms(200);
                return;
            }
            if (!deadline_reached(c->accept_deadline))
                return;
            c->accept_deadline = 0;
        }
        (void)respond(c->endpoint, op, QUIC_AGAIN, NULL, 0);
        return;
    }
    c->accept_deadline = 0;
    s->endpoint = give_endpoint(c->endpoint, op);
    if (s == c->prefix_stream) {
        c->prefix_stream = NULL;
        if (!s->endpoint)
            finish_connection(c, QUIC_LOST, 1);
    } else if (!s->endpoint)
        detach(c, s);
}

/* ngtcp2 holds the original address of each transmitted byte through ACK.
 * Only the unsent suffix moves. The old mapping can go after its final ACK. */
static void grow_tx(struct stream* s) {
    size_t size = s->tx.size * 4;
    if (s->old.memory || size > TX_MAX || size > TX_BUDGET - tx_mapped
        || s->acked < s->retry_growth)
        return;
    int64_t  memory = cell_mem_create(size);
    uint8_t* bytes = memory < 0 ? NULL : cell_mem_map(memory, NULL);
    if (!bytes) {
        if (memory >= 0)
            cell_cap_drop(memory);
        s->retry_growth = s->acked + s->tx.size;
        return;
    }
    for (uint64_t at = s->sent; at < s->written;) {
        size_t off = at % s->tx.size;
        size_t n = s->tx.size - off;
        if (n > s->written - at)
            n = (size_t)(s->written - at);
        /* Each new ring is a multiple of the old ring. */
        memcpy(bytes + at % size, s->tx.bytes + off, n);
        at += n;
    }
    s->old = s->tx;
    s->old_end = s->sent;
    s->tx = (struct send_ring){ bytes, size, memory };
    tx_mapped += size;
    if (s->acked == s->old_end)
        release_ring(&s->old);
}

static unsigned write_stream(struct stream* s, const uint8_t* data, size_t len, int64_t memory) {
    if (len > TX_QUEUE - (s->written - s->sent))
        return QUIC_AGAIN;
    uint64_t held = s->written - s->acked;
    if (len > s->tx.size - held) {
        grow_tx(s);
        if (len > s->tx.size - held)
            return QUIC_AGAIN;
    }
    size_t off = s->written % s->tx.size;
    size_t first = s->tx.size - off < len ? s->tx.size - off : len;
    if (memory) {
        if (!cell_mem_copy(memory, 0, s->tx.bytes + off, (int64_t)first, SYS_RIGHT_READ)
            || (len > first
                && !cell_mem_copy(
                    memory, (int64_t)first, s->tx.bytes, (int64_t)(len - first), SYS_RIGHT_READ)))
            return QUIC_INVALID;
    } else {
        memcpy(s->tx.bytes + off, data, first);
        memcpy(s->tx.bytes, data + first, len - first);
    }
    s->written += len;
    return QUIC_OK;
}

static void stream_request(
    struct connection*  c,
    struct stream*      s,
    struct quic_message m,
    const uint8_t*      data,
    size_t              len,
    int64_t             memory) {
    unsigned status = QUIC_INVALID;
    if (s->read_deadline) {
        detach(c, s); /* two concurrent operations on this stream */
        return;
    }
    if (!m.status && (s->id & 3) != 2 && (m.op == QUIC_READ || m.op == QUIC_WAIT_READ) && !len) {
        if (s->rx_reset)
            status = QUIC_STREAM_RESET;
        else if (s->received) {
            size_t n = s->received > QUIC_DATA_MAX ? QUIC_DATA_MAX : s->received;
            if (n > RX_WINDOW - s->rx_start)
                n = RX_WINDOW - s->rx_start;
            if (respond(s->endpoint, m.op, QUIC_OK, s->rx + s->rx_start, n) < 0) {
                detach(c, s);
                return;
            }
            s->received -= n;
            s->rx_start = (s->rx_start + n) % RX_WINDOW;
            if (ngtcp2_conn_extend_max_stream_offset(c->transport, s->id, n) < 0)
                finish_connection(c, QUIC_LOST, 1);
            else
                ngtcp2_conn_extend_max_offset(c->transport, n);
            return;
        } else if (m.op == QUIC_WAIT_READ && !s->rx_fin) {
            s->read_deadline = deadline_after_ms(200);
            return;
        } else
            status = s->rx_fin ? QUIC_EOF : QUIC_AGAIN;
    } else if (!m.status && (s->id & 3) != 3 && m.op == QUIC_WRITE && !len && !memory) {
        status = QUIC_OK;
    } else if (
        !m.status && (s->id & 3) != 3
        && ((m.op == QUIC_WRITE && len && len <= QUIC_DATA_MAX)
            || (m.op == QUIC_WRITE_MEMORY && memory && len == sizeof(uint32_t))))
    {
        uint32_t count = (uint32_t)len;
        if (memory)
            memcpy(&count, data, sizeof count);
        if (!count || count > QUIC_WRITE_WINDOW)
            status = QUIC_INVALID;
        else if (s->tx_reset)
            status = QUIC_STREAM_RESET;
        else if (s->tx_fin)
            status = QUIC_EOF;
        else
            status = write_stream(s, data, count, memory);
    } else if (!m.status && (s->id & 3) != 3 && m.op == QUIC_FIN && !len) {
        status = s->tx_reset ? QUIC_STREAM_RESET : QUIC_OK;
        s->tx_fin = 1;
    } else if (!m.status && m.op == QUIC_RESET && !len) {
        if (!s->closed && ngtcp2_conn_shutdown_stream(c->transport, 0, s->id, 0) < 0) {
            finish_connection(c, QUIC_LOST, 1);
            return;
        }
        status = QUIC_OK;
        ngtcp2_conn_extend_max_offset(c->transport, s->received);
        s->received = 0;
        s->tx_reset = s->rx_reset = 1;
    }
    if (respond(s->endpoint, m.op, status, NULL, 0) < 0)
        detach(c, s);
}

static void client_event(const struct sys_event* e) {
    int64_t             ep = (int64_t)e->endpoint;
    int                 closed = e->kind == SYS_EVENT_CLOSED;
    struct quic_message m = { 0, QUIC_INVALID };
    size_t              len = 0;
    int64_t             memory = 0;
    if (!closed && e->size >= sizeof m) {
        memcpy(&m, e->payload, sizeof m);
        len = e->size - sizeof m;
        if (e->ncaps) {
            if (m.op == QUIC_WRITE_MEMORY && e->ncaps == 1 && len == sizeof(uint32_t))
                memory = (int64_t)e->caps[0];
            else
                m.status = QUIC_INVALID;
        }
    }
    for (unsigned i = 0; i < CONNECTIONS; i++) {
        struct connection* c = &connections[i];
        if (!c->transport)
            continue;
        if (ep == c->endpoint) {
            if (closed)
                finish_connection(c, QUIC_OK, 1);
            else {
                cell_msg_recv(ep, 1);
                if (!m.status && !len
                    && (m.op == QUIC_OPEN || m.op == QUIC_ACCEPT || m.op == QUIC_OPEN_UNI
                        || m.op == QUIC_ACCEPT_UNI))
                    open_stream(c, m.op);
                else if (!m.status && m.op == QUIC_CLOSE && len == sizeof(uint64_t)) {
                    uint64_t code;
                    memcpy(&code, e->payload + sizeof m, sizeof code);
                    if (code < (UINT64_C(1) << 62)) {
                        ngtcp2_ccerr error;
                        ngtcp2_ccerr_set_application_error(&error, code, NULL, 0);
                        send_connection_close(c, &error);
                        finish_connection(c, QUIC_OK, 0);
                    } else
                        (void)respond(ep, m.op, QUIC_INVALID, NULL, 0);
                } else
                    (void)respond(ep, m.op, QUIC_INVALID, NULL, 0);
            }
            return;
        }
        for (unsigned j = 0; j < STREAMS; j++) {
            struct stream* s = &c->stream[j];
            if (!s->endpoint || ep != s->endpoint)
                continue;
            if (closed)
                detach(c, s);
            else {
                cell_msg_recv(ep, 1);
                stream_request(c, s, m, e->payload + sizeof m, len, memory);
            }
            return;
        }
    }
}

/* Keep every transmitted byte at its original address until ngtcp2 reports
 * it acknowledged. A blocked stream must still permit ACKs and other streams. */
static int transmit(struct connection* c, uint64_t ts) {
    size_t                  total = 0;
    unsigned                blocked = 0;
    size_t                  quantum = ngtcp2_conn_get_send_quantum2(c->transport);
    struct sys_udp_datagram packets[TX_PACKETS];
    uint16_t                lengths[TX_PACKETS];
    unsigned                pending = 0;
    for (unsigned turn = 0; turn < TX_PACKETS && total < quantum; turn++) {
        struct stream* s = NULL;
        for (unsigned i = 0; i < STREAMS; i++) {
            unsigned       k = c->cursor++ % STREAMS;
            struct stream* p = &c->stream[k];
            if (!(blocked & (1u << k)) && p->used && !p->closed && !p->detached && !p->tx_reset
                && (p->sent < p->written || (p->tx_fin && !p->fin_sent)))
            {
                s = p;
                break;
            }
        }
        ngtcp2_vec v[2];
        size_t     count = 0;
        unsigned   flags = 0;
        if (s) {
            size_t off = s->sent % s->tx.size;
            size_t left = (size_t)(s->written - s->sent);
            size_t first = s->tx.size - off < left ? s->tx.size - off : left;
            if (first)
                v[count++] = (ngtcp2_vec){ s->tx.bytes + off, first };
            if (left > first)
                v[count++] = (ngtcp2_vec){ s->tx.bytes, left - first };
            if (s->tx_fin)
                flags = NGTCP2_WRITE_STREAM_FLAG_FIN;
        }
        ngtcp2_ssize used = -1;
        ngtcp2_ssize n = ngtcp2_conn_writev_stream(
            c->transport,
            NULL,
            NULL,
            packets[pending].data,
            1200,
            &used,
            flags,
            s ? s->id : -1,
            v,
            count,
            ts);
        if (s
            && (n == NGTCP2_ERR_STREAM_DATA_BLOCKED || n == NGTCP2_ERR_STREAM_SHUT_WR
                || n == NGTCP2_ERR_STREAM_NOT_FOUND))
        {
            blocked |= 1u << (unsigned)(s - c->stream);
            continue;
        }
        if (n < 0) {
            if (pending)
                (void)datagrams(c, packets, lengths, pending);
            return -1;
        }
        if (n == 0)
            break;
        if (s && used >= 0) {
            s->sent += (uint64_t)used;
            if (s->tx_fin && s->sent == s->written)
                s->fin_sent = 1;
        }
        lengths[pending++] = (uint16_t)n;
        total += (size_t)n;
    }
    if (pending && datagrams(c, packets, lengths, pending) < 0)
        return -1;
    if (total)
        ngtcp2_conn_update_pkt_tx_time(c->transport, ts);
    return 0;
}

static int drive(void) {
    uint64_t next = UINT64_MAX;
    int      live = 0;
    for (unsigned i = 0; i < CONNECTIONS; i++) {
        struct connection* c = &connections[i];
        if (!c->transport)
            continue;
        uint64_t ts = event_now();
        if (ngtcp2_conn_get_expiry2(c->transport) <= ts) {
            int rv = ngtcp2_conn_handle_expiry(c->transport, ts);
            if (rv < 0) {
                finish_connection(c, QUIC_LOST, rv != NGTCP2_ERR_IDLE_CLOSE);
                continue;
            }
        }
        if (c->verified && c->prefix_len) {
            (void)open_local_stream(c, 0);
            if (!c->transport)
                continue;
        }
        /* A first flight written before the address is there is lost and
         * sent again a second later. Nothing is written until the UDP
         * device has a route. The handshake's timeout still runs above. */
        if (routed && transmit(c, ts) < 0) {
            finish_connection(c, QUIC_LOST, 1);
            continue;
        }
        if (c->verified && c->reply) {
            c->endpoint = give_endpoint(c->reply, c->connect_op);
            drop(&c->reply);
            if (!c->endpoint) {
                finish_connection(c, QUIC_LOST, 1);
                continue;
            }
        }
        if (c->accept_deadline) {
            open_stream(c, QUIC_ACCEPT_UNI);
            if (c->accept_deadline && c->accept_deadline < next)
                next = c->accept_deadline;
        }
        for (unsigned j = 0; j < STREAMS && c->transport; j++) {
            struct stream* s = &c->stream[j];
            if (s->endpoint && s->read_deadline) {
                if (s->received || s->rx_fin || s->rx_reset) {
                    s->read_deadline = 0;
                    stream_request(c, s, (struct quic_message){ QUIC_WAIT_READ, 0 }, NULL, 0, 0);
                } else if (deadline_reached(s->read_deadline)) {
                    s->read_deadline = 0;
                    if (respond(s->endpoint, QUIC_WAIT_READ, QUIC_AGAIN, NULL, 0) < 0)
                        detach(c, s);
                } else if (s->read_deadline < next)
                    next = s->read_deadline;
            }
            if (c->transport)
                release_stream(c, s);
        }
        if (!c->transport)
            continue;
        uint64_t expiry = ngtcp2_conn_get_expiry2(c->transport);
        if (expiry < next)
            next = expiry;
        live++;
    }
    if (lookup.expires && event_now() >= lookup.expires)
        dns_finish(NULL);
    while (lookup.count && !lookup.expires) {
        const struct sys_udp_route ask = { .kind = SYS_UDP_ROUTE };
        memset(lookup.query, 0, sizeof lookup.query);
        if (quic_seed(lookup.query, 2) == 0
            && cell_msg_send(udp, &ask, sizeof ask, NULL, 0, SYS_MSG_NOW) >= 0)
        {
            memset(resolver, 0, sizeof resolver);
            dns_begin(&lookup.dials[0].request, deadline_after_ms(5000));
        } else {
            dns_finish(NULL);
        }
    }
    if (lookup.count) {
        uint64_t                dns_now = event_now();
        struct sys_udp_datagram d = { .kind = SYS_UDP_DATAGRAM, .port = 53 };
        uint64_t                due = lookup.expires;
        if (memcmp(resolver, d.address, 4)) {
            if (dns_now >= lookup.retry) {
                memcpy(d.address, resolver, 4);
                memcpy(d.data, lookup.query, lookup.length);
                (void)cell_msg_send(
                    udp,
                    &d,
                    offsetof(struct sys_udp_datagram, data) + lookup.length,
                    NULL,
                    0,
                    SYS_MSG_NOW);
                lookup.retry = dns_now + NGTCP2_SECONDS;
            }
            if (due > lookup.retry)
                due = lookup.retry;
        }
        if (next > due)
            next = due;
        live++;
    }
    if (retry_due && deadline_reached(retry_due)) {
        retry_due = 0;
        const struct quic_offer expired = { .msg = { QUIC_WAIT_RETRY, QUIC_OK } };
        if (cell_msg_send(retry_clock, &expired, sizeof expired, NULL, 0, 0) < 0)
            drop(&retry_clock);
    }
    if (retry_due && retry_due < next)
        next = retry_due;
    if (retry_clock)
        live++;
    if (next == UINT64_MAX)
        next = 0;
    /* An earlier alarm or an already queued event brings us back to drive.
     * Arm before blocking, and cancel when the last deadline goes away. */
    int arm = next && (!armed || next < armed) && !cell_event_next();
    if (arm || (!next && armed)) {
        struct sys_udp_timer timer = { .kind = SYS_UDP_TIMER, .deadline_ns = next };
        if (cell_msg_send(udp, &timer, sizeof timer, NULL, 0, SYS_MSG_NOW) < 0)
            cell_exit(1);
        armed = next;
    }
    return live;
}

void cell_main(const struct sys_boot_info* boot) {
    if (!boot->boot_cap)
        cell_exit(1);
    const struct sys_event*  e = cell_event_wait();
    const struct quic_grants zero = { 0 };
    if (e->kind != SYS_EVENT_MESSAGE || e->endpoint != boot->boot_cap || e->size != sizeof zero
        || e->ncaps != 3 || memcmp(e->payload, &zero, sizeof zero) != 0)
        cell_exit(1);
    udp = (int64_t)e->caps[0];
    udp_recv = (int64_t)e->caps[1];
    service = (int64_t)e->caps[2];
    cell_event_done();
    if (wolfSSL_Init() != WOLFSSL_SUCCESS) {
        cell_write("quic: TLS initialization failed\n", 32);
        cell_exit(1);
    }
    const struct sys_udp_route ask = { .kind = SYS_UDP_ROUTE };
    if (cell_msg_send(udp, &ask, sizeof ask, NULL, 0, SYS_MSG_NOW) < 0) {
        cell_write("quic: the UDP device took no route question\n", 44);
        cell_exit(1);
    }
    cell_msg_recv(service, 1);
    for (;;) {
        const struct sys_event* e = cell_event_wait();
        begin_event();
        if (e->kind == SYS_EVENT_MESSAGE || e->kind == SYS_EVENT_CLOSED) {
            if (e->endpoint == (uint64_t)udp_recv) {
                if (e->kind == SYS_EVENT_CLOSED)
                    cell_exit(1);
                packet(e);
            } else if (retry_clock && e->endpoint == (uint64_t)retry_clock) {
                uint32_t ms = 0;
                if (e->kind == SYS_EVENT_MESSAGE && e->size == sizeof ms && !e->ncaps)
                    memcpy(&ms, e->payload, sizeof ms);
                discard_caps(e);
                if (!ms || ms > QUIC_RETRY_MS_MAX || retry_due) {
                    retry_due = 0;
                    drop(&retry_clock);
                } else {
                    retry_due = deadline_after_ms(ms);
                    cell_msg_recv(retry_clock, 1);
                }
            } else if (service && e->endpoint == (uint64_t)service) {
                if (e->kind == SYS_EVENT_CLOSED)
                    drop(&service);
                else {
                    cell_msg_recv(service, 1);
                    connect_request(e);
                }
            } else {
                client_event(e);
                discard_caps(e);
            }
        }
        cell_event_done();
        if (!drive() && !service) {
            wolfSSL_Cleanup();
            char report[100];
            int  n = snprintf(
                report,
                sizeof report,
                "quic: library heap peak %lu bytes, final %lu bytes\n",
                (unsigned long)quic_heap_peak(),
                (unsigned long)quic_heap_used());
            if (n > 0 && (size_t)n < sizeof report)
                cell_write(report, (size_t)n);
            cell_exit(0);
        }
    }
}
