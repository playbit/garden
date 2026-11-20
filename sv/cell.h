/* sv/cell.h: one cell: its VM, RAM, ring, capabilities and state.
 * docs/m1.md 1.2 (lifecycle), 2.3 (WAIT) and 2.4 (scheduling). */
#ifndef SV_CELL_H
#define SV_CELL_H

#include <stdbool.h>
#include <stdint.h>

#include "cell/sys.h"
#include "sv/cap.h"
#include "sv/vm.h"

#define CELL_MEMSLOTS_MAX 2048

/* The memslots of a cell's RAM (cell/sys.h, SYS_CELL_RAM_SIZE): 0 is the
 * boot state's, from SYS_STACK_BOTTOM to SYS_BOOT_END; CELL_RAM_MEMSLOT
 * the start's blocks from RAM's base; CELL_RAM_MEMSLOT + u unit u past
 * them (cell/sys.h, SYS_RAM_UNITS), committed at the cell's first touch
 * of it (sv/cell.c, ram_access). Above the Memory mappings' ids and the
 * space windows' (sv/space.c, MEMSLOT_BASE), and below the host's 32,767
 * a VM (Linux 7.3.3, include/linux/kvm_host.h:710, KVM_MEM_SLOTS_NUM),
 * which is why a unit grows with its address: a memslot is at most
 * 2^31 - 1 pages (the same file, KVM_MEM_MAX_NR_PAGES), far more than
 * the largest unit. */
#define CELL_RAM_MEMSLOT 4096
_Static_assert(
    CELL_MEMSLOTS_MAX + SYS_SPACE_WINDOWS <= CELL_RAM_MEMSLOT
        && CELL_RAM_MEMSLOT + SYS_RAM_UNITS < 32767,
    "the RAM's memslots are their own ids");
/* The first GiB of a cell's RAM, to the boot state's end: the part the
 * slot keeps mapped from cell to cell (sv/cell.c, slot_vm), and the part
 * an op's buffer may be in (cell_in_ram). */
#define CELL_RAM_OWN (SYS_BOOT_END - SYS_CELL_RAM_IPA)
/* The extents of sv's memory for a cell's RAM (sv/cell.c, ram_extent_of):
 * the first GiB, and nine doublings to RAM's end at 511 GiB. */
#define CELL_RAM_EXTENTS 10
/* The least a start commits from RAM's base, two blocks, the first 4 MiB:
 * the part a start is counted as (sv/main.c, start_memory) and the part
 * a slot after the eighth keeps on small pages (sv/cell.c,
 * CELL_RAM_SMALL_HEAD). */
#define CELL_RAM_START_LEAST 2

/* The stack of a slot's thread, 64 KiB: sv keeps its big buffers static,
 * and its deepest path, a commit through the store, uses a few KiB of
 * stack. */
#define CELL_THREAD_STACK_SIZE 65536

struct window; /* sv/space.h */

/* Written by sv_cell_state_set alone (sv/sv.h), which counts the cells
 * that run and that wait. CELL_FREE is 0, so that a slot never used, which
 * is zeroed, is free and counted as neither. */
enum cell_state {
    CELL_FREE = 0, /* no cell: the slot waits for a CELL_START (docs/m6.md 5) */
    CELL_RUNNABLE, /* run it when its turn comes */
    CELL_WAITING,  /* inside WAIT: not run until a message completes the slot */
    CELL_DONE,     /* exited; exit_code says how; the thread that ran it makes the slot free, */
                   /* or sv does once init's queue holds its EXITED (exit_owed below) */
};

/* A TAKEN or CLOSED event a cell is owed for a send of its (docs/mailbox.md
 * 3), waiting for room on its CQ. */
