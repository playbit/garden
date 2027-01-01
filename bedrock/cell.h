/* bedrock/cell.h: one cell: its task, RAM, ring, capabilities and state.
 * docs/m1.md 1.2 (lifecycle), 2.3 (WAIT) and 2.4 (scheduling). */
#ifndef BEDROCK_CELL_H
#define BEDROCK_CELL_H

#include <stdbool.h>
#include <stdint.h>

#include "cell/sys.h"
#include "bedrock/cap.h"
#include "bedrock/vm.h"

#define CELL_MEMORY_MAPS_MAX 2047

/* The first GiB of a cell's RAM, to the boot state's end: the part the
 * slot keeps mapped from cell to cell (bedrock/cell.c, slot_vm), and the part
 * an op's buffer may be in (cell_in_ram). */
#define CELL_RAM_OWN (SYS_BOOT_END - SYS_CELL_RAM_IPA)
/* The extents of Bedrock's memory for a cell's RAM (bedrock/cell.c, ram_extent_of):
 * the first GiB, and nine doublings to RAM's end at 511 GiB. */
#define CELL_RAM_EXTENTS 10

/* What Bedrock's lines call the part of a cell's RAM that a start is counted
 * as without asking (cell/sys.h, SYS_RAM_START_LEAST). */
#define CELL_RAM_HEAD "2 MiB"
_Static_assert(SYS_RAM_START_LEAST* SYS_BLOCK_SIZE == SYS_U64(2) << 20, "CELL_RAM_HEAD");

/* The stack of a slot's thread, 64 KiB: Bedrock keeps its big buffers static,
 * and its deepest path, a commit through the store, uses a few KiB of
 * stack. */
#define CELL_THREAD_STACK_SIZE 65536

struct window; /* bedrock/space.h */

/* Written by bedrock_cell_state_set alone (bedrock/bedrock.h), which counts the cells
 * that run and that wait. CELL_FREE is 0, so that a slot never used, which
 * is zeroed, is free and counted as neither. */
enum cell_state {
    CELL_FREE = 0, /* no cell: the slot waits for a CELL_SPAWN (docs/m6.md 5) */
    CELL_RUNNABLE, /* run it when its turn comes */
    CELL_WAITING,  /* inside WAIT: not run until a message completes the slot */
    CELL_DONE,     /* exited; exit_code says how; the thread that ran it makes the slot free, */
                   /* or Bedrock does once init's queue holds its EXITED (exit_owed below) */
};

/* A TAKEN or CLOSED event a cell is owed for a send of its
 * (docs/mailbox.md 3), waiting for room on its CQ. */
struct cell_note {
    uint32_t kind;   /* SYS_EVENT_TAKEN or SYS_EVENT_CLOSED */
    uint32_t at;     /* when it came among the cell's notes and ROOMs (notes_made) */
    uint64_t handle; /* the handle the send named, 0 once it left the table */
    uint64_t seq;    /* the message's */
};

/* A cell's transactions without SYNC and the flush that tells it of them
 * (docs/m3.md 3), as the store's released extents and theirs: a flush
 * takes at its begin what was committed before it, and the cell hears at
 * that flush's end, while what it commits meanwhile is the next flush's. */
#define CELL_TX_NEXT  1u /* one since the last flush began: the next flush's */
#define CELL_TX_FLUSH 2u /* one the flush in flight took: COMMITTED at its end */

/* struct cell's cell_object when no Cell object names the cell. */
#define CELL_NO_OBJECT UINT32_MAX

/* A start's admission survives a moved handle. Unlink invalidates the
 * record before its index can be reused. This reference holds no grant. */
struct space_grant {
    uint32_t space;
    uint32_t rights;
    uint64_t incarnation;
};

