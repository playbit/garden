/* cell/cell.h: the cell runtime API for apps. See docs/project.md section 4.
 *
 * Every pointer handed to the runtime is a plain pointer into the cell's RAM;
 * the identity map makes it the IPA that crosses to sv.
 */
#ifndef CELL_H
#define CELL_H

#include <stdint.h>

#include "cell/scene.h"
#include "cell/sync.h"
#include "cell/sys.h"
#include "lib/kv.h"
#include "lib/kvt.h"
#include "lib/kvts.h"

/* The three builtins the compiler may call in freestanding code, and apps
 * may too, with memcmp (cell/mem.c). */
void* memset(void* dst, int c, size_t n);
void* memcpy(void* restrict dst, const void* restrict src, size_t n);
void* memmove(void* dst, const void* src, size_t n);
int   memcmp(const void* a, const void* b, size_t n);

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

/* Enqueue without ringing. If the ring is full (1022 pending) it rings first. */
void hcall_push(
    uint32_t op, uint64_t a, uint64_t b, uint64_t c, uint64_t d, uint64_t e, uint64_t f);

/* One doorbell for everything queued. Nothing queued, nothing rung. */
void hcall_flush(void);

/* SYS_OP_WRITE: n bytes to sv's stdout, from RAM or from the high half. */
void           cell_write(const void* p, uint64_t n);
_Noreturn void cell_exit(int64_t code); /* SYS_OP_EXIT */
uint64_t       cell_ticks(void);        /* CNTVCT_EL0, with an isb before the read */
uint64_t       cell_time(void);         /* SYS_OP_TIME: the wall clock, ns since 1970 UTC */
/* The same, and the time zone in force then into *zone, in RAM: local
 * time is the result plus zone->utc_offset_s (docs/time.md). */
uint64_t cell_time_zone(struct sys_zone* zone);
uint64_t cell_ticks_per_second(void); /* CNTFRQ_EL0 */

/* Memory objects (docs/m1.md 2.2, 2.5; cell/mmu_window.c). cell_mem_create: a
 * Memory object of size bytes, a multiple of SYS_PAGE_SIZE; its handle, or
 * a negative SYS_E_* error. cell_mem_map: the object appears in the window
 * region with the capability's rights and its pages are installed; the
 * address, or NULL when sv refused the handle. A mapping's tables are
 * pages of the cell's page pool, one for each GiB of the window region it
 * reaches first and one for each 2 MiB it maps by pages: where the slot's
 * share or the machine has no room for the pool's next unit of RAM, the
 * cell ends at that page, as it does at a data stack's (cell/stack.c,
 * cell_pool_table), and NULL is for a pool with no page left at all. The
 * same handle maps to the same address every time. info, when not NULL, receives the
 * size and rights sv reported. */
int64_t cell_mem_create(uint64_t size);
void*   cell_mem_map(int64_t handle, struct sys_mem_info* info);

/* The Display (docs/m4.md 2; cell/mmu_window.c), held by the cell that
 * compositor= names, which finds it as the capability in the first message
 * init sends on its boot endpoint, a struct sys_boot_message of kind
 * SYS_BOOT_DISPLAY.
 * cell_display_info: the mode and the last frame shown. cell_display_map:
 * frame buffer 0 or 1 in the window region, writable, its pages installed;
 * the address, or NULL when sv refused. cell_display_present: the buffer
 * at the next vblank; the frame's number, or SYS_E_FULL while the previous
 * one is not on screen, which SYS_EVENT_FRAME announces. */
int64_t cell_display_info(int64_t handle, struct sys_display_info* info);
void*   cell_display_map(int64_t handle, uint32_t buffer, struct sys_mem_info* info);
int64_t cell_display_present(int64_t handle, uint32_t buffer);

