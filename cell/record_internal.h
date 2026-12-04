/* The private record index and its two local placements. */
#ifndef CELL_RECORD_INTERNAL_H
#define CELL_RECORD_INTERNAL_H
#include "cell/cell.h"

struct record_entry {
    uint64_t id[2];
    int64_t  size; /* positive: flat child; negative: extent manifest */
};
_Static_assert(sizeof(struct record_entry) == 24, "local record index entry");

#define RECORD_BASE_DRAFTS 18 /* sixteen writers, sequential seal and network ingress */
#define RECORD_SEAL_DRAFTS 16 /* one ciphertext companion per filesystem handle */
#define RECORD_DRAFTS      (RECORD_BASE_DRAFTS + RECORD_SEAL_DRAFTS)
#define RECORD_PREFIX      64
#define RECORD_PAGE_IDS    ((int64_t)SYS_BLOCK_SIZE / 16)
#define RECORD_HEADER_IDS  5 /* magic, length and descriptor occupy 80 bytes */
#define RECORD_BODY_MAX \
    (((int64_t)SYS_SPACE_BLOCKS_MAX * RECORD_PAGE_IDS - RECORD_HEADER_IDS) * RECORD_EXTENT_SIZE)
#define RECORD_LIMIT (RECORD_PREFIX + RECORD_BODY_MAX)

int64_t record_owner(void);
int64_t record_journal_id(uint64_t id[2]);
int64_t record_install_journal(const uint64_t id[2], int64_t handle);
int64_t record_index(
    const uint8_t              key[32],
    const struct record_entry* entry,
    int64_t                    child,
    int64_t                    journal,
    uint32_t                   flags);

struct record_window {
    int64_t  handle;
    uint64_t block;
    uint8_t* data;
};
int64_t record_block(struct record_window* w, uint64_t block, uint64_t expected_blocks);
void    record_close(struct record_window* w);

/* The parent owns every extent. The leading bytes stay in the manifest
 * so application payload offsets are aligned to extent boundaries. */
#define RECORD_EXTENT_BLOCKS 8
#define RECORD_EXTENT_SIZE   ((int64_t)SYS_BLOCK_SIZE * RECORD_EXTENT_BLOCKS)
struct record_manifest {
    uint8_t  magic[8];
    int64_t  size;
    uint8_t  prefix[RECORD_PREFIX];
    uint64_t ids[RECORD_PAGE_IDS - RECORD_HEADER_IDS][2];
};
_Static_assert(sizeof(struct record_manifest) <= SYS_BLOCK_SIZE, "manifest fits one block");

static inline uint64_t record_manifest_blocks(int64_t size) {
    uint64_t extents =
        size <= RECORD_PREFIX ? 0 : (uint64_t)(size - RECORD_PREFIX - 1) / RECORD_EXTENT_SIZE + 1;
    return (RECORD_HEADER_IDS + extents + RECORD_PAGE_IDS - 1) / RECORD_PAGE_IDS;
}

struct extent_reader {
    struct record_window window;
    struct record_window ids;
    int64_t              index;
};
int64_t record_extent_read(
    int64_t                       parent,
    const uint64_t                parent_id[2],
    uint64_t                      blocks,
    const struct record_manifest* m,
    struct extent_reader*         cursor,
    int64_t                       offset,
    int64_t                       size,
    uint8_t*                      dst,
    struct sha256*                hash);
void    record_recover(void);
int64_t record_draft_size(int slot);
int64_t record_draft_adopt(int slot, int64_t size);
int64_t record_draft_write(int slot, int64_t offset, const uint8_t* bytes, int64_t size);
int64_t record_draft_read(
    int slot, int64_t offset, int64_t size, uint8_t* dst, struct sha256* hash);
int64_t record_draft_finish(int slot, const uint8_t* key, int64_t size, uint32_t flags);
int64_t record_draft_drop(int slot, uint32_t flags);
#endif
