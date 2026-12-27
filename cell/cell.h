/* cell/cell.h: the cell runtime API for apps. See docs/project.md section 4.
 *
 * Every pointer handed to the runtime is a plain pointer into the cell's RAM;
 * the identity map makes it the IPA that crosses to Bedrock.
 */
#ifndef CELL_H
#define CELL_H

#include <stdbool.h>
#include <stdint.h>

#include "cell/sync.h"
#include "cell/sys.h"
#include "lib/kv.h"
#include "lib/kvt.h"
#include "lib/kvts.h"

/* The three builtins the compiler may call in freestanding code, and apps
 * may too, with memcmp (cell/runtime/mem.c and cell/mem.c). The compiler also calls __udivti3
 * (cell/div.c) for a 128-bit division. */
void* memset(void* dst, int c, size_t n);
void* memcpy(void* restrict dst, const void* restrict src, size_t n);
void* memmove(void* dst, const void* src, size_t n);
int   memcmp(const void* a, const void* b, size_t n);

/* Call on the fixed native stack and erase its retired frames. */
uint8_t cell_scrub_call(uint8_t (*body)(void*), void* args);
void    cell_erase(void* data, size_t size);

/* One slot, one doorbell. Returns the slot's result (cell/sys.h). */
int64_t hcall(uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f);
/* The same with the slot's flags set: COMMIT's SYS_COMMIT_SYNC. */
int64_t hcall_flags(
    uint32_t op,
    uint32_t flags,
    uint64_t a,
    uint64_t b,
    uint64_t c,
    uint64_t d,
    uint64_t e,
    uint64_t f);

/* Enqueue without ringing. If the ring is full it rings first. */
void hcall_push(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f);

/* One doorbell for everything queued. Nothing queued, nothing rung. */
void hcall_flush(void);
/* Notify Bedrock after writing the submission ring directly. */
void cell_ring_doorbell(void);

/* SYS_OP_WRITE: n bytes to Bedrock's stdout, from RAM or from the high half. */
void           cell_write(const void* p, uint64_t n);
_Noreturn void cell_exit(int64_t code); /* SYS_OP_EXIT */
uint64_t       cell_ticks(void);        /* CNTVCT_EL0, with an isb before the read */
uint64_t       cell_time(void);         /* SYS_OP_TIME: the wall clock, ns since 1970 UTC */
/* The same, and the time zone in force then into *zone, in RAM: local
 * time is the result plus zone->utc_offset_s (docs/time.md). */
uint64_t cell_time_zone(struct sys_zone* zone);
uint64_t cell_ticks_per_second(void); /* CNTFRQ_EL0 */

/* Bedrock installs a Memory object's window with the capability's rights. Repeated
 * maps of one handle return the same address. On success info receives the
 * size and rights. An unavailable mapping returns NULL. */
int         cell_mem_copy(int64_t h, int64_t offset, uint8_t* data, int64_t size, uint32_t right);
int64_t     cell_mem_create(uint64_t size);
void*       cell_mem_map(int64_t handle, struct sys_mem_info* info);
const void* cell_mem_frozen(int64_t handle, struct sys_mem_info* info);

/* Where a program's count blob slots are (cell/assets.c): each slot's
 * bytes and their length, read-only and mapped until the cell ends, found
 * through assets, the Memory Bedrock gave the cell at its start (struct
 * sys_boot_info): the image's catalog, or a blob table whose objects the
 * cell opens. A slot the table places in a store record is NULL here, and
 * cell_blob_map maps it when the program first uses it, the record's Space
 * with no copy (cell_record_map): its extents are objects of the cell's
 * slot (cell/sys.h, SYS_ASSETS_MAX), which a cell that does not use it
 * does not pay. The cell exits with the error when a slot cannot be
 * mapped. */
void cell_blobs(
    uint64_t                     assets,
    const struct sys_asset_slot* slots,
    uint32_t                     count,
    const uint8_t**              bytes,
    uint64_t*                    length);
void cell_blob_map(uint32_t slot, const uint8_t** bytes, uint64_t* length);

/* The Display (docs/m4.md 2; cell/window.c), held by the cell that
 * compositor= names, which finds it as the capability in the first message
 * init sends on its boot endpoint, a struct sys_boot_message of kind
 * SYS_BOOT_DISPLAY.
 * cell_display_info: the mode and the last frame shown. cell_display_map:
 * frame buffer 0 or 1 in the window region, writable, its pages installed;
 * the address, or NULL when Bedrock refused. cell_display_present: the buffer
 * at the next vblank; the frame's number, or SYS_E_FULL while the previous
 * one is not on screen, which SYS_EVENT_FRAME announces. */