struct cell {
    uint32_t           index;
    uint32_t           starter; /* parent index plus one until the first step, zero at boot */
    char               path[SYS_BOOT_PATH_MAX]; /* bounded boot, start or spawn name for messages */
    struct space_grant program_heap, program_store, spawn_owner;
    uint64_t           spawn_root[2];
    bool               original_chain; /* descendants may reopen early version 3 named tables */
    uint64_t default_id[2]; /* separately spawned program whose default store is first used later */
    uint64_t incarnation;   /* bumped every time a cell starts in the slot (docs/mailbox.md 6) */
    uint32_t assets;        /* one plus the frozen payload object held for same-image spawns */
    uint32_t program;       /* one plus the selected entry object, zero without a selection */
    uint32_t binary_object; /* the Memory object holding the binary, a spawn's source */
    uint64_t binary_size;   /* its bytes */
    enum cell_state state;
    uint32_t        stopping;      /* 1: CELL_STOP, 2: protocol fault, 3: serving EXIT */
    bool            receiver_full; /* terminal delivery diagnostic owed by this slot's thread */
    const char*     fault_reason;  /* first protocol fault, a static string, until reported */
    uint32_t        client;        /* 1: started a client of the compositor (inspector) */
    bool            group;         /* a root whose end stops all charged to it (SYS_CELL_GROUP) */
    uint32_t        vm_made;       /* its sealed Linux task exists */
    uint32_t        has_thread;    /* 1: the slot's thread exists */
    bool            ready;         /* it rang CELL_READY: its start is done (cell/sys.h) */
    bool            unnamed;       /* its spawn gave it no name: its store is its      */
                                   /* binary's, and it names no child                  */
                                   /* (docs/mailbox.md 6)                              */
    bool named;                    /* its spawn gave it a word: its store is its       */
                                   /* table, which no other live named cell holds      */
    bool discard;                  /* its start is a development start: SYS_CELL_DISCARD */
    bool one_writer;               /* its binary's SYS_BINARY_ONE_WRITER, read at its   */
                                   /* start, its spawner's for a spawned cell: a spawn  */
                                   /* without a word gets the store READ alone          */
    /* The cell is in a mapping call to the host that the thread serving the
     * cell's doorbell gave Bedrock's lock up for (bedrock/cell.c, mappings_ahead):
     * no other thread changes its mappings, and a window of the cell's that
     * another cell's op changes meanwhile is left for the cell's thread
     * to settle before the cell runs (bedrock/space.c, space_vm_busy),
     * which windows_unsettled says there are. */
    bool vm_busy;
    bool windows_unsettled;
    bool in_task; /* under Bedrock's lock: vm_run may resume this task outside the lock */
    /* CELL_PAUSE (cell/sys.h, "Pausing a cell"), under the lock: paused,
     * the cell runs no instruction until a resume, and an event does not
     * make it runnable from WAIT (bedrock/cell.c, cell_wake_if_waiting); parked, it
     * is runnable and its thread sleeps for the pause, counted as a cell
     * that cannot run (bedrock/main.c, bedrock_cell_park), which only a paused
     * cell's thread sets and a resume or a stop clears. */
    bool     paused;
    bool     pause_parked;
    uint32_t large_maps;  /* its Memory capabilities that are mapped, of objects of a */
                          /* block or more: counted as MEM_MAP maps one and as the  */
                          /* capability leaves, so that whether it has one asks no  */
                          /* walk of its table (bedrock/cell.c, mapping_large)           */
    uint32_t cell_object; /* the Cell object CELL_FORK or CELL_SPAWN made for it, */
                          /* CELL_NO_OBJECT for a cell Bedrock started, and once it is */
                          /* freed                                                */
    uint32_t loans;       /* active claims plus return events waiting for CQ room */
    uint32_t returned_count;
    uint32_t returned_head;
    uint64_t returned[SYS_LOANS_MAX];
    uint32_t cell_tells;      /* Cell objects in its table whose holder an event waits */
                              /* for (struct object, tell) */
    uint32_t display_writes;  /* its slots with WRITE on the Display, with READ on the */
    uint32_t input_reads;     /* Input and with WRITE on the Instance, one object each  */
    uint32_t instance_writes; /* for the run: counted as slots enter and leave, so   */
                              /* that whether it holds one asks no walk of its table */
                              /* (bedrock/mailbox.c, holder_enter and holder_leave)          */
    uint64_t table[2];        /* named: its table's id, the key of the tables it names */
                              /* (bedrock/space.c, space_table_id)                         */
    struct vm vm;
    uint8_t*  ram; /* host view of the first GiB of the cell's RAM, CELL_RAM_OWN; NULL until */
                   /* the slot's first start */
    /* What of the RAM is committed:
     * the blocks from its base that the start committed, the binary's word
     * and at least SYS_RAM_START_LEAST; the units committed at a first
     * touch since, in order, so that every unit below ram_next is
     * committed but the boot state's block (bedrock/cell.c, ram_unit_after);
     * and whether Bedrock refused the cell a unit, after which its next touch
     * of one ends it. The boot state's grant is the cell's for its
     * life. */
    uint32_t ram_start;
    /* The bytes from RAM's base that the task maps from the binary's
     * object, read and execute only, and Bedrock's view maps read-only, rather
     * than the slot's own pages (bedrock/cell.c, ram_share): a multiple of the
     * host's page, 0 for a binary copied whole and in a free slot. */
    uint64_t ram_shared;
    uint32_t ram_next;
    bool     ram_refused;
    /* Bedrock's memory for the RAM past its first GiB, an extent a mapping
     * (bedrock/cell.c, ram_extent_of): where the extent's first byte is, and
     * where the mapping it is in begins, for its unmapping; NULL until the
     * cell commits a unit in the extent, and after its end. [0] is not
     * used: the first GiB is ram. */
    uint8_t* ram_extent[CELL_RAM_EXTENTS];
    uint8_t* ram_extent_map[CELL_RAM_EXTENTS];
    /* The blocks past the first SYS_RAM_START_LEAST it holds, charged to
     * its slot's share and promised to the machine's room (bedrock/room.h), 0
     * once its end gave them back; and a bit a unit for those a recount
     * found whole, which lose no page while the cell lives: Bedrock drops none
     * before its end, and there is no swap. */
    uint32_t ram_blocks;
    uint32_t stack_pages;  /* live stack aliases charged to this cell's share */
    uint32_t stack_tables; /* and the page tables they can need */
    /* Of each half of a data stack, a GiB, its live aliases and one past
     * the highest page that can have one, which bound its page tables. */
    struct stack_half {
        uint32_t pages;
        uint32_t end;
    } halves[2 * SYS_DATA_STACKS_MAX];
    uint64_t ram_whole[(SYS_RAM_UNITS + 63) / 64];
    /* The cell's part of what Bedrock owes for cells' RAM (bedrock/room.c,
     * ram_owed): the bytes promised of its blocks since the last recount,
     * and what that recount found them to lack; so that its end takes its
     * part off the sum with no read of the host. The sum is these, of
     * every cell. */
    uint64_t                  ram_owed;
    volatile struct sys_ring* ring;       /* inside ram, at SYS_RING_IPA */
    uint32_t                  ring_tail;  /* Bedrock's own tail; the cell may not write it */
    uint32_t                  cq_head;    /* Bedrock's own CQ head; the cell may not write it */
    uint64_t                  exit_count; /* returns from vm_run */
    int64_t                   exit_code;  /* when CELL_DONE */
    struct cap_table          caps;       /* docs/m1.md 2.1 */
    struct share share; /* what the cells charged to the slot made that is not freed yet */
    /* (bedrock/cap.h): the slot's, so a cell made here later starts with what */
    /* is left of it */
    uint32_t charged; /* the slot whose share pays for what this cell makes: its own for a */
                      /* booted or started cell, its spawner's for a spawned one, so that a */
                      /* cell and all it spawns have one share (cell_share, bedrock/bedrock.h) */
    uint64_t store_handle;           /* Bedrock copy of the default handle, for spawn bindings */
    uint64_t heap_handle;            /* Bedrock copy, independent of the writable boot record */
    uint64_t window_next;            /* next free IPA in the window */
    uint32_t memory_maps;            /* Memory and Display grants held at once */
    uint32_t snapshot;               /* 1: its RAM is committed as a space when it exits */
    uint32_t tx_unflushed;           /* CELL_TX_* bits: its transactions without SYNC that no */
                                     /* flush has ended for yet (bedrock/main.c, flush_ended) */
    uint64_t committed_pending;      /* the generation a COMMITTED event must carry; 0 for none */
    volatile uint32_t wake;          /* bumped under the lock when the cell becomes runnable, */
                                     /* or is given a deadline its sleeping thread has not */
                                     /* read; its thread sleeps on it in WAIT (docs/m3.md 2) */
    uint8_t  line[SYS_LOG_TEXT_MAX]; /* its stdout up to the next newline: a line goes out whole */
    uint32_t line_len;
    /* Complete stdout chunks made by one bounded WRITE, copied while the
     * lock is held and drained after it is released. The extra line is a
     * partial line completed by this WRITE. */
    uint8_t  output[SYS_WRITE_MAX + SYS_LOG_TEXT_MAX];
    uint32_t output_len;
    uint64_t frame_pending;    /* the frame a FRAME event must name; 0 for none */
    uint64_t frame_pending_ns; /* when it was shown */
    /* Chronological console chunks through log_past, retained until the
     * slot's next start, which moves them (bedrock/cell.c, log_keep). */
    uint64_t             log_past;
    bool                 log_read; /* read whole since the cell ended */
    struct sys_log_chunk log[SYS_LOG_CHUNKS];