struct cell_note {
    uint32_t kind;   /* SYS_EVENT_TAKEN or SYS_EVENT_CLOSED */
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

struct cell {
    uint32_t    index;
    const char* path;                         /* the binary, for messages: argv's, or name below */
    char        name[SYS_BOOT_PATH_MAX];      /* a CELL_START's or a spawn's name */
    char        heap_name[SYS_BOOT_PATH_MAX]; /* the binary's name: what names its heap and store */
    uint64_t    incarnation;   /* bumped every time a cell starts in the slot (docs/mailbox.md 6) */
    uint32_t    binary_object; /* the Memory object holding the binary, a spawn's source */
    uint64_t    binary_size;   /* its bytes */
    enum cell_state state;
    uint32_t        stopping; /* 1: CELL_STOP asked; the thread ends the cell */
    uint32_t        client;   /* 1: started a client of the compositor (inspector) */
    uint32_t        vm_made;  /* 1: the slot has a VM, its cell's or the last one's; 0 */
                              /* after a cell whose RAM went past its first GiB too, */
                              /* whose VM ends with it (sv/cell.c, cell_ended) */
    uint32_t has_thread;      /* 1: the slot's thread exists */
    bool     started;         /* it rang STARTED: its start is done (cell/sys.h) */
    bool     unnamed;         /* SPAWN gave it no name: its store is its binary's, */
                              /* and it names no child (docs/mailbox.md 6)        */
    bool named;               /* SPAWN gave it a word: its store is its table,    */
                              /* which no other live named cell holds             */
    bool discard;             /* its start is a development start: SYS_CELL_DISCARD */
    bool one_writer;          /* its binary's SYS_BINARY_ONE_WRITER, read at its   */
                              /* start, its spawner's for a spawned cell: a spawn  */
                              /* without a word gets the store READ alone          */
    /* The cell's VM is in a call to the host that the thread serving the
     * cell's doorbell gave sv's lock up for (sv/cell.c, mappings_ahead):
     * no other thread calls into the VM, and a window of the cell's that
     * another cell's op changes meanwhile is left for the cell's thread
     * to settle before the cell runs (sv/space.c, space_vm_busy),
     * which windows_unsettled says there are. */
    bool vm_busy;
    bool windows_unsettled;
    /* CELL_PAUSE (cell/sys.h, "Pausing a cell"), under the lock: paused,
     * the cell runs no instruction until a resume, and an event does not
     * make it runnable from WAIT (sv/cell.c, wake_if_waiting); parked, it
     * is runnable and its thread sleeps for the pause, counted as a cell
     * that cannot run (sv/main.c, sv_cell_park), which only a paused
     * cell's thread sets and a resume or a stop clears. */
    bool     paused;
    bool     pause_parked;
    uint32_t large_maps;     /* its Memory capabilities that are mapped, of objects of a */
                             /* block or more: counted as MEM_MAP maps one and as the  */
                             /* capability leaves, so that whether it has one asks no  */
                             /* walk of its table (sv/cell.c, mapping_large)           */
    uint32_t cell_object;    /* the Cell object SPAWN made for it, CELL_NO_OBJECT for */
                             /* a cell CELL_START or sv started, and once it is freed */
    uint32_t cell_tells;     /* Cell objects in its table whose holder an event waits */
                             /* for (struct object, tell) */
    uint32_t display_writes; /* its slots with WRITE on the Display, with READ on the */
    uint32_t input_reads;    /* Input and with WRITE on the System, one object each  */
    uint32_t system_writes;  /* for the run: counted as slots enter and leave, so   */
                             /* that whether it holds one asks no walk of its table */
                             /* (sv/cell.c, holder_enter and holder_leave)          */
    uint64_t table[2];       /* named: its table's id, the key of the tables it names */
                             /* (sv/space.c, space_table_id)                         */
    struct vm vm;
    uint8_t*  ram; /* host view of the first GiB of the cell's RAM, CELL_RAM_OWN; NULL until */
                   /* the slot's first start */
    /* What of the RAM is committed, a memslot a part (CELL_RAM_MEMSLOT):
     * the blocks from its base that the start committed, the binary's word
     * and at least CELL_RAM_START_LEAST; the units committed at a first
     * touch since, in order, so that every unit below ram_next is
     * committed but the boot state's block (sv/cell.c, ram_unit_after);
     * and whether sv refused the cell a unit, after which its next touch
     * of one ends it. The boot state's memslot is the cell's for its
     * life. */
    uint32_t ram_start;
    uint32_t ram_next;
    bool     ram_refused;
    /* sv's memory for the RAM past its first GiB, an extent a mapping
     * (sv/cell.c, ram_extent_of): where the extent's first byte is, and
     * where the mapping it is in begins, for its unmapping; NULL until the
     * cell commits a unit in the extent, and after its end. [0] is not
     * used: the first GiB is ram. */
    uint8_t* ram_extent[CELL_RAM_EXTENTS];
    uint8_t* ram_extent_map[CELL_RAM_EXTENTS];
    /* The blocks past the first CELL_RAM_START_LEAST it holds, charged to
     * its slot's share and promised to the machine's room (sv/room.h), 0
     * once its end gave them back; and a bit a unit for those a recount
     * found whole, which lose no page while the cell lives: sv drops none
     * before its end, there is no swap, and the host splits no huge page
     * to free its zero pages at the default max_ptes_none (Linux 7.3.3,
     * mm/huge_memory.c, thp_underused). */
    uint32_t ram_blocks;
    uint64_t ram_whole[(SYS_RAM_UNITS + 63) / 64];
    /* The cell's part of what sv owes for cells' RAM (sv/room.c,
     * ram_owed): the bytes promised of its blocks since the last recount,
     * and what that recount found them to lack; so that its end takes its
     * part off the sum with no read of the host. The sum is these, of
     * every cell. */
    uint64_t                  ram_owed;
    volatile struct sys_ring* ring;       /* inside ram, at SYS_RING_IPA */
    uint32_t                  ring_tail;  /* sv's own tail; the cell may not write it */
    uint32_t                  cq_head;    /* sv's own CQ head; the cell may not write it */
    uint64_t                  exit_count; /* vCPU exits of every kind */
    int64_t                   exit_code;  /* when CELL_DONE */
    struct cap_table          caps;       /* docs/m1.md 2.1 */
    struct share share;   /* what the cells charged to the slot made that is not freed yet */
                          /* (sv/cap.h): the slot's, so a cell made here later starts with what */
                          /* is left of it */
    uint32_t charged;     /* the slot whose share pays for what this cell makes: its own for a */
                          /* booted or started cell, its spawner's for a spawned one, so that a */
                          /* cell and all it spawns have one share (cell_share, sv/sv.h) */
    uint64_t window_next; /* next free IPA in the window */
    /* The memslots of the cell's VM for Memory objects and the Display's
     * buffers: ids 1 to CELL_MEMSLOTS_MAX - 1, 0 being RAM, a bit each,
     * taken at a map and given back at the unmap, so that a cell mapping
     * and unmapping forever never runs out of ids; the space windows'
     * memslots start at CELL_MEMSLOTS_MAX (sv/space.c). 2048: eight
     * times a table's capability slots, so the ids bound the mappings a
     * cell holds at once and are never what a cell runs out of first,
     * and the region's IPA space, whose spans are not given back, bounds
     * a cell that maps and drops for its life: SYS_E_FULL after
     * SYS_WINDOW_SIZE, 256 GiB, of spans and of what window_place
     * (sv/cell.c) skipped in front of them (docs/mailbox.md 5). Where
     * the slot's share holds the runtime's tables for that, which are
     * not given back either: 4 KiB of the cell's RAM for each 2 MiB of
     * the region mapped by pages, 513 MiB for all of it. A cell whose
     * share is less is ended at a table's page first (cell/mmu_window.c),
     * after about 110 GiB of small objects at a share of 220 MiB. */
    uint64_t memslot_used[32];
    uint32_t snapshot;          /* 1: its RAM is committed as a space when it exits */
    uint32_t tx_unflushed;      /* CELL_TX_* bits: its transactions without SYNC that no */
                                /* flush has ended for yet (sv/main.c, flush_ended) */
    uint64_t committed_pending; /* the generation a COMMITTED event must carry; 0 for none */
    volatile uint32_t wake;     /* bumped under the lock when the cell becomes runnable; */
                                /* its thread sleeps on it in WAIT (docs/m3.md 2) */
    uint8_t  line[256];         /* its stdout up to the next newline: a line goes out whole */
    uint32_t line_len;
    uint64_t frame_pending;    /* the frame a FRAME event must name; 0 for none */
    uint64_t frame_pending_ns; /* when it was shown */
    /* Pending sends (docs/mailbox.md 3): how many, counting the TAKEN and
     * CLOSED notes they produced that are not on the CQ yet, and those
     * notes in the order they arose. */
    uint32_t pending;
    uint32_t pull_refused; /* a MSG_RECV of this doorbell was refused: a WAIT after it */
                           /* does not park (docs/mailbox.md 4) */
    uint32_t send_refused; /* the latest MSG_SEND of this doorbell was refused: the */
                           /* same (docs/mailbox.md 3) */
    uint32_t parked;       /* a WAIT stopped the drain with its slot at the tail: the */
                           /* thread finishes that drain once the cell is runnable */
                           /* again, the one drain no doorbell starts (cell_turn) */
    struct cell_note notes[SYS_SENDS_PENDING_MAX];
    uint32_t         note_head;
    uint32_t         note_count;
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
    /* The hand-off (docs/m3.md 2, sv/cell.c "The hand-off"), under the
     * lock: while this cell waits, its thread may run the vCPU of the one
     * cell its last doorbell made runnable. lent is that cell, in the
     * lender; borrower is the lender, in that cell, whose own thread
     * sleeps meanwhile. A cell never has both: a hand-off does not chain. */
    struct cell* lent;
    struct cell* borrower;
    /* The queue of a delivery (sv/cell.c, deliver), under the lock: whether
     * the cell is in it, and the cell asked for after it. Clear in every
     * cell whenever no delivery runs. */
    uint32_t     deliver_queued;
    struct cell* deliver_next;
    /* The exits owed to init (sv/main.c, "The exits owed to init"), under
     * the lock: whether the cell, which has ended, is among them, its
     * EXITED waiting for room in init's boot queue, and the cell that
     * ended after it. While it is, the slot is CELL_DONE and no start
     * takes it: the slot's fields are the notice (the index, the
     * incarnation, exit_code and the path). */
    uint32_t     exit_owed;
    struct cell* exit_next;
    uint64_t     display_ipa[2]; /* the Display's buffers in its window region; 0 until mapped */
    uint32_t     display_memslot[2];
    /* The slot's own, set when the slot is made (sv/main.c, slot_make) and
     * the same for every cell that runs in it, as its RAM and its thread
     * are: the stack of its thread, CELL_THREAD_STACK_SIZE bytes aligned to
     * 16, and its SYS_SPACE_WINDOWS space windows (sv/space.h). Where the
     * two are is the table's to know. */
    uint8_t*       stack;
    struct window* windows;
    /* One past the highest of the windows in use: those from it up are
     * free, so a walk of every cell's windows reads what the cells map
     * (sv/space.c, window_set and window_release). 0 in a slot no cell
     * maps a space in. */
    uint32_t space_window_top;
    /* The window the cell's last first access filled, plus one, 0 for
     * none: whatever unit that window maps still is one the cell's next
     * first access does not evict, since an access across the boundary of
     * two windows needs both blocks at once (sv/space.c, window_fill). */
    uint32_t space_keep;
};

/* Creates the VM, copies the binary in, writes the boot state and readies
 * the vCPU at the entry point, in a slot that was made with that index and
 * is free. The binary is the Memory object cell_binary_load made of the file
 * at path, loaded by the caller, which read its blocks (cell_binary_blocks)
 * and asked the machine's memory for a cell of that size first (sv/main.c,
 * boot_memory). Terminates sv with a message when it cannot. */
void cell_create(
    struct cell* c,
    uint32_t     index,
    const char*  path,
    uint32_t     binary_object,
    uint64_t     binary_size,
    uint32_t     blocks);
/* The blocks of RAM from its base a start of the binary commits: its word
 * at SYS_BINARY_RAM, and at least CELL_RAM_START_LEAST; 0 for a binary that
 * does not fit a cell: not within the Memory object, a word that does not
 * hold the binary or is past SYS_RAM_BLOCKS_MAX, or a flag at
 * SYS_BINARY_FLAGS that sv does not know. The flags into *flags, unless it
 * is NULL. A start reads them once and passes them on to what it asks,
 * checks and commits (sv/main.c, start_memory; cell_prepare), since a cell
 * that holds the object with WRITE may change the word between two reads;
 * a spawn takes its parent's ram_start, read at the parent's start. */
uint32_t cell_binary_blocks(uint32_t binary_object, uint64_t binary_size, uint32_t* flags);
/* The slots whose RAM the host backs with huge pages throughout, the
 * first eight, those a line may boot; a later slot's has its two ends on
 * small pages (sv/cell.c, "What backs a slot's RAM"). What a start asks
 * the machine's memory for differs with it (sv/main.c, start_memory). */
#define CELL_HUGE_SLOTS (SYS_BOOT_BINARIES_MAX + 1)
/* The same for a slot at run time (docs/m6.md 5, docs/mailbox.md 6), with
 * the binary in a Memory object: the slot's RAM made if it has none, its
 * pages dropped and its last VM ended if it has, a VM made on it, the
 * binary copied in, the cell's state fresh, blocks of its RAM committed
 * from the base, which the caller read (cell_binary_blocks). The name is
 * kept in the cell; by says who started it, for the console. 0; or
 * SYS_E_FULL when the host refuses the RAM, the VM or the vCPU, counted
 * for cell_report: the slot is then free as it was, and nothing of the
 * cell is written. */
int64_t cell_prepare(
    struct cell* c,
    uint32_t     index,
    uint32_t     binary_object,
    uint64_t     binary_size,
    uint32_t     blocks,
    const char*  name,
    const char*  by);
/* A spawned cell's entry index into its boot info, and its first message
 * as event 0 of its CQ, the capabilities into its table (docs/mailbox.md
 * 6). Before the cell runs. */
void cell_set_entry(struct cell* c, uint64_t entry);
/* A development start (SYS_CELL_DISCARD) into its boot info, before the
 * cell runs: its runtime reads a persistent root whose stored value is of
 * another form as its zero value and says so (docs/lang.md 3, "A type
 * that changed"). */
void cell_set_discard(struct cell* c);
void cell_first_message(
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
/* The capability in from's slot k moves into to's table with its rights,
 * as a sent one does (docs/mailbox.md 5): its handle there. to has room:
 * a cell that is not running yet, whose first step is free. */
int64_t cell_cap_move(struct cell* from, struct cap* k, struct cell* to);
/* The binary at path in a Memory object of the pool, READ for whoever gets
 * it, its bytes at *size: the object's index. Terminates sv with a message
 * when the file cannot be read or does not fit below the boot info page. */
uint32_t cell_binary_load(const char* path, uint64_t* size);
/* Wakes the slot's thread: a cell in WAIT or a free slot sees its state
 * again. A thread that is not asleep but in the vCPU of the cell it lends
 * itself to (the hand-off) is kicked out of that one. Under the lock. */
void cell_wake(struct cell* c);
/* Whichever thread runs c's vCPU, its own or its borrower's, leaves
 * KVM_RUN or does not enter it, and looks at the cell's state under the
 * lock (docs/m6.md 5). Under the lock. */
void cell_kick(struct cell* c);
/* The doorbell being served is about to let go of the lock (sv_flush_wait):
 * it takes no hand-off, and the cell whose wake it had put off to its end
 * is woken now, so that another thread's doorbell finds none in the
 * making. Under the lock. */
void cell_handoff_off(void);
/* A start the host refused the cells' table a chunk for, by call with err,
 * its negative errno (sv/main.c, chunk_make): counted for cell_report with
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
void cell_set_store(struct cell* c, int64_t handle);
void cell_set_sync(struct cell* c, int64_t handle); /* docs/kvr.md 5 */

/* A slot's share of memory, in blocks: of its cells' RAM past each one's
 * first CELL_RAM_START_LEAST blocks, of the Memory objects they made and
 * of their capability tables past the first step of each, together
 * (sv/cap.h, share_held; cell/sys.h, SYS_MEMORY_SIZE_MAX). An
 * eighth of what the machine held at startup, set then (sv/main.c,
 * cells_limit_set), as the object table is shared. */
extern uint32_t cell_ram_share;
/* Whether a start of a binary of that many blocks of RAM fits the share,
 * charged with what share already holds (NULL: a slot that holds none),
 * and what it asks the machine's room for past its first two blocks,
 * promised whole: 0 and *bytes, or SYS_E_FULL, counted. */
int64_t cell_ram_start_room(
    uint32_t blocks, const struct share* share, uint32_t limit, uint64_t* bytes);
/* A slot's share of RAM in blocks: what the CELL_START that began in the
 * slot named, or the default, cell_ram_share. */
uint32_t cell_ram_limit(const struct share* share);
/* The unit table and the extents, checked once at sv's start. */
void cell_ram_check(void);
/* The RAM's term of what sv owes the machine (sv/room.h), counted from
 * the host: the bytes the host has no page for in every live cell's
 * blocks past its first two that a recount has not found whole. */
uint64_t cell_ram_recount(void);
/* At a spawn, c's charge of RAM and of its table's steps moved from its
 * own slot's share to the spawner's (sv/main.c, sv_cell_spawn). */
void cell_ram_recharge(struct cell* c, struct share* from, struct share* to);

/* Is [ipa, ipa + len) inside the first GiB of c's RAM as committed: the
 * start's blocks, the blocks committed at a first touch, the boot state?
 * sv reads and writes a cell's RAM through its own mapping, which no
 * memslot guards, so a range that reaches a block not committed is
 * refused here rather than backed by sv's touch without the cell's
 * asking. RAM past the first GiB is the page pool's and no op's buffer:
 * never in. Overflow-safe. */
int cell_in_ram(const struct cell* c, uint64_t ipa, uint64_t len);

/* The host address of an IPA cell_in_ram accepted: in the first GiB. */
static inline uint8_t* cell_ram_at(struct cell* c, uint64_t ipa) {
    return c->ram + (ipa - SYS_CELL_RAM_IPA);
}

/* Starts the slot's host thread (docs/m3.md 1), which runs the slot's cell
 * until it exits and sleeps while the slot is free (docs/m6.md 5): KVM_RUN
 * outside the lock, every exit served under it, a WAIT a futex sleep, or
 * turns on the vCPU of the cell the WAIT's doorbell woke (the hand-off,
 * docs/m3.md 2). A fault or a protocol error prints the record and
 * terminates sv. Called under the lock, which the thread takes first. 0,
 * or SYS_E_FULL when the host refuses a thread, counted for cell_report,
 * with nothing made. */
int64_t cell_thread_start(struct cell* c);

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
/* Messages were queued at an endpoint: to its takers, the one after the
 * last served first (docs/mailbox.md 4), each woken if it waits. Under
 * the lock. */
void cell_offer(uint32_t endpoint);

#endif /* SV_CELL_H */