int64_t cell_display_info(int64_t handle, struct sys_display_info* info);
void*   cell_display_map(int64_t handle, uint32_t buffer, struct sys_mem_info* info);
int64_t cell_display_present(int64_t handle, uint32_t buffer);

/* Channels (docs/mailbox.md), each one hcall unless said; results as
 * cell/sys.h says. cell_channel_create: a Channel of depth 0 to
 * SYS_CHANNEL_DEPTH, endpoint 0's handle with rights0, endpoint 1's with
 * rights1 at *endpoint1. Each needs SEND or RECV and may add delegation.
 * cell_msg_send: size payload bytes and count handles (in RAM, at most
 * SYS_MSG_CAPS, distinct, none the endpoint) to the peer of endpoint;
 * the handles leave this cell for the receiver's; flags SYS_MSG_NOW and/or
 * SYS_MSG_ROOM or 0;
 * 0 when the send completed at once, the message's seq when it is
 * pending, which SYS_EVENT_TAKEN with that seq completes, or an error.
 * cell_msg_recv: request messages on endpoint. Push the pull so the next
 * cell_wait flushes it in the same doorbell and finds what it let in.
 * cell_cap_clone: a second handle to the same object with rights, a
 * subset allowed by the object kind. Requires DUPLICATE. cell_cap_drop: retires
 * the handle, its mappings with it; the last SEND or RECV on an endpoint
 * closes its direction, and a Cell's drop ends the cell. A negative handle,
 * which an event carries in place of a capability Bedrock refused the cell
 * (cell/sys.h, SYS_EVENT_MESSAGE), is none: its drop is 0, so that code
 * dropping a message's capabilities needs no case for it. */
int64_t cell_channel_create(uint64_t depth, uint32_t rights0, uint32_t rights1, int64_t* endpoint1);
int64_t cell_msg_send_attached(
    int64_t                      endpoint,
    const void*                  payload,
    uint64_t                     size,
    const struct sys_attachment* caps,
    uint64_t                     count,
    uint32_t                     flags);
int64_t cell_fork_attached(
    uint64_t                     entry,
    const void*                  payload,
    uint64_t                     size,
    const struct sys_attachment* caps,
    uint64_t                     count,
    const char*                  word);
int64_t cell_msg_send(
    int64_t        endpoint,
    const void*    payload,
    uint64_t       size,
    const int64_t* handles,
    uint64_t       count,
    uint32_t       flags);
void cell_msg_recv(int64_t endpoint, uint64_t credits);
/* cell_msg_send and cell_wait in one doorbell (docs/mailbox.md 3), for a
 * cell that sends and then waits for the answer: one exit where the two
 * calls are two. The send's result, as cell_msg_send's. After a send that
 * completed or is pending, at least one event is unread, as after
 * cell_wait; after a refused send the cell did not wait, and there may be
 * none. */
int64_t cell_msg_send_wait(
    int64_t        endpoint,
    const void*    payload,
    uint64_t       size,
    const int64_t* handles,
    uint64_t       count,
    uint32_t       flags);
/* The same with the attachments as cell_msg_send_attached takes them,
 * and, when pull is an endpoint, a pull of one credit on it between the
 * send and the WAIT, only on immediate send success
 * (SYS_RECV_IF_SENT). A sender that receives next asks for its answer in
 * the send's doorbell (docs/mailbox.md 4). A WAIT stopped no later than
 * until when it is not 0, as cell_wait_until's: then no event may be unread
 * after a send that was not refused. */
int64_t cell_msg_send_pull_wait(
    int64_t                      endpoint,
    const void*                  payload,
    uint64_t                     size,
    const struct sys_attachment* caps,
    uint64_t                     count,
    uint32_t                     flags,
    int64_t                      pull,
    uint64_t                     until);
int64_t cell_cap_clone(int64_t handle, uint32_t rights);
int64_t cell_cap_drop(int64_t handle);
/* CELL_FORK (docs/mailbox.md 6): a cell from this binary running cell_main
 * with boot->entry = entry, the payload and the handles its first message,
 * as cell_msg_send takes them; its Cell handle, WRITE, or an error. */
int64_t cell_fork(
    uint64_t entry, const void* payload, uint64_t size, const int64_t* handles, uint64_t count);
/* CELL_SPAWN of a child (cell/sys.h, struct sys_cell_spawn): main of the
 * catalog's program key under this cell, endpoint moved with rights as its
 * single argument, named by word under this cell's name, or NULL for the
 * program's own word or none, reading the count names at names through
 * this cell's store, or NULL and 0. Its Cell handle, WRITE and TRANSFER,
 * or an error, with nothing moved. */
int64_t cell_spawn(
    const struct sys_program_key* key,
    const char*                   word,
    const void*                   names,
    uint64_t                      count,
    int64_t                       endpoint,
    uint32_t                      rights);