/* Channels (docs/mailbox.md), each one hcall unless said; results as
 * cell/sys.h says. cell_channel_create: a Channel of depth 0 to
 * SYS_CHANNEL_DEPTH, endpoint 0's handle with rights0, endpoint 1's with
 * rights1 at *endpoint1, each a nonzero subset of SEND and RECV.
 * cell_msg_send: size payload bytes and count handles (in RAM, at most
 * SYS_MSG_CAPS, distinct, none the endpoint) to the peer of endpoint;
 * the handles leave this cell for the receiver's; flags SYS_MSG_NOW or 0;
 * 0 when the send completed at once, the message's seq when it is
 * pending, which SYS_EVENT_TAKEN with that seq completes, or an error.
 * cell_msg_recv: credits more messages the cell will take on endpoint,
 * from which it is counted there; pushed, not rung, so that the next
 * cell_wait flushes it in the same doorbell and finds what it let in.
 * cell_cap_clone: a second handle to the same object with rights, a
 * nonzero subset of the handle's without WRITE. cell_cap_drop: retires
 * the handle, its mappings with it; the last SEND or RECV on an endpoint
 * closes its direction, and a Cell's drop ends the cell. */
int64_t cell_channel_create(uint64_t depth, uint32_t rights0, uint32_t rights1, int64_t* endpoint1);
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
int64_t cell_cap_clone(int64_t handle, uint32_t rights);
int64_t cell_cap_drop(int64_t handle);
/* SPAWN (docs/mailbox.md 6): a cell from this binary running cell_main
 * with boot->entry = entry, the payload and the handles its first message,
 * as cell_msg_send takes them; its Cell handle, WRITE, or an error. */
int64_t cell_spawn(
    uint64_t entry, const void* payload, uint64_t size, const int64_t* handles, uint64_t count);
/* CELL_PAUSE (cell/sys.h, "Pausing a cell"): the cell a Cell handle names,
 * index 0, or with the System handle the cell of that index, paused (how
 * SYS_PAUSE) or resumed (SYS_RESUME): 0, 1 when it was so already, or an
 * error. */
int64_t cell_pause(int64_t handle, uint64_t index, uint64_t how);

/* Events (cell/sys.h, "Protocol"): messages for the cell arrive on its
 * completion queue, in send order, one page each, read in place.
 * cell_event_next: the oldest unread event, or NULL. cell_event_done:
 * releases the oldest unread event, so that sv may reuse its page; the
 * pointer from cell_event_next is dead after it. cell_wait: stops the cell
 * until at least one unread event exists and returns how many there are;
 * 0, without stopping, when the latest MSG_SEND the program pushed into
 * the same doorbell was refused (cell/sys.h, SYS_OP_WAIT).
 * cell_event_wait: the oldest unread event, waiting for one if needed.
 * cell_event_peek: the unread event k places behind the oldest, 0 being
 * the oldest, or NULL past the newest; nothing is released and the sync
 * Channel's batches are not applied, so it is for a reader that must see
 * an event behind one it cannot take yet (the language's spawn,
 * lang/crtsv.c). cell_event_remove: releases the unread event k places
 * behind the oldest, which must be there, the others keeping their order;
 * the pointers from cell_event_next and cell_event_peek are dead after it. */
const struct sys_event* cell_event_next(void);
void                    cell_event_done(void);
int64_t                 cell_wait(void);
const struct sys_event* cell_event_wait(void);
const struct sys_event* cell_event_peek(uint32_t k);
void                    cell_event_remove(uint32_t k);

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

/* Spaces (docs/m2.md 4, 5; cell/mmu_space.c), each one hcall unless said;
 * results as cell/sys.h says. cell_space_create: a space of blocks blocks
 * with flags, owned by the space of the handle owner, which has WRITE,
 * its id written at id; its handle, READ and WRITE; new until a commit
 * names it, and gone if none does before its last handle is dropped
 * (docs/store_plan.md 13). cell_space_open: the handle of the space with
 * that id, through a handle of its owner, with that handle's rights; 0
 * for the owner is the replicator's alone. cell_space_map:
 * blocks [first, first + count) of the space at a run of slots the runtime
 * picks, with the handle's rights; the address, or NULL when no run is
 * free or sv refused; the address is this cell's and this run's, so
 * nothing persistent may hold it. cell_space_grow: blocks more, the new
 * count. cell_space_close: every mapping the handle made is removed and
 * the handle dropped. cell_commit: count handles, each with WRITE, in one
 * transaction, with SYS_COMMIT_SYNC or 0; the generation now current. The
 * arrays cross to sv, so they are in RAM, not in the heap. */