    /* Pending sends and unposted TAKEN and CLOSED notes (docs/mailbox.md
     * 3). A wait for room is its handle's and counts for nothing here. */
    uint32_t pending;
    uint32_t pull_refused;   /* a MSG_RECV of this doorbell was refused: a WAIT after it */
                             /* does not park (docs/mailbox.md 4) */
    uint32_t send_refused;   /* the latest MSG_SEND of this doorbell was refused: the */
                             /* same (docs/mailbox.md 3) */
    uint32_t send_immediate; /* the latest MSG_SEND can trigger a conditional pull */
                             /* and has no SYS_RECV_IF_SENT yet (docs/mailbox.md 4) */
    int64_t  page_reply;     /* private counted RECV until the fault resolves or the cell ends */
    uint32_t parked;         /* a WAIT stopped the drain with its slot at the tail: the */
                             /* thread finishes that drain once the cell is runnable */
                             /* again, the one drain no doorbell starts (cell_turn) */

    bool needs_send_slot; /* an ordinary send with ROOM met the limit of pending sends: */
                          /* one ROOM for the cell when one ends */

    uint64_t wait_until; /* the deadline of the WAIT the cell is parked at, 0 for */
                         /* none: written at every park (op_wait), so it says */
                         /* something only while the state is CELL_WAITING */
    uint64_t wait_after; /* the observed CQ head plus 1, or 0 for any unread event */
    /* Each outstanding offer pins its queue until taken or discarded.
     * Store one plus the destination index so a writer move cannot lose it. */
    uint32_t         offers[SYS_SENDS_PENDING_MAX];
    struct cell_note notes[SYS_SENDS_PENDING_MAX];
    uint32_t         note_head;
    uint32_t         note_count;
    /* The slots that are owed a ROOM, in the order they were told, a list
     * through them (struct cap, room) from the first to the last, 0 for
     * none. One per live handle, as the REVISIONs below. notes_made counts
     * the notes and these together, so that they reach the CQ in the order
     * they arose. It wraps: what is owed at once is far fewer. */
    uint32_t notes_made;
    uint32_t owed_first;
    uint32_t owed_last;
    /* REVISION events waiting (docs/kvr.md 2): one per snapshot handle,
     * the newest generation, in the order they first came, a list through
     * the handles' slots (struct cap, revision and revision_next) from the
     * first to the last, 0 for none. A handle's entry goes with the handle
     * when it leaves the table (cap_leave), so there is at most one per
     * live handle and the list never outgrows the table, whatever a cell
     * does with its queue. */
    uint32_t revision_first;
    uint32_t revision_last;
    /* The Input's holder (docs/m5.md 3): the latest move not yet delivered,
     * and a queue of the rest, oldest first, dropped from the front when full. */
    struct sys_input input_move;
    uint8_t          input_move_pending;
    struct sys_input input_queue[SYS_INPUT_QUEUE];
    uint32_t         input_head; /* free-running: queued */
    uint32_t         input_tail; /* delivered or dropped */
    uint64_t         input_dropped;
    int64_t          tid; /* its thread's id, for the scheduler */
    /* The hand-off (docs/m3.md 2, bedrock/cell.c "The hand-off"), under the
     * lock: while this cell waits, its thread may serve the next turn of the one
     * cell its last doorbell made runnable. lent is that cell, in the
     * lender; borrower is the lender, in that cell, whose own thread
     * sleeps meanwhile. A cell never has both: a hand-off does not chain. */
    struct cell* lent;
    struct cell* borrower;
    /* An output-producing exit handed back to this cell's own thread.
     * owner_slots counts unserved slots of an already authorized doorbell;
     * owner_exit holds a fault or terminal exit already returned by vm_run. */
    uint32_t       owner_slots;
    bool           has_owner_exit;
    struct vm_exit owner_exit;
    /* Only armed CELLS readers are linked. A pending wake waits here for CQ room. */
    struct cell* inspect_next;
    enum { CELLS_IDLE, CELLS_ALL, CELLS_CLIENTS, CELLS_PENDING } cells;
    /* One raw discovery scan. PENDING survives a full completion queue. */
    enum { SPACES_IDLE, SPACES_ARMED, SPACES_PENDING } spaces;
    /* The queue of a delivery (bedrock/mailbox.c, mailbox_deliver), under the lock: whether
     * the cell is in it, and the cell asked for after it. Clear in every
     * cell whenever no delivery runs. */
    uint32_t     deliver_queued;
    struct cell* deliver_next;
    /* The exits owed to init (bedrock/main.c, "The exits owed to init"), under
     * the lock: whether the cell, which has ended, is among them, its
     * EXITED waiting for room in init's boot queue, and the cell that
     * ended after it. While it is, the slot is CELL_DONE and no start
     * takes it: the slot's fields are the notice (the index, the
     * incarnation, exit_code and the path). */
    uint32_t     exit_owed;
    struct cell* exit_next;
    uint64_t     display_ipa[2]; /* the Display's buffers in its window region; 0 until mapped */
    /* The slot's own, set when the slot is made (bedrock/main.c, slot_make) and
     * the same for every cell that runs in it, as its RAM and its thread
     * are: the stack of its thread, CELL_THREAD_STACK_SIZE bytes aligned to
     * 16, and its SYS_SPACE_WINDOWS space windows (bedrock/space.h). Where the
     * two are is the table's to know. */
    uint8_t*       stack;
    struct window* windows;
    /* One past the highest of the windows in use: those from it up are
     * free, so a walk of every cell's windows reads what the cells map
     * (bedrock/space.c, window_set and window_release). 0 in a slot no cell
     * maps a space in. */
    uint32_t space_window_top;
    /* The window the cell's last first access filled, plus one, 0 for
     * none: whatever unit that window maps still is one the cell's next
     * first access does not evict, since an access across the boundary of
     * two windows needs both blocks at once (bedrock/space.c, window_fill). */
    uint32_t space_keep;
};