/* Independent CELL_SPAWN. The label seeds descendants' table identities.
 * Only the first cell can open the corresponding heap and store by label.
 * TEMPORARY opens two anonymous roots. On failure neither handle is returned. */
int64_t cell_start_label(struct sys_cell_spawn* a, const void* label, uint64_t len);
int64_t cell_start_spaces(
    int64_t     instance,
    const void* label,
    uint64_t    len,
    uint32_t    kind,
    int64_t*    heap,
    int64_t*    store);
/* CELL_PAUSE (cell/sys.h, "Pausing a cell"): the cell a Cell handle names,
 * index 0, or with the Instance handle the cell of that index, paused (how
 * SYS_PAUSE) or resumed (SYS_RESUME): 0, 1 when it was so already, or an
 * error. */
int64_t cell_pause(int64_t handle, uint64_t index, uint64_t how);

/* Events (cell/sys.h, "Protocol"): messages for the cell arrive on its
 * completion queue, in send order, one page each, read in place.
 * cell_event_next: the oldest unread event, or NULL. cell_event_done:
 * releases the oldest unread event, so that Bedrock may reuse its page; the
 * pointer from cell_event_next is dead after it. cell_wait: stops the cell
 * until at least one unread event exists and returns how many there are;
 * 0, without stopping, when the latest MSG_SEND the program pushed into
 * the same doorbell was refused (cell/sys.h, SYS_OP_WAIT).
 * cell_wait_until: the same, stopped no later than deadline, a reading of
 * SYS_OP_CLOCK that is not 0: 0 when the clock reached it with no event
 * unread, at once for one already reached.
 * cell_wait_clock: wait as cell_wait_until does and return the reading
 * of SYS_OP_CLOCK immediately after the WAIT, including on an event.
 * cell_event_wait: the oldest unread event, waiting for one if needed.
 * cell_event_peek: the unread event k places behind the oldest, 0 being
 * the oldest, or NULL past the newest; nothing is released and the sync
 * Channel's batches are not applied, so it is for a reader that must see
 * an event behind one it cannot take yet (the language's spawn,
 * lang/crtbedrock.c). cell_event_remove: releases the unread event k places
 * behind the oldest, which must be there, the others keeping their order;
 * the pointers from cell_event_next and cell_event_peek are dead after it.
 * cell_event_head: the CQ's current head, to read before scanning it.
 * cell_wait_after: wait until the head differs from that reading or the
 * deadline is reached. Returns SYS_E_FULL if the unchanged CQ is full. */
const struct sys_event* cell_event_next(void);
void                    cell_event_done(void);
int64_t                 cell_wait(void);
int64_t                 cell_wait_until(uint64_t deadline);
int64_t                 cell_wait_clock(uint64_t deadline);
const struct sys_event* cell_event_wait(void);
const struct sys_event* cell_event_peek(uint32_t k);
void                    cell_event_remove(uint32_t k);
uint32_t                cell_event_head(void);
int64_t                 cell_wait_after(uint32_t head, uint64_t deadline);

/* The heap (docs/m2.md 1, 4; cell/heap.c): the cell's persistent space,
 * mapped at SYS_HEAP_VA before cell_main, block i at SYS_HEAP_VA + i *
 * SYS_BLOCK_SIZE in every cell and every run, so that pointers inside it
 * are plain pointers; its handle is boot->heap, READ and WRITE. No pointer
 * leaves the heap: other spaces are named from it by id. cell_root: the
 * root record, or NULL until one is recorded. cell_set_root: records p,
 * in the heap, as the root record when the heap has none, and returns the
 * root record: p, or the one a cell on the same heap recorded first; a
 * heap's root is recorded once. cell_palloc: size bytes of zeroed heap,
 * 16-byte aligned, growing the space by a block when it is full; nothing
 * is freed. Cells that share a heap may start, allocate and record a root
 * at once, as long as none grows the heap: a cell has the blocks mapped
 * that the heap had when it started, every block it had by the end of
 * the start when another cell allocated past them while it was starting,
 * and those it grew the heap by itself. When another has allocated past them since, the cell ends:
 * at an assertion when it allocates or asks for a root that starts there, at a data abort when it
 * follows a record's pointer there. What the cells do to the records is theirs to order. A commit
 * of the heap's handle makes what was written durable (cell_commit). */
void* cell_root(void);
void* cell_set_root(void* p);
void* cell_palloc(uint64_t size);