int64_t cell_space_create(int64_t owner, uint64_t blocks, uint64_t flags, uint64_t id[2]);
int64_t cell_space_open(int64_t owner, const uint64_t id[2]);
void*   cell_space_map(int64_t handle, uint64_t first, uint64_t count);
int64_t cell_space_grow(int64_t handle, uint64_t blocks);
int64_t cell_space_close(int64_t handle);
int64_t cell_commit(const int64_t* handles, uint64_t count, uint32_t flags);

/* A mapping that grows in place (docs/kv.md 5): cell_space_reserve takes a
 * run of count slots for the handle with no block in them yet, its
 * address, or 0 when no run is free; cell_space_map_at maps blocks
 * [first, first + count) of the space at va, inside a run reserved for
 * the handle, info (when not NULL) receiving sv's report: 0, or sv's
 * error. cell_space_unmap removes every block of the handle and frees its
 * slots, the handle kept; cell_space_close is that and the drop. */
uint64_t cell_space_reserve(int64_t handle, uint64_t count);
int64_t  cell_space_map_at(
    int64_t handle, uint64_t first, uint64_t count, uint64_t va, struct sys_space_info* info);
void cell_space_unmap(int64_t handle);
/* The same mapping at the committed revision (docs/kvr.md 2): read-only
 * whatever the handle's rights and pinned there; SYS_EVENT_REVISION on
 * the completion queue says when the space committed a newer one, which
 * a close of the handle, an open of the space by id and a map again
 * show. */
int64_t cell_space_snapshot_at(
    int64_t handle, uint64_t first, uint64_t count, uint64_t va, struct sys_space_info* info);

/* A run that grows (docs/lang.md 3, "Persistent roots"; lang/croot.c, a
 * persistent root that is an object): cell_space_run reserves slots and,
 * after them, guard slots for the handle's space, maps its block 0 at the
 * first (info receives sv's report) and keeps the run for the cell's life.
 * A later touch of a block of the run that has no mapping maps it, and
 * grows the space first when sv says the block is past its end: a
 * stage-1 fault the runtime resolves inside the cell (cell/vectors.S),
 * with one hcall to map a block of the space and, past its end, a refused
 * map, a grow or two and the map. A touch in the guard slots, or a block
 * sv will not give, ends the cell with a line that begins with name and
 * says the limit, then the fault record. Returns 0 with *va the run's address;
 * SYS_E_FULL when CELL_RUNS_MAX runs are kept or no free run of slots is
 * that long; or sv's error for the map, with nothing kept. */
#define CELL_RUNS_MAX 32
int64_t cell_space_run(
    int64_t                handle,
    uint64_t               slots,
    uint64_t               guard,
    const char*            name,
    uint64_t               name_len,
    uint64_t*              va,
    struct sys_space_info* info);

/* The key-value store (docs/kv.md; lib/kv.h; cell/kv.c). cell_kv_open
 * maps the space of handle whole at a run of KV_BLOCKS_MAX slots and opens
 * the store in it, s the app's own struct kv: 0, or SYS_E_FULL for no
 * run, SYS_E_INVALID for a space larger than a store, sv's error for the
 * map, or kv_open's; the handle stays the app's. The store grows the
 * space by a block as it needs one. cell_kv_close, with no transaction
 * open: the mapping removed and the handle dropped. The store's
 * durability is cell_commit of its handle, with whatever belongs in the
 * same transaction. */
int64_t cell_kv_open(int64_t handle, struct kv* s);
int64_t cell_kv_close(struct kv* s);
/* The store at its committed revision, for reading (docs/kvr.md 2): the
 * space mapped as a snapshot and opened read-only; cell_kv_open's errors,
 * KV_E_READONLY for a store never committed, and KV_E_BUSY when a commit
 * landed between the snapshot's two maps, after which the caller closes
 * the handle, takes another, by its id through the owner or as a clone
 * of one it keeps, and calls again. cell_kv_close closes it. */
int64_t cell_kv_open_snapshot(int64_t handle, struct kv* s);

