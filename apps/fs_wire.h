/* std.fs's session records as C lays them out (src/std/fs.g, Request and
 * Reply): what the source cell and init send sys.fs for a public blob. */
#ifndef APPS_FS_WIRE_H
#define APPS_FS_WIRE_H
#include "cell/sys.h"
#include <stddef.h>

struct fs_token {
    uint64_t epoch[2], serial;
};
struct fs_message {
    int64_t             op;
    struct fs_token     file;
    int64_t             mode, offset, count;
    struct fs_token     expected, destination;
    uint8_t             filesystem[16];
    uint64_t            client, number; /* SHARE_WRITE, SHARE_PUT: number names the put */
    uint8_t             data[256];      /* SHARE_*: the Blob ID in its first 32 bytes */
    struct sys_cap_slot memory;         /* SHARE_WRITE: the piece's bytes, READ */
    uint64_t            path[2];
};
struct fs_result {
    uint32_t        status;
    struct fs_token file;
    uint8_t         filesystem[16];
    int64_t         id;
    struct fs_token revision;
    uint8_t         blob[32], descriptor[64];
};
/* A whole Reply. SHARE_GRANT's count is the size of the blob's record, as
 * cell_record_map takes it, and space the record's Space, the message's one
 * capability; neither for a blob of no bytes. */
struct fs_reply {
    struct fs_result    head;
    uint8_t             kind[264], alias[32];
    int64_t             parent, count;
    uint8_t             data[256];
    struct sys_cap_slot memory, space;
};
_Static_assert(sizeof(struct fs_message) == 424, "std.fs.Request fixed prefix");
_Static_assert(sizeof(struct fs_result) == 176, "std.fs.Reply through descriptor");
_Static_assert(
    sizeof(struct fs_reply) == 776 && offsetof(struct fs_reply, count) == 480
        && sizeof(struct fs_reply) <= SYS_MSG_MAX,
    "std.fs.Reply");
/* src/std/fs.g. WRITE takes a piece of a put and PUT seals it into a public
 * blob, EXPORT uploads one the instance has, FETCH gets one from the
 * provider, MAP copies a range of one and GRANT answers with the Space it
 * is in. RANGE takes a trusted range ID, offset and count. EXPORT_RANGE
 * takes a local public Blob ID and returns the retained range ID in blob. */
enum {
    FSHARE_EXPORT = 35,
    FSHARE_FETCH = 36,
    FSHARE_MAP = 37,
    FSHARE_PUT = 38,
    FSHARE_GRANT = 39,
    FSHARE_WRITE = 40,
    FSHARE_HOLDS = 41,
    FSHARE_RANGE = 42,
    FSHARE_EXPORT_RANGE = 43,
    FSHARE_INSTALL_RANGE = 44
};
/* INSTALL_RANGE mode: require all verified objects to be available locally. */
#define FS_CACHED_ONLY 1
/* EXPORT_RANGE mode: BUSY with a one-based retained object ordinal precedes the final reply. */
#define FS_EXPORT_PROGRESS 1
/* std.fs.WINDOW: the most bytes one MAP of a range copies. */
#define FS_WINDOW (UINT32_C(2) << 20)
/* std.fs.Status */
enum {
    FS_OK = 0,
    FS_MISSING = 1,
    FS_INVALID = 2,
    FS_CONFLICT = 3,
    FS_FULL = 4,
    FS_UNAVAILABLE = 10,
    FS_BUSY = 11
};
#endif