/* Spaces (docs/m2.md 4, 5; cell/space.c), each one hcall unless said;
 * results as cell/sys.h says. cell_space_create: a space of blocks blocks
 * with flags, owned by the space of the handle owner, which has WRITE,
 * its id written at id; its handle, READ and WRITE; new until a commit
 * names it, and gone if none does before its last handle is dropped
 * (docs/store_plan.md 13). cell_space_open: the handle of the space with
 * that id, through a handle of its owner, with that handle's rights; 0
 * for the owner is the replicator's alone. cell_space_map:
 * blocks [first, first + count) of the space at a run of slots the runtime
 * picks, with the handle's rights; the address, or NULL when no run is
 * free or Bedrock refused; the address is this cell's and this run's, so
 * nothing persistent may hold it. cell_space_grow: blocks more, the new
 * count. cell_space_close: every mapping the handle made is removed and
 * the handle dropped. cell_commit: count handles, each with WRITE, in one
 * transaction, with SYS_COMMIT_SYNC or 0; the generation now current. The
 * arrays cross to Bedrock, so they are in RAM, not in the heap. */
int64_t cell_space_create(int64_t owner, uint64_t blocks, uint64_t flags, uint64_t id[2]);
int64_t cell_space_prepare(const void* block);
int64_t cell_space_open(int64_t owner, const uint64_t id[2]);
void*   cell_space_map(int64_t handle, uint64_t first, uint64_t count);
int64_t cell_space_grow(int64_t handle, uint64_t blocks);
int64_t cell_space_discard(int64_t handle, const struct sys_block_range* ranges, uint32_t count);
int64_t cell_space_close(int64_t handle);
int64_t cell_commit_delete(
    const int64_t* handles,
    uint64_t       count,
    const int64_t* deletes,
    uint64_t       delete_count,
    uint32_t       flags);
int64_t cell_commit(const int64_t* handles, uint64_t count, uint32_t flags);

/* A mapping that grows in place (docs/kv.md 5): cell_space_reserve takes a
 * run of count slots for the handle with no block in them yet, its
 * address, or 0 when no run is free; cell_space_map_at maps blocks
 * [first, first + count) of the space at va, inside a run reserved for
 * the handle, info (when not NULL) receiving Bedrock's report: 0, or Bedrock's
 * error. cell_space_unmap removes every block of the handle and frees its
 * slots, the handle kept; cell_space_close is that and the drop. */
uint64_t cell_space_reserve(int64_t handle, uint64_t count);
int64_t  cell_space_map_at(
    int64_t handle, uint64_t first, uint64_t count, uint64_t va, struct sys_space_info* info);
void cell_space_unmap(int64_t handle);
/* 64 extents of 16 MiB are a GiB mapped at once, the least block pool
 * (cell/sys.h, SYS_BLOCK_POOL_LEAST): a body the pool holds whole is read
 * again with no load. They are a quarter of a cell's windows. */
#define CELL_EXTENTS_OPEN_MAX 64
/* A program's blob slots (SYS_ASSETS_MAX, 60) and as many bodies again
 * that it maps through sys.fs, with a few to spare. */
#define CELL_EXTENT_RUNS_MAX 128
/* A body kept as count spaces side by side, each of each blocks and the
 * body blocks long in all, the last space's blocks past it left out: a
 * run of addresses in the extent range (cell/sys.h, SYS_EXTENT_VA), at
 * *va, that lasts until the cell ends. Nothing is opened or mapped here.
 * A touch of an extent that is not open opens its space, whose id is the
 * two words at ids[2 * i], under owner, and maps its blocks with owner's
 * rights, in the fault handler. With CELL_EXTENTS_OPEN_MAX open, over
 * every such body, the extent opened longest ago is closed first, and
 * its blocks leave the block pool with their last window. So is it when
 * Bedrock has no object or window left for one more and two or more are open.
 * So a body of any length takes at most that many objects, and that many
 * times each windows.
 * ids is read at every such touch and must be memory that never faults,
 * cell RAM or a mapped Memory object, and stay. The id of a body of one
 * space is copied. An extent Bedrock will not open or map, or one that is not
 * each blocks, ends the cell at the touch with a line that says which,
 * then the fault record. 0, or SYS_E_FULL with CELL_EXTENT_RUNS_MAX
 * bodies kept or no run of addresses left. */
int64_t cell_space_extents(
    int64_t         owner,
    const uint64_t* ids,
    uint64_t        count,
    uint64_t        each,
    uint64_t        blocks,
    uint64_t*       va);
/* Reserve a run for the declared range's authenticated length. With first,
 * acquire and map the first verified chunk before committing its VA. id points
 * into the executable and remains valid for diagnostics on a failed touch. */
int64_t cell_space_pager(
    uint64_t object, const uint8_t id[32], uint64_t length, bool first, uint64_t* va);
