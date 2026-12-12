/* M13 QUIC service. Each Channel has one request issuer. A CONNECT carries
 * a SEND capability to a fresh reply Channel, so callers may share the
 * service's SEND end. Connection and stream replies go to the requesting
 * endpoint. One outstanding reply per connection or stream. DRAIN and INTERRUPT
 * have no reply and may be sent while a receive operation is outstanding. */
#ifndef CELL_QUIC_H
#define CELL_QUIC_H

#include "cell/sys.h"
#include <stddef.h>
#include <stdint.h>

/* Private boot grant, matching std.quic.device.Grants in G. Three mandatory
 * handles in this order, represented by zero u64 slots in the payload. */
struct quic_grants {
    uint64_t udp_send, udp_recv, requests;
};
_Static_assert(sizeof(struct quic_grants) == 24, "QUIC provider grant layout");

enum quic_op {
    QUIC_CONNECT = 1,
    QUIC_OPEN,
    QUIC_ACCEPT,
    QUIC_WRITE,
    QUIC_READ,
    QUIC_FIN,
    QUIC_RESET,
    QUIC_WAIT_READ, /* READ with a 200 ms deadline for checking other local work */
    QUIC_CONNECT_OPEN,
    QUIC_CLOSE,      /* connection: little-endian u64 application error code, less than 2^62 */
    QUIC_WAIT_RETRY, /* reserve a private retry clock; arm with a little-endian u32 ms */
    QUIC_OPEN_UNI,
    QUIC_ACCEPT_UNI,  /* waits up to 200 ms for a peer unidirectional stream */
    QUIC_SEND_STATUS, /* observe the send direction without writing bytes */
    QUIC_DRAIN,       /* one-way: finish outstanding and future input waits on queued input */
    QUIC_INTERRUPT    /* one-way: wake this stream's outstanding WAIT_READ with AGAIN */
};

enum quic_status {
    QUIC_OK,
    QUIC_AGAIN,
    QUIC_EOF,
    QUIC_STREAM_RESET,
    QUIC_LOST,
    QUIC_VERIFY,
    QUIC_INVALID,
    QUIC_DRAINED /* no pending input after local DRAIN */
};

/* Every request starts with op and status zero. Every reply echoes op.
 * OPEN and ACCEPT return the stream's SEND and RECV capabilities on success. WRITE
 * accepts the entire nonempty suffix or returns AGAIN. READ has no suffix
 * and returns bytes, AGAIN, EOF or a terminal error. FIN closes local
 * writes only. RESET aborts the stream. Drop a capability to release it. */
struct quic_message {
    uint32_t op;
    uint32_t status;
};

#define QUIC_RETRY_MS_MAX 3200 /* selected-store reconnect ceiling */
#define QUIC_DATA_MAX     2048
#define QUIC_NAME_MAX     253
#define QUIC_ALPN_MAX     63
#define QUIC_PREFIX_MAX   256

/* Returned by CONNECT, CONNECT_OPEN, OPEN and ACCEPT. The successful response moves an
 * attenuated SEND and RECV handle, in that order. The optional slots are
 * tagged for G's cross-cell representation. Errors have two absent slots. */
struct quic_offer {
    struct quic_message msg;
    struct sys_cap_slot send, recv;
};

/* Numeric fields are little endian. address is four IPv4 octets, port
 * is host order. An all-zero address asks for a guest DNS lookup.
 * The data field starts with the DNS name (without NUL), ALPN token, and
 * trust anchor. A certificate anchor is DER. The G provider also accepts
 * "GRDNPIN1" followed by the 64-byte SHA-512 digest of the leaf's DER
 * ML-DSA-65 SubjectPublicKeyInfo. CONNECT_OPEN
 * appends a two-byte prefix length, 32 private cache-scope bytes, and the
 * replay-safe prefix. The first OPEN claims the stream bearing that prefix. */
struct quic_connect {
    struct quic_message msg;
    uint8_t             address[4];
    uint16_t            port;
    uint16_t            name_len;
    uint16_t            alpn_len;
    uint16_t            ca_len;
    uint8_t             data[3972]; /* rest zero */
    uint64_t            reply;      /* mandatory wchan slot, zero on wire */
};

_Static_assert(sizeof(struct quic_message) == 8, "QUIC message header");
_Static_assert(sizeof(struct quic_offer) == 40, "G offer layout");
_Static_assert(offsetof(struct quic_connect, reply) == 3992, "G reply handle slot");
_Static_assert(sizeof(struct quic_connect) == SYS_MSG_MAX, "one fixed-size G message");
#endif