/* The cell's default store (docs/kv.md 5): the space sv names by the binary
 * as it names the heap, forked with it under fork=, given in the boot
 * info and mapped at the first call, which a cell that never stores
 * nothing never pays for. cell_store: the store, open; cell_store_handle:
 * its space's handle, for cell_commit with whatever belongs in the same
 * transaction. Two cells of one binary share it, as they share the heap,
 * under the same single-writer convention (docs/m2.md 1), unless the binary
 * says that its store has one writer, which sv then holds every start of
 * it to (cell/sys.h, SYS_BINARY_ONE_WRITER; docs/kv.md 5). */
struct kv* cell_store(void);
int64_t    cell_store_handle(void);
void       cell_store_id(uint64_t id[2]); /* its space's id, which names the store */
/* The sync Channel (docs/kvr.md 5, cell/sync.h): with a replicator in the
 * Garden, batches of another Garden's entries arrive on it, and the
 * runtime applies each between the program's turns, in cell_event_next
 * and cell_event_wait: by last writer wins into the default store's
 * tree, the store committed alone, the batch acknowledged, and the APPLY
 * message then handed to the program as it is, a message on
 * cell_sync_endpoint(), so that a program showing its store may refresh.
 * A batch that arrives while the program holds the store's writer is
 * applied at a later call, with no notice. 0 without a replicator. */
int64_t cell_sync_endpoint(void);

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
 * pages the runtime maps from the page pool at the first touch, inside the
 * cell, so a program writes anywhere in it with no call; the 2 GiB above it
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
uint64_t              cell_pool_free(void);

/* Every app defines this. Runs once after the runtime is up; if it returns
 * the cell exits with code 0. */
void cell_main(const struct sys_boot_info* boot);

/* Where a cell's start ends (cell/sys.h, SYS_OP_STARTED). With
 * cell_starts_itself 0, the runtime's weak definition, cell/start.S calls
 * cell_started once cell_init is done, before cell_main. A program whose
 * start goes on in its cell_main defines it 1 and calls cell_started
 * itself before its entry runs: the C the compiler emits does, after its
 * persistent roots and its globals' initializers (lang/emit.c). */
extern const uint32_t cell_starts_itself;
void                  cell_started(void);

/* Internal, called from cell/start.S and cell/vectors.S. cell_fault_depth
 * is nonzero while the fault path or the page-in runs, so that a fault in
 * either takes the last resort of cell/vectors.S. */
void            cell_init(const struct sys_boot_info* boot);
_Noreturn void  cell_fault(const struct sys_fault* fault);
extern uint32_t cell_fault_depth;

/* Internal, between cell/hcall.c, cell/vectors.S and cell/stack.c: the
 * pool filled at init, and the page-in for a translation fault at far
 * inside a declared stack's usable 2 GiB, which returns 0 with the page
 * mapped or 1 when the pool is empty, the message written. */
void    cell_stack_init(void);
int64_t cell_stack_fault(uint64_t far);
/* Internal, between cell/stack.c and cell/mmu_window.c: a zero page of the
 * page pool for a table of the window region, never given back; 0 when
 * the pool has none. */
uint64_t cell_pool_table(void);
/* Internal, between cell/stack.c, cell/vectors.S and cell/hcall.c: the
 * stack's address the page-in is paging in, 0 while it is not; and the
 * line a refused unit of RAM gives a stack before its fault record
 * (cell/stack.c). */
extern uint64_t cell_paging_far;
void            cell_stack_refused(const struct sys_fault* fault);
/* Internal, between cell/vectors.S and cell/mmu_space.c: the map, after a
 * grow when it is past the space's end, of the block a translation fault
 * at far found unmapped in the slots; 0 with the block mapped, 1 when far
 * is no run's or the run cannot have the block, its line written. */
int64_t cell_space_fault(uint64_t far);

/* Internal, between cell/hcall.c, cell/heap.c and cell/mmu_space.c: the
 * heap's handle, its mapping at init, and count blocks installed at va in
 * the high half, at the windows from ipa, with rights. */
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
void cell_space_install(uint64_t va, uint64_t ipa, uint64_t count, uint64_t rights);

/* Internal. A failed runtime assertion is a fault: brk #0 enters
 * cell_vectors with ELR at this instruction, and the record reaches sv as
 * SYS_OP_PANIC. */
static inline void cell_assert(int ok) {
    if (!ok) {
        __asm__ volatile("brk #0");
    }
}

#endif /* CELL_H */