/* The extent opened longest ago closed, as one more extent would close
 * it: true, or false with none open. For an object a mapping needs beside
 * its extents (cell/record.c, ids_kept), when the slot has none left. */
bool cell_space_extent_shed(void);
/* The same mapping at the committed revision (docs/kvr.md 2): read-only
 * whatever the handle's rights and pinned there; SYS_EVENT_REVISION on
 * the completion queue says when the space committed a newer one, which
 * a close of the handle, an open of the space by id and a map again
 * show. */
int64_t cell_space_snapshot_at(
    int64_t handle, uint64_t first, uint64_t count, uint64_t va, struct sys_space_info* info);

/* A prefix of a committed block on an unmapped handle. The block count
 * at that revision, or an error with dst unchanged. */
int64_t cell_space_read(int64_t handle, int64_t block, uint8_t* dst, int64_t size);

/* Synchronously replace whole consecutive blocks. The caller owns the
 * only live grant and must drop it on failure to abandon pending edits. */
int64_t cell_space_write(int64_t handle, int64_t block, const uint8_t* src, int64_t size);

/* A run that grows (docs/lang.md 3, "Persistent roots"; lang/croot.c, a
 * persistent root that is an object): cell_space_run reserves slots and,
 * after them, guard slots for the handle's space, maps its block 0 at the
 * first (info receives Bedrock's report) and keeps the run until released or the cell ends.
 * A later touch of a block of the run that has no mapping maps it, and
 * grows the space first when Bedrock says the block is past its end: an
 * EL0 fault handled on the task's alternate stack,
 * with one hcall to map a block of the space and, past its end, a refused
 * map, a grow or two and the map. A touch in the guard slots, or a block
 * Bedrock will not give, ends the cell with a line that begins with name and
 * says the limit, then the fault record. Returns 0 with *va the run's address;
 * SYS_E_FULL when CELL_RUNS_MAX runs are kept or no free run of slots is
 * that long; or Bedrock's error for the map, with nothing kept. */
/* At most 32 program roots keep permanent runs. Field handles share the
 * remaining descriptors, up to one transaction's worth of runs in all. */
#define CELL_RUNS_MAX SYS_TX_SPACES_MAX
int64_t cell_space_run(
    int64_t                handle,
    uint64_t               slots,
    uint64_t               guard,
    const char*            name,
    uint64_t               name_len,
    uint64_t*              va,
    struct sys_space_info* info);

/* Release a registered run and return its current block count. The handle
 * and any uncommitted data remain available to a later map or commit. */
uint64_t cell_space_run_unmap(int64_t handle);

/* A cached program's exact bytes, checked against hash. Returns frozen
 * READ | DUPLICATE Memory and sets size, or returns a negative error. */
int64_t cell_cached_program(const uint8_t hash[32], int64_t* size);
/* Number of slots satisfied by the frozen public catalog, or an error. */
int64_t cell_cached_assets(int64_t binary, int64_t size, int64_t assets, int64_t length);
int64_t cell_cached_selection(
    int64_t instance, const void* header, uint64_t bytes, const uint8_t boot[32]);

/* The key-value store (docs/kv.md; lib/kv.h; cell/kv.c). cell_kv_open
 * maps the space of handle whole at a run of KV_BLOCKS_MAX slots and opens
 * the store in it, s the app's own struct kv: 0, or SYS_E_FULL for no
 * run, SYS_E_INVALID for a space larger than a store, Bedrock's error for the
 * map, or kv_open's; the handle stays the app's. SYS_E_BUSY protects
 * the selected writer and the default Space's permanent writable view.
 * A caller can release a read-only snapshot with cell_space_unmap and
 * retain its handle. Close writable views with cell_kv_close. The store grows the
 * space by a block as it needs one. cell_kv_close, with no transaction
 * open: the mapping removed and the handle dropped. The store's
 * durability is cell_commit of its handle, with whatever belongs in the
 * same transaction. cell_kv_open_prepared checks write admission for
 * blank formatting and installs the check for subsequent KV writes. */
int64_t cell_kv_open_prepared(int64_t handle, struct kv* s);
int64_t cell_kv_open(int64_t handle, struct kv* s);
int64_t cell_kv_close(struct kv* s);
/* The store at its committed revision, for reading (docs/kvr.md 2): the
 * space mapped as a snapshot and opened read-only; cell_kv_open's errors,
 * KV_E_READONLY for a store never committed, and KV_E_BUSY when a commit
 * landed between the snapshot's two maps, after which the caller closes
 * or reuses the handle. info, when supplied, receives the selected id
 * and generation on success and for an empty store. cell_kv_close closes it. */
int64_t cell_kv_open_snapshot(int64_t handle, struct kv* s, struct sys_space_info* info);