/* Creates a sealed task, grants its initial RAM and writes its binary and
 * boot state. The slot was made with that index and
 * is free. The binary is the Memory object cell_binary_load made of the file
 * at path, loaded by the caller, which read its blocks (cell_binary_blocks)
 * and asked the machine's memory for a cell of that size first (bedrock/main.c,
 * boot_memory). Terminates Bedrock with a message when it cannot. */
void cell_dead(struct cell* c, const char* why); /* why lives through the stop */
void cell_create(
    struct cell* c,
    uint32_t     index,
    const char*  path,
    uint32_t     binary_object,
    uint64_t     binary_size,
    uint32_t     blocks);
/* The blocks of RAM from its base a start of the binary commits: its word
 * at SYS_BINARY_RAM, and at least SYS_RAM_START_LEAST; 0 for a binary that
 * does not fit a cell: not within the Memory object, a word that does not
 * hold the binary and SYS_POOL_MIN past it or is past SYS_RAM_BLOCKS_MAX,
 * a shared word past the binary's end (SYS_BINARY_SHARED), a namespace declaration
 * invalid for a direct start, a different runtime digest, or an ISA word the host does not meet
 * (cell_host_isa). The default WRITE bit into *flags, unless it
 * is NULL. A start reads them once and passes them on to what it asks,
 * checks and commits (bedrock/main.c, start_memory; cell_prepare), since a cell
 * that holds the object with WRITE may change the word between two reads;
 * a spawn takes its parent's ram_start, read at the parent's start. */
