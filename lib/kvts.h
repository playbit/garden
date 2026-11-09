/* lib/kvts.h: sync between Gardens (docs/kvts.md): a pull of one tree from
 * another over a byte stream, kvdb's protocol in Garden's bytes. Two
 * state machines without I/O: a puller, which asks for the sender's root
 * and the members of every node it cannot prove equal to its own and
 * merges the leaves it gets by last writer wins; and a server, which
 * answers from one read snapshot. The app moves the bytes: kvts_*_in
 * takes what the peer sent in any fragmentation, kvts_*_out gives what to
 * send. Everything a peer sends is untrusted: a bad frame ends the session
 * with an error, never a fault. Tier A. */
#ifndef LIB_KVTS_H
#define LIB_KVTS_H

#include "lib/kvt.h"

#define KVTS_VERSION 1
#define KVTS_HEADER  8 /* size, type, flags */
/* One leaf of the largest value and its framing, with room to spare. */
#define KVTS_FRAME_MAX (KVTS_HEADER + 1024 + KVT_KEY_MAX + KVT_HEADER + KVT_VALUE_MAX)
/* Branch members per MEMBERS frame: what a puller keeps per level while it
 * descends into them (docs/kvts.md 3). */
#define KVTS_MEMBERS_MAX 32

/* Frame types (docs/kvts.md 2). */
#define KVTS_PULL    1
#define KVTS_ROOT    2
#define KVTS_NODES   3
#define KVTS_MEMBERS 4
#define KVTS_LEAVES  5
#define KVTS_BYE     6
#define KVTS_ERROR   7
#define KVTS_NEXT    8 /* puller: the next frame of the stream in progress */
#define KVTS_MORE    0x1

/* ROOT's status. */
#define KVTS_SAME     1
#define KVTS_DIFFERS  2
#define KVTS_SNAPSHOT 3
#define KVTS_REFUSED  4

#define KVTS_E_KEY   (-80) /* the trees do not share the hash key, or the version differs */
#define KVTS_E_FRAME (-81) /* a frame malformed, out of order or out of place */
#define KVTS_E_PEER  (-82) /* the peer said ERROR */
#define KVTS_E_STATE (-83) /* a call out of order */

/* A session's state: WORKING while frames go back and forth. */
#define KVTS_WORKING 1
#define KVTS_DONE    2

/* A branch member kept by the puller: a node of the sender's at some level. */
struct kvts_member {
    uint32_t len;
    uint8_t  key[KVT_KEY_MAX];
    uint8_t  hash[SHA256_SIZE];
};

/* The puller's frame for a remote node whose members are arriving. */
struct kvts_frame {
    uint32_t           level;   /* the node's level; its members are one below */
    struct kvt_key     key;     /* the node's key */
    struct kvt_key     end;     /* its extent's end, exclusive; none for the key space's end */
    uint32_t           count;   /* members in hand */
    uint32_t           next;    /* the member to handle */
    uint32_t           more;    /* the sender has more members of this node */
    uint32_t           carried; /* the last member of the previous frame, its extent unknown then */
    struct kvts_member carry;
    struct kvts_member members[KVTS_MEMBERS_MAX];
};

/* Frames in and out: one of each, reassembled across the stream's pieces. */
struct kvts_io {
    uint8_t  in[KVTS_FRAME_MAX];
    uint8_t  out[KVTS_FRAME_MAX];
    uint32_t in_len;
    uint32_t out_len;
    uint32_t out_pos;
    uint64_t frames_in;
    uint64_t frames_out;
    uint64_t bytes_in;
    uint64_t bytes_out;
};

struct kvts_pull {
    struct kvt*       t;
    uint32_t          root;
    int64_t           reader; /* the committed tree, -1 for none */
    int64_t           writer; /* KV_WRITER while open, -1 otherwise */
    uint32_t          state;  /* KVTS_WORKING, KVTS_DONE, or an error */
    int64_t           error;
    uint32_t          expect;   /* the frame type awaited, 0 for none */
    uint32_t          had_tree; /* the root was a tree at begin */
    uint64_t          now_ms;
    uint64_t          replica_id;
    uint64_t          applied;
    uint8_t           my_key[SHA256_SIZE];
    uint8_t           my_root[SHA256_SIZE];
    uint64_t          my_clock;
    uint8_t           my_bf;
    uint32_t          my_levels;
    uint8_t           sender_key[SHA256_SIZE];
    uint8_t           sender_bf;
    uint32_t          sender_levels;
    uint64_t          sender_clock;
    uint32_t          depth;
    struct kvts_frame st[KVT_LEVELS_MAX + 1];
    struct kvts_io    io;
};

/* A stream the server has in progress: a chunk's members, or the snapshot.
 * The puller descends into a member before it has the chunk whole, so a
 * NODES during a stream pushes another; NEXT resumes the one on top. */
struct kvts_stream {
    uint32_t       level;    /* of the members being sent */
    uint32_t       waiting;  /* a frame went out with MORE: NEXT resumes it */
    uint32_t       snapshot; /* the stream is the snapshot: LEAVES */
    struct kvt_key end;      /* the chunk's end, none for the tree's end */
    struct kvt_key at;       /* the next member's key */
};

struct kvts_serve {
    struct kvt*        t;
    uint32_t           root;
    int64_t            reader;
    uint32_t           state;
    int64_t            error;
    uint32_t           depth; /* streams in progress */
    struct kvts_stream st[KVT_LEVELS_MAX + 1];
    struct kvt_info    info;
    struct kvts_io     io;
};

/* ---- The puller (docs/kvts.md 3) ------------------------------------------- */

/* A pull of root from the peer: the reader opened, PULL ready to go out.
 * replica_id is this side's, for a tree adopted from the sender. 0, or
 * KV_E_BUSY, the store's errors. */
int64_t kvts_pull_begin(
    struct kvts_pull* p, struct kvt* t, uint32_t root, uint64_t now_ms, uint64_t replica_id);
/* Bytes from the peer, any number: the walk runs as far as they allow.
 * 0, or the error that ended the session, which kvts_pull_status says too. */
int64_t kvts_pull_in(struct kvts_pull* p, const uint8_t* bytes, uint32_t len);
/* Bytes to send, as many as fit cap: their count, 0 when nothing is pending. */
uint32_t kvts_pull_out(struct kvts_pull* p, uint8_t* buf, uint32_t cap);
int64_t  kvts_pull_status(const struct kvts_pull* p);
/* The end: the transaction committed when the session is DONE, the count
 * applied; otherwise aborted, with the error. The reader is closed. */
int64_t kvts_pull_finish(struct kvts_pull* p);

/* ---- The server (docs/kvts.md 4) --------------------------------------------- */

int64_t  kvts_serve_begin(struct kvts_serve* s, struct kvt* t, uint32_t root);
int64_t  kvts_serve_in(struct kvts_serve* s, const uint8_t* bytes, uint32_t len);
uint32_t kvts_serve_out(struct kvts_serve* s, uint8_t* buf, uint32_t cap);
int64_t  kvts_serve_status(const struct kvts_serve* s);
int64_t  kvts_serve_end(struct kvts_serve* s);

#endif /* LIB_KVTS_H */