/* The default store comes from the boot info. A direct starter supplies
 * its grant. Init selects the store by label, and fork= on the bare line
 * forks it with the heap. A named spawn gets its table. cell_store opens
 * and maps the store on first use. cell_store_handle returns the Space
 * handle to include in a commit. SYS_BINARY_ONE_WRITER reserves write
 * access to the selected store at start (docs/kv.md 5). */
struct kv* cell_store(void);
int64_t    cell_store_prepared(
    struct kv** result); /* checked writable meta page for private publication */
int64_t cell_store_handle(void);
/* A private, single-writer plain KV indexes immutable child spaces. An
 * empty key selects the unpublished stage for reads, or discards it at
 * finish. Read/hash return the record's logical length or an error. A
 * negative mount handle, SYS_E_FULL where Bedrock refused the cell the
 * capability (cell/sys.h, SYS_EVENT_MESSAGE), is the mount's answer. */
int64_t cell_record_mount(int64_t handle);
int64_t cell_record_edit(int64_t slot, int64_t off, const uint8_t* bytes, int64_t size);
int64_t cell_record_edit_read(int64_t slot, int64_t off, uint8_t* dst, int64_t size);
int64_t cell_record_adopt(int64_t slot, int64_t size);
int64_t cell_record_stage(int64_t size);
int64_t cell_record_write(int64_t offset, const uint8_t* src, int64_t size);
int64_t cell_record_read(
    const uint8_t* key, int64_t key_size, int64_t offset, uint8_t* dst, int64_t size);
int64_t cell_record_hash(
    const uint8_t* key, int64_t key_size, int64_t offset, int64_t size, uint8_t out[32]);
int64_t cell_record_hash_step(
    int64_t        slot,
    const uint8_t* key,
    int64_t        key_size,
    int64_t        offset,
    int64_t        size,
    uint8_t*       state,
    int64_t        state_size);
int64_t cell_record_finish(const uint8_t* key, int64_t key_size, uint32_t flags);
int64_t cell_record_retry(int64_t enable);
int64_t cell_record_drop(const uint8_t* key, int64_t size);
/* A retained record handed to another cell to map, with no copy made.
 * cell_record_grant: a capability to the Space of the record the 32-byte
 * key names, with READ and TRANSFER alone, and at size the index entry's
 * size, negative for an extent manifest; or a negative error. It is the
 * caller's to send. cell_record_map, in the cell that received it: the
 * record's bytes from byte 64 on (RECORD_PREFIX, where a blob's payload
 * starts) at one run of addresses, read-only and live, so that Bedrock loads
 * a block at its first touch and every cell that maps it shares the unit
 * (cell/sys.h, SYS_OP_SPACE_MAP); their address at bytes, and how many
 * they are. A record in one Space is mapped in a run of slots here. One
 * kept as extents has its run in the extent range, and each extent is
 * opened at its first touch (cell_space_extents). The mapping lasts until
 * the cell ends: the call takes the capability. SYS_E_FULL when the cell
 * has no run of slots, or of the extent range, that long, or no object
 * left for the extents' ids once it has closed every extent it had open,
 * SYS_E_BOUNDS for a size with no byte past the prefix, SYS_E_IO for a
 * manifest that cannot be read, KV_E_NOTFOUND for a record with a hole,
 * an extent never written, and KV_E_FORMAT for a Space that is not the
 * record size says; the capability is dropped then, with nothing left
 * mapped. A negative space, SYS_E_FULL where Bedrock refused the cell the
 * capability for want of an object of its share (cell/sys.h,
 * SYS_EVENT_MESSAGE), is the answer as it is. */
int64_t cell_record_grant(const uint8_t* key, int64_t key_size, int64_t* size);
int64_t cell_record_map(int64_t space, int64_t size, const uint8_t** bytes);
void    cell_store_id(uint64_t id[2]); /* its space's id, which names the store */
/* The sync Channel (docs/kvr.md 5, cell/sync.h): with a replicator in the
 * Garden, batches of another Garden's entries arrive on it, and the
 * runtime applies each between the program's turns, in cell_event_next
 * and cell_event_wait: by last writer wins into the selected store's
 * tree, the store committed alone, the batch acknowledged, and the APPLY
 * message then handed to the program as it is, a message on
 * cell_sync_endpoint(), so that a program showing its store may refresh.
 * A batch that arrives while the program holds the store's writer is
 * applied at a later call, with no notice. The boot endpoint selects the
 * default store. cell_sync_endpoint returns 0 when no Channel is bound. */