struct cell_spawn;
uint32_t cell_root_blocks(const struct cell_spawn* d, uint32_t* flags);
uint32_t cell_binary_blocks(uint32_t binary_object, uint64_t binary_size, uint32_t* flags);
/* The bytes from its base a start of the binary maps from its object
 * rather than copies (cell/sys.h, SYS_BINARY_SHARED): a multiple of the
 * host's page, 0 while the object has a writer. */
uint64_t cell_binary_shared(uint32_t binary_object, uint64_t binary_size);
/* The host's AT_HWCAP, once at Bedrock's start, before any binary is read: a
 * binary whose ISA word names a bit it lacks is no binary for this host
 * (cell/sys.h, SYS_BINARY_ISA), and cell_binary_blocks says so and gives 0. */
void cell_host_isa(uint64_t hwcap);
struct program_binary {
    uint32_t           object, blocks, assets; /* assets = one plus frozen object, if installed */
    int32_t            asset_error;            /* last per-entry refusal reported by init */
    uint64_t           size, asset_table; /* least bytes of a Memory of its slots, 0 for none */
    uint32_t           runtime;           /* one plus the frozen artifact the binary names, */
    uint32_t           runtime_size;      /* and its bytes, or zero for Bedrock's own */
    struct sys_program interface;
};
bool cell_program_read(struct program_binary* p, const struct vm_runtime* runtime);
/* A frozen artifact other than Bedrock's own, checked whole. */
int64_t  cell_runtime_read(struct cell* c, uint64_t handle, uint64_t size, struct vm_runtime* out);
int64_t  cell_program_asset_install(struct cell* c, struct program_binary* p, uint64_t handle);
void     cell_program_load(const char* path);
uint32_t cell_program_asset_mask(void);
struct cell_entry {
    const struct vm_runtime* runtime;
    uint64_t                 index;
    uint32_t                 assets; /* one plus the admitted resource object, zero for no slots */
    uint32_t                 bindings;
    bool                     one_writer;  /* default-store reservation already admitted for main */
    const struct program_binary* program; /* checked image during admission, NULL for a function */
    uint32_t selected; /* one plus the entry acquired on success, including same-image forks */
};
/* Prepare a cell at run time using the same loader. A start refused for
 * RAM or for a task returns SYS_E_FULL. A private image that does not fit
 * the entry's reservation or bindings returns SYS_E_INVALID. Both leave the slot free. */
