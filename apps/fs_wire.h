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
    uint64_t            client, number;
    uint8_t             data[256]; /* SHARE_*: the Blob ID in its first 32 bytes */
    struct sys_cap_slot memory;    /* SHARE_PUT and SHARE_EXPORT: the blob's bytes, READ */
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
/* src/std/fs.g. PUT keeps a public blob, EXPORT also uploads it, FETCH gets
 * one from the provider, MAP copies one the instance has and GRANT answers
 * with the Space it is in. */
enum { FSHARE_EXPORT = 35, FSHARE_FETCH = 36, FSHARE_MAP = 37, FSHARE_PUT = 38, FSHARE_GRANT = 39 };
/* std.fs.Status */
enum { FS_OK = 0, FS_MISSING = 1, FS_FULL = 4, FS_BUSY = 11 };
#endif