int64_t cell_sync_endpoint(void);
/* Bind root 0 of an open writable KV and return the peer endpoint with SEND,
 * RECV and TRANSFER. The owner keeps the other end of the one-slot Channel.
 * Bind the default Space with cell_store(). A second writable view prevents
 * binding. If it grew the Space, reopen the shorter view before binding it.
 * Closing an explicit binding drops its batch Memory and cancels pending work.
 * Closing its KV also closes the binding. The default KV and boot binding live
 * until cell exit and return SYS_E_BUSY on close. Use cell_sync_close to detach
 * an explicit binding from the default KV. Closing without a binding returns
 * SYS_E_INVALID. Close removes unread sync messages from the CQ and can
 * invalidate pointers returned by cell_event_next/peek. */
int64_t cell_sync_bind(struct kv* store);
int64_t cell_sync_close(void);
/* Optional admission of a winning leaf in the current merge transaction.
 * A quota refusal skips just this leaf and sets the owner's Full ACK bit. */
typedef int64_t (*cell_sync_admit)(
    struct kvt*,
    int64_t,
    const uint8_t*,
    uint32_t,
    const struct kvt_entry*,
    const struct kvt_entry*);
void cell_sync_set_admit(cell_sync_admit admit);

/* A selected private child tree. Open writes its new ID on creation.
 * Publish that ID durably before flushing a newly created child. A zero
 * length write is a tombstone. Retirement deletes the whole Space. */
int64_t cell_replica_open(const uint8_t* logical, size_t ln, uint8_t* id, size_t size, int create);
int64_t cell_replica_publish(
    int64_t port, uint64_t generation, const uint8_t* logical, size_t size);
int64_t cell_replica_limits(const uint8_t* data, size_t size);
int64_t cell_replica_flush(void);
int64_t cell_replica_reclaim(struct kv* s);
int64_t cell_replica_retire(const uint8_t* id, size_t size);
int64_t cell_replica_read(const uint8_t* key, size_t kn, uint8_t* dst, size_t capacity);
int64_t cell_replica_write(const uint8_t* key, size_t kn, const uint8_t* value, size_t vn);
int64_t cell_replica_usage(const uint8_t* prefix, size_t len, int64_t* bytes);

/* Raw reads close immediately. Only a selected private child stays mapped. */
int64_t cell_replica_root(
    const uint8_t* id, size_t len, uint8_t* root, size_t cap, uint64_t* generation);
int64_t cell_replica_selected(int64_t grant, uint8_t* root, size_t cap);
bool    cell_replica_identify(int64_t grant, void* id);
void    cell_replica_unwatch(void);
bool    cell_replica_revision(int64_t handle);

/* One KVTS session per cell on a key set, a snapshot or an exclusive writer. */
int64_t cell_kvts_selected(int64_t grant, const uint8_t* id, size_t len, bool collect);
void    cell_kvts_cancel(void);
int64_t cell_kvts_snapshot(const uint8_t* id, size_t len, bool collect);
int64_t cell_kvts_pull(const uint8_t* id, size_t len);
int64_t cell_kvts_reset(const uint8_t* key, size_t len);
int64_t cell_kvts_insert(const uint8_t* key, size_t len);
int64_t cell_kvts_begin(bool pull);
int64_t cell_kvts_feed(const uint8_t* frame, size_t len);
int64_t cell_kvts_next(uint8_t* dst, size_t cap, int64_t* count);

/* The default store as a tree (docs/kvt.md 5): the hash key and replica
 * id kvt_init takes, the key from the store's space id, which names the
 * same binary's tree in every Garden, the replica id from the id and the
 * store's identity, which tells the Gardens apart. */
void cell_store_tree_key(uint8_t hash_key[SHA256_SIZE], uint64_t* replica_id);
/* The same for any space by id: what its owner would derive (docs/kvr.md 3). */
void cell_space_tree_key(const uint64_t id[2], uint8_t hash_key[SHA256_SIZE], uint64_t* replica_id);

/* Data stacks (docs/lang.md 3, docs/stacks.md; cell/stack.c). A program
 * declares how many it uses by defining cell_stack_count, 0 to
 * SYS_DATA_STACKS_MAX; the runtime's own definition is weak and 0. Stack k
 * is SYS_DATA_STACK_SIZE of address space at cell_stack_base(k), whose
 * pages come from the cell's pool. The runtime requests a range from Bedrock
 * on a miss and Linux services touches within it. The 2 GiB above it
 * are never mapped, and a touch there ends the cell with a fault record, as
 * does a touch in an undeclared stack. cell_stack_trim: unmaps every page
 * of stack k above top, a byte offset from the base (the page holding byte
 * top - 1 stays; 0 unmaps all), and gives the pages back to the pool.
 * cell_pool_free: the pages the pool has left. When the pool is empty, the
 * next touch of an unmapped page ends the cell with a line naming the
 * stack and the byte, then the fault record. */