int64_t cell_prepare(
    struct cell*       c,
    uint32_t           index,
    uint32_t           binary_object,
    uint64_t           binary_size,
    uint32_t           blocks,
    struct cell_entry  entry,
    const char*        name,
    const struct cell* parent);
/* The boot loader supplies the origin. A runtime start reports its starter instead. */
void cell_say_binary(const struct cell* c, const char* by);
/* A spawned cell's entry index into its boot info, and its first message
 * as event 0 of its CQ, the capabilities into its table (docs/mailbox.md
 * 6). Before the cell runs. */
void cell_set_entry(struct cell* c, uint64_t entry);
/* A development start (SYS_CELL_DISCARD) into its boot info, before the
 * cell runs: its runtime reads a persistent root whose stored value is of
 * another form as its zero value and says so (docs/lang.md 3, "A type
 * that changed"). */
void cell_set_discard(struct cell* c);
/* A Channel endpoint enters a new cell's fresh table, before the cell
 * runs: its handle there, for its boot info (cell_set_boot_cap,
 * cell_set_sync). The caller takes it out of the table it came from
 * (bedrock/mailbox.h, attachment_sent). */
int64_t cell_endpoint_enter(struct cell* c, const struct msg_cap* endpoint);
void    cell_first_message(
    struct cell*          c,
    const uint8_t*        payload,
    uint64_t              size,
    const struct msg_cap* caps,
    uint32_t              ncaps);
/* c's table has n free slots, at most CAP_STEP, for what the op that asks
 * is about to give it: grown by a step where it has fewer (cell_cap_grow),
 * the step charged to the share of the slot c is charged to, which counts
 * it with the RAM its cells hold against cell_ram_limit, and asked of the
 * machine's room. 0, or SYS_E_FULL when the table has every index there
 * is or the share or the machine has no room for the step. Nothing
 * between the reserve and the op's gives c a capability or takes one.
 * Inline: every op that gives a capability asks, and most find a slot. */
int64_t               cell_cap_grow(struct cell* c, uint32_t n);
static inline int64_t cell_cap_reserve(struct cell* c, uint32_t n) {
    return c->caps.free >= n ? 0 : cell_cap_grow(c, n);
}
/* A capability made for c: a slot with rights on object, the object's and
 * the endpoint's counts of holders kept; its handle. The slot is reserved
 * (cell_cap_reserve). */
int64_t cell_cap_give(struct cell* c, uint32_t object, uint32_t rights);
/* Drop a validated capability and its mappings under the Bedrock lock. */
void cell_cap_close(struct cell* c, struct cap* k);
/* Release the publisher's WRITE hold under the ordinary last-close rule. */
void mailbox_release_space(uint32_t object);
/* The capability in from's slot k moves into to's table with its rights,
 * as a sent one does (docs/mailbox.md 5): its handle there. to has room:
 * a cell that is not running yet, whose first step is free. */
int64_t cell_cap_move(struct cell* from, struct cap* k, struct cell* to);
/* The image's blob catalog, /system-assets, in a Memory object of Bedrock's own,
 * its bytes at *size: the object's index, or UINT32_MAX without the file. */
uint32_t cell_system_assets(uint64_t* size);
/* The image's G compiler, /compiler, likewise. The boot ends without the file. */
uint32_t cell_compiler(uint64_t* size);
/* The Memory a start is charged for its blobs, assets being one plus its
 * object: NULL for none, and for the image's catalog, which is Bedrock's. */