extern const uint32_t cell_stack_count;
void*                 cell_stack_base(uint32_t k);
void                  cell_stack_trim(uint32_t k, uint64_t top);
/* Offer a coroutine stack whose value is dead for reclaim. Activate it when
 * the next value needs its base. It keeps the last value's first pages. */
void cell_stack_idle(uint32_t k);
/* One bit a stack, for a program whose values claim stacks as they need
 * them. cell_stack_used has the stacks that hold a value. The program alone
 * writes it. cell_stack_stale has the stacks whose next value needs
 * cell_stack_activate or cell_stack_held first. On any other it can write
 * at the base. cell_stack_offer_free offers the pages of the stacks that
 * hold no value. The program calls it when it gives back a stale stack,
 * every wait calls it, and so does the pool before it asks for RAM. */
extern uint64_t cell_stack_used;
extern uint64_t cell_stack_stale;
void            cell_stack_offer_free(void);
/* The next value has a fixed part of size bytes. What the last one left
 * past that part and CELL_STACK_WARM more stays on offer, so a write that
 * could go farther claims its exclusive end first. A value whose writers do
 * not claim takes cell_stack_held, which unmaps those pages instead, but
 * keeps up to half of CELL_STACK_WARM at the start of the stack's second
 * half, where a buffer has what its elements' slices hold. One that takes
 * over a stack in use calls cell_stack_withdraw, which unmaps what is on
 * offer and keeps the rest. */
#define CELL_STACK_WARM (16 * SYS_PAGE_SIZE)
void* cell_stack_activate(uint32_t k, uint64_t size);
void* cell_stack_held(uint32_t k, uint64_t size);
void  cell_stack_withdraw(uint32_t k);
void  cell_stack_claim(const void* end);

/* For a write of size bytes at start, which need not be the stack's first
 * byte: claim its end unless that is in the pages that every value keeps. */
static inline void cell_stack_claim_write(const void* start, uint64_t size) {
    uint64_t end = (uintptr_t)start + size;
    if ((end - 1) % SYS_DATA_STACK_STRIDE >= CELL_STACK_WARM) {
        cell_stack_claim((const void*)(uintptr_t)end);
    }
}

uint64_t cell_pool_free(void);
/* pages contiguous pages of the pool, zero and committed, which the cell
 * keeps for its life and never gives back: the coroutine frames lang
 * emits (lang/crt.c). NULL when the pool has no such run, or Bedrock refused
 * a unit of RAM for it, after which the cell must end. */
void* cell_pool_run(uint32_t pages);

/* Every app defines this. Runs once after the runtime is up; if it returns
 * the cell exits with code 0. */
void cell_main(const struct sys_boot_info* boot);

/* Where a cell's start ends (cell/sys.h, SYS_OP_CELL_READY). With
 * cell_starts_itself 0, the runtime's weak definition, cell/start.S calls
 * cell_ready once cell_init is done, before cell_main. A program whose
 * start goes on in its cell_main defines it 1 and calls cell_ready
 * itself before its entry runs: the C the compiler emits does, after its
 * persistent roots and its globals' initializers (lang/emit.c). */
extern const uint32_t cell_starts_itself;
void                  cell_ready(void);

/* Entry and signal handling. The trusted launcher has already supplied the
 * native stack, initial mappings and the saved registers at fault entry. */
void cell_init(const struct sys_boot_info* boot);
void cell_handle_fault(const struct sys_fault* fault);
/* Selects the fault handler's call slot and SPACE_MAP result buffer. */
extern volatile _Bool cell_handling_fault;
void                  cell_stack_init(void);
int64_t               cell_stack_fault(uint64_t far);
int64_t               cell_space_fault(uint64_t far, uint32_t write);
int64_t               cell_extent_fault(uint64_t far, uint32_t write);

extern int64_t cell_heap;
void           cell_heap_init(int64_t handle);
void           cell_store_init(int64_t handle, const uint64_t identity[2]);
/* Internal, between cell/hcall.c and cell/kv.c (docs/kvr.md 5): the sync
 * endpoint from the boot info; the oldest event, when it is the
 * runtime's: 0 for an event that is the program's, 1 for one the runtime
 * handled and the program sees too, 2 for one the runtime took; and the
 * batch deferred while the writer was open, applied when it is not. */
void cell_sync_init(int64_t handle);
int  cell_sync_event(const struct sys_event* e);
void cell_sync_idle(void);

/* Linux reports BRK as SIGTRAP. The launcher passes its record to this
 * binary's fault entry, which sends it to Bedrock. */
static inline void cell_assert(int ok) {
    if (!ok) {
        __asm__ volatile("brk #0");
    }
}

#endif /* CELL_H */