struct object* cell_asset_charged(uint32_t assets);
/* The binary at path in a Memory object of the pool, READ for whoever gets
 * it, its bytes at *size: the object's index. Terminates Bedrock with a message
 * when the file cannot be read or does not fit below the boot info page. */
uint32_t cell_binary_load(const char* path, uint64_t* size);
/* Frozen host bytes before admission. Unlike a direct root, a selected
 * worker can require namespace bindings from its eventual caller. */
uint32_t cell_image_load(const char* path, uint64_t* size);
/* Wake a parked slot or interrupt the borrowed task it is serving. */
void cell_wake(struct cell* c);
/* Wake the task's current runner and stop the task before the next turn. */
void cell_kick(struct cell* c);
/* The doorbell being served is about to let go of the lock (bedrock_flush_wait):
 * it takes no hand-off, and the cell whose wake it had put off to its end
 * is woken now, so that another thread's doorbell finds none in the
 * making. Under the lock. */
void cell_handoff_off(void);
/* A start the host refused the cells' table a chunk for, by call with err,
 * its negative errno (bedrock/main.c, chunk_make): counted for cell_report with
 * the other things a host may refuse a start; SYS_E_FULL. */
int64_t cell_table_refused(const char* call, int64_t err);
/* Among the reports at the end of a run: the starts the host refused,
 * when it refused one, by what it would not give; and the hand-off's line,
 * when there was one to take or to refuse. */
void cell_report(void);

/* Writes the handle of the Channel endpoint the cell gets at boot into its
 * boot info (docs/m1.md 2.1, boot_cap). Before the cell runs. */
void cell_set_boot_cap(struct cell* c, int64_t handle);
/* The same for the handle of the cell's heap (docs/m2.md 1, heap). */
void cell_set_heap(struct cell* c, int64_t handle);
void cell_set_binding(struct cell* c, uint32_t object);
void cell_set_store(struct cell* c, int64_t handle);
void cell_set_sync(struct cell* c, int64_t handle); /* docs/kvr.md 5 */

/* Whether a start of a binary of that many blocks of RAM fits the share,
 * charged with what share already holds (NULL: a slot that holds none),
 * with the cell itself, BEDROCK_CELL_RAM, and with startup_charge, what else
 * comes to the share with the start; and fits the chain the share hangs
 * from once the cell runs, above and each share above it (bedrock/cap.h,
 * share_chain_fits): a child's spawner's share's parent, NULL for a
 * root, which is a top (bedrock/main.c, root_admit), and for a cell Bedrock boots.
 * And what it asks the machine's room for past its first block, promised
 * whole: 0 and *bytes, or SYS_E_FULL, counted. */
int64_t cell_ram_start_room(
    uint32_t            blocks,
    const struct share* share,
    const struct share* above,
    uint32_t            limit,
    uint64_t            startup_charge,
    uint64_t*           bytes);
/* A slot's share of memory in blocks, the limit of all it holds (bedrock/cap.h,
 * share_held; struct share, limit): what its start gave, init's the
 * machine's room, a root's what its CELL_SPAWN named or its spawner's
 * own. */
uint32_t cell_ram_limit(const struct share* share);
/* The unit table and the extents, checked once at Bedrock's start. */
void cell_ram_check(void);
/* The mailbox's worklists, tables by object index, once at Bedrock's start,
 * after objects_init and before the first object: -1 after printing why,
 * if the host refuses (bedrock/cap.h, objects_side_table). */
int64_t mailbox_init(void);
/* The RAM's term of what Bedrock owes the machine (bedrock/room.h), counted from
 * the host: the bytes the host has no page for in every live cell's
 * blocks past its first that a recount has not found whole, plus
 * the tables a first touch of each stack alias can take. */
uint64_t cell_ram_recount(void);
/* At a spawn, c's charges for RAM, stack aliases and its table's steps moved from its
 * own slot's share to the spawner's (bedrock/main.c, bedrock_cell_spawn). */
void cell_ram_recharge(struct cell* c, struct share* from, struct share* to);

/* Is [ipa, ipa + len) inside the first GiB of c's RAM as committed: the
 * start's blocks, the blocks committed at a first touch, the boot state?
 * Bedrock reads and writes a cell's RAM through its own mapping, independently of the task grants,
 * so a range that reaches a block not committed is refused here rather than backed by Bedrock's
 * touch without the cell's asking. RAM past the first GiB is the page pool's and no op's buffer:
 * never in. Overflow-safe. */
int cell_in_ram(const struct cell* c, uint64_t ipa, uint64_t len);
/* cell_in_ram, for a buffer Bedrock writes into: never the binary's shared
 * pages, which Bedrock's view maps read-only (cell/sys.h, SYS_BINARY_SHARED),
 * so that an op naming them is SYS_E_BOUNDS and not a fault of Bedrock's. */
int cell_ram_writable(const struct cell* c, uint64_t ipa, uint64_t len);

/* The host address of an IPA cell_in_ram accepted: in the first GiB. */
static inline uint8_t* cell_ram_at(struct cell* c, uint64_t ipa) {
    return c->ram + (ipa - SYS_CELL_RAM_IPA);
}

/* Starts the slot's host thread (docs/m3.md 1), which runs the slot's cell
 * until it exits and sleeps while the slot is free (docs/m6.md 5): vm_run
 * outside the lock, every exit served under it, a WAIT a futex sleep, or
 * serves the task of the cell the WAIT's doorbell woke (the hand-off,
 * docs/m3.md 2). A fault or protocol error ends the offending cell. Called under the lock, which
 * the thread takes first. 0, or SYS_E_FULL when the host refuses a thread, counted for cell_report,
 * with nothing made. */
int64_t cell_thread_start(struct cell* c);
/* One step of that thread, under the lock: true when it is to sleep until
 * c's wake moves, or until the clock reads cell_wake_by(c) when that is
 * not 0. The thread calls it for good (bedrock/host.h, host_thread_start). */
bool cell_step(struct cell* c);
/* The reading of the clock (bedrock_now_ns) c's thread is to sleep no later
 * than, 0 for none: the deadline of the WAIT its cell is parked at
 * (cell/sys.h, SYS_OP_WAIT), which a paused cell does not reach. Under the
 * lock, after the step that said to sleep; and before a lent thread enters
 * the borrowed cell's task, which it leaves at that deadline (cell_run). */
uint64_t cell_wake_by(const struct cell* c);
/* Is a cell parked at a WAIT whose deadline will complete it, with no
 * event from anyone? Then the run is not at a deadlock (bedrock/main.c,
 * bedrock_cell_stopped). Under the lock. */
bool cell_timed_any(void);

/* A flush takes the outstanding asynchronous transactions, then
 * announces just those it made durable. Both calls under the lock. */
void cell_flush_took(void);
void cell_flush_ended(uint64_t generation, uint32_t which);

/* A flush made the cell's transactions durable up to generation: the
 * SYS_EVENT_COMMITTED event, on the CQ when it has room, and a cell in WAIT
 * becomes runnable (docs/m2.md 3). Nothing for a cell that has exited. */
void cell_committed(struct cell* c, uint64_t generation);

/* A frame the cell presented is on screen (docs/m4.md 2): the
 * SYS_EVENT_FRAME event, like cell_committed. */
void cell_frame(struct cell* c, uint64_t frame, uint64_t when_ns);
/* A space c maps as a snapshot through the handle in its table's slot
 * committed generation (docs/kvr.md 2): one SYS_EVENT_REVISION per handle
 * pending, with the newest generation. 1 when that is news to the cell,
 * which cell_deliver then gives it once all of its windows are noted, so
 * that a handle with two windows onto the space is told once; 0 when it
 * was noted already or c has ended. Under the lock. */
int cell_revision(struct cell* c, uint32_t slot, uint64_t generation);
/* An input record for its holder c (docs/m5.md 3): a move replaces the one
 * pending, the rest queue; delivered as SYS_EVENT_INPUT, c woken. Under the lock. */
void cell_input(struct cell* c, const struct sys_input* r);
/* How many records c lost to a full queue. */
uint64_t cell_input_dropped(const struct cell* c);
/* Messages were queued at an endpoint c holds (docs/m6.md 2, the port's):
 * onto its CQ while it has room, and c woken if it waits. Under the lock. */
void cell_deliver(struct cell* c);
/* Finish asset releases from queued replies before leaving the lock. */
void cell_finish_delivery(void);
/* Offer queued messages in receiver rotation, including on the last SEND
 * drop. A drained, closed endpoint wakes credited takers for CLOSED. Under
 * the lock (docs/mailbox.md 2, 4). */
void cell_offer(uint32_t endpoint);
/* Notify all waiting senders at this endpoint of room or close. Under the lock. */
void cell_tell_room(uint32_t endpoint);

/* Complete the oldest pending send on a device channel. */
void cell_device_complete(struct queue* q, uint32_t kind);

#endif /* BEDROCK_CELL_H */
