/* bedrock/cap.h: objects and capability tables. docs/m1.md 2.1, docs/mailbox.md.
 *
 * The object table grows as objects are made (bedrock/cap.c, "The objects"),
 * and a cell's capability table as its cell takes capabilities (struct
 * cap_table). An
 * object lives while a capability names it: in a cell's table, inside a
 * queued message, or one Bedrock keeps for itself. When the last one is
 * destroyed the object is freed: its entry, and a Memory object's units of
 * the pool, are the next object's.
 * What a cell's ops make is charged to a slot until it is freed, the
 * cell's own or for a spawned cell the one its spawner is charged to
 * (bedrock/bedrock.h, cell_share), but for a Space, whose capabilities are charged
 * to their holders instead (struct share),
 * and a slot's charge never passes its share of memory (cell/sys.h,
 * SYS_MEMORY_SIZE_MAX): an object costs its slot the bytes Bedrock keeps for
 * it, so the cells of one slot, and the cells they spawn, do not take the
 * machine's memory from the others, and no count of objects refuses one.
 * Handles are encoded as cell/sys.h says. Every function that takes a
 * handle validates it: a handle is untrusted input like everything else a
 * cell writes.
 */
#ifndef BEDROCK_CAP_H
#define BEDROCK_CAP_H

#include <stdbool.h>
#include <stdint.h>

#include "cell/sys.h"

/* What Bedrock keeps for a cell that holds RECV on an endpoint (docs/mailbox.md
 * 4): how many of the cell's slots do, whether it pulls (counted, from its
 * first MSG_RECV until it holds no slot), its credits, and the handle its
 * events name. One record for a cell and an endpoint, however many of the
 * cell's slots name the endpoint, kept with the cell, in its capability
 * table (struct cap_table), and listed by the endpoint: the records of the
 * cells that hold RECV on it, in the order of the cells' indices, which is
 * the order of an offer. Decision 20 of docs/mailbox.md 13: in the cell,
 * so that what bounds a cell's records is its table, an endpoint has any
 * number of receivers, and no object pays for the cells there are.
 *
 * A record is in use while recv_held != 0 or counted: a cell is counted
 * before it holds a slot only where Bedrock says so (endpoint_count_ahead). In
 * use, it is in its endpoint's list and in its cell's (struct cap_table,
 * records_first), which a delivery walks for the oldest message the cell
 * may take, so that a delivery costs the endpoints the cell takes from and
 * not the capabilities it holds; and every slot of the table with RECV on
 * the endpoint names it (struct cap, receiver) and is in its list of
 * slots, so that the handle its events name moves to another of them,
 * without a search, when that slot leaves. It never moves: a pointer to it
 * is good until the cell's last slot for the endpoint leaves, when it is
 * free again, zero, on the table's free list through next. */
struct receiver {
    struct receiver* next; /* the endpoint's next, of a cell above this one; NULL: the last */
    struct receiver* prev; /* the one before, of a cell below; NULL: the first */
    /* The handle the cell's events on the endpoint name: its latest pull's
     * once it is counted, and before, standing, its first slot's for the
     * endpoint; when that slot leaves, another of slots, the list's first;
     * 0 with no slot. Always a slot of slots while there is one. */
    uint64_t pull_handle;
    uint32_t object;    /* the endpoint */
    uint32_t cell;      /* the cell's index */
    uint16_t recv_held; /* the cell's slots with RECV on the endpoint */
    uint8_t  counted;   /* 1: it takes a message only against a credit */
    uint8_t  credit;    /* the messages it may still take, 0..SYS_CQ_ENTRIES */
    uint32_t slots;     /* the slots with RECV on the endpoint, a list through them (struct */
                        /* cap, recv_next and recv_prev): the first's index, 0 for none */
    uint32_t cell_next; /* the cell's records in use, a list: 1 + the index of the next in */
    uint32_t cell_prev; /* the table's records, and of the one before; 0 for none */
};
_Static_assert(SYS_CAP_SLOTS - 1 <= UINT16_MAX, "a record counts every slot of its table");
_Static_assert(sizeof(struct receiver) == 48, "a record is 48 bytes");

/* A 4 KiB stack alias may be alone in its VMA and in three new page
 * tables beneath the task's existing root (arm64, 48-bit VA, 4 KiB
 * granule; Linux arch/arm64/include/asm/pgtable-hwdef.h). The backing
 * RAM has its own charge. Budget a page for mapping records at grant and
 * keep the three table pages promised until trim or exit: the task may
 * first touch this address long after Bedrock granted it. */
#define STACK_TABLE_ROOM   (3 * SYS_PAGE_SIZE)
#define STACK_ALIAS_CHARGE (SYS_PAGE_SIZE + STACK_TABLE_ROOM)

/* What a live cell is counted as: of the machine's room at its start
 * (bedrock/main.c, "The cells' limit", which says what is in the number), and
 * of its slot's share of memory for as long as it lives (share_held), so
 * that the cells a program spawns are held against the share as what
 * else it takes is. 1 MiB. */
#define BEDROCK_CELL_RAM (SYS_U64(1) << 20)

/* What the cells charged to one slot made and is not freed yet: the
 * slot's own cells, but for the spawned ones, and the cells spawned under
 * them, in whatever slots those run (bedrock/bedrock.h, cell_share). A slot's, not
 * a cell's: an object that outlives its maker in another cell's table
 * stays charged to the slot, so that a cell cannot shed its charge by
 * handing what it made to another and ending. A Space is the one kind
 * whose charge follows its holders instead (struct cap, charged): its
 * object is Bedrock's, and each capability to it that a cell's op made is one
 * object of the share of the cell that holds it, or of the sender's
 * while it travels inside a message (struct message, payer). Its fields
 * change only through share_add, share_sub, share_move and
 * share_limit_set, the one place every change passes through. */
struct share {
    uint64_t bytes;     /* of its cells' Memory objects not freed yet, as each was */
                        /* promised (bedrock/cap.c, memory_taken); with ram, against one */
                        /* limit (share_held) */
    uint32_t objects;   /* entries of the object table, charged Space capabilities and */
                        /* the objects bound to its blob tables: objects_charge of each */
    uint32_t queues;    /* those of its entries that are Channel endpoints, a queue each */
                        /* (queues_charge) */
    uint32_t dirty[2];  /* units of the block pool with writes not yet committed, huge and */
                        /* small, the slot's cells' stores having found them clean; kept by */
                        /* bedrock/space.c (cell/sys.h, SYS_DIRTY_SHARE) */
    uint32_t cells;     /* the live cells charged to the slot, runnable or waiting: the */
                        /* slot's own and those spawned under it (bedrock/main.c, */
                        /* bedrock_cell_state_set) */
    uint32_t ram;       /* blocks of RAM its cells hold past their first */
                        /* SYS_RAM_START_LEAST, their starts' and those committed at a  */
                        /* first touch, until each cell ends (bedrock/cell.c, "A cell's RAM") */
    uint32_t limit;     /* the most share_held may be, in blocks: init's, the machine's */
                        /* room at startup; a root's, what its CELL_SPAWN named or its */
                        /* spawner's own (bedrock/main.c, root_admit); a cell Bedrock boots on a */
                        /* line without init, the part cellshare= names; 0 in a slot */
                        /* nothing was started in as a root, which nothing is charged to */
    uint64_t cap_bytes; /* bytes of its cells' capability tables past their first step */
                        /* (cap_table_bytes), counted with ram against the slot's limit */
                        /* (bedrock/cell.c, cell_cap_grow), until each cell ends */
    uint64_t stack_pages; /* live data stack aliases across the share's cells */

    /* The share it hangs from, share_parent_set's; NULL for a top: init's,
     * a root's (bedrock/main.c, root_admit), a cell's Bedrock boots, and one that
     * holds nothing (share_sub). What it holds is held by each share up
     * the chain too, within each one's limit, SYS_SHARE_DEPTH_MAX shares
     * at the most (cell/sys.h). */
    struct share* parent;
    /* Bytes the shares hanging from it hold, share_held of each, what
     * hangs from them with it: kept by share_add and share_sub. */
    uint64_t below;
};

/* A count of a share's, as share_add and share_sub name it: a field of
 * struct share each, dirty[0] the huge units and dirty[1] the small. */
enum share_count {
    SHARE_BYTES,
    SHARE_OBJECTS,
    SHARE_QUEUES,
    SHARE_DIRTY_HUGE,
    SHARE_DIRTY_SMALL,
    SHARE_CELLS,
    SHARE_RAM,
    SHARE_CAP_BYTES,
    SHARE_STACK_PAGES,
};

/* n more, or n fewer, of what in share's count, and its bytes in below of
 * each share up its chain (struct share, parent): the dirty units, which
 * share_held does not count, in no other. A count taken below zero or
 * past its field's width is Bedrock's bug, which ends it; so is no share. The
 * callers checked what their op asks first, of share and its chain
 * (share_chain_fits), so that a refusal is theirs and not one of these.
 * A share that holds nothing after share_sub hangs from nothing, and so
 * does each share up its chain that it leaves holding nothing: no chain
 * is kept for a slot no cell is charged to. */
void share_add(struct share* share, enum share_count what, uint64_t n);
void share_sub(struct share* share, enum share_count what, uint64_t n);
/* n of what off from's count and onto to's: share_sub, then share_add. */
void share_move(struct share* from, struct share* to, enum share_count what, uint64_t n);
/* The most share_held may be, in blocks (struct share, limit). */
void share_limit_set(struct share* share, uint32_t limit);
/* share hung from parent, NULL for none: what it holds now (share_held)
 * off below of each share up its old chain and onto each up the new one.
 * The caller checked the new chain's room and depth; a chain past
 * SYS_SHARE_DEPTH_MAX, or one that passes through share, is Bedrock's bug. */
void share_parent_set(struct share* share, struct share* parent);
/* The shares on share's chain, share and its top included; 0 for NULL. */
uint32_t share_depth(const struct share* share);
/* The least room, in bytes, any share on first's chain has under its
 * limit (bedrock/cell.h, cell_ram_limit), first included; UINT64_MAX for
 * NULL. And whether bytes more fit it: for first and each share above
 * it, bytes within its limit and share_held within the limit less bytes. */
uint64_t share_chain_left(const struct share* first);
bool     share_chain_fits(const struct share* first, uint64_t bytes);

/* What n objects cost the share that pays for them, in bytes: an entry
 * of the object table and its rows of the tables kept by object index
 * each, as a step of the table is asked of the machine's room (bedrock/cap.c,
 * objects_grow), 430 bytes. And what n Channel endpoints cost besides:
 * the host's pages of a queue each, written when the Channel is made,
 * 68 KiB on a host of 4 KiB pages. */
uint64_t objects_charge(uint32_t n);
uint64_t queues_charge(uint32_t n);

/* What a share holds of the machine's memory, in bytes: its live cells
 * at BEDROCK_CELL_RAM each, their RAM past each one's first blocks, their
 * Memory objects, their capability tables past the first step, their
 * stack aliases, and what Bedrock keeps for the objects they made, entries and
 * queues; and what the shares hanging from it hold (struct share,
 * below). One count against one limit,
 * the slot's share of memory, cell_ram_limit blocks, what its start
 * gave, so that neither a cell's stacks nor its objects nor its
 * handles nor the cells it spawns take the machine from the others
 * (bedrock/cell.c, cell_ram_limit;
 * cell/sys.h, SYS_MEMORY_SIZE_MAX and SYS_CAP_SLOTS). No overflow: ram is
 * 32 bits of blocks, and the other charges were each within a limit of that
 * many. */
static inline uint64_t share_held(const struct share* share) {
    return (uint64_t)share->ram * SYS_BLOCK_SIZE + share->bytes + share->cap_bytes
         + share->stack_pages * STACK_ALIAS_CHARGE + (uint64_t)share->cells * BEDROCK_CELL_RAM
         + objects_charge(share->objects) + queues_charge(share->queues) + share->below;
}

/* The owner of an object Bedrock made for itself: charged to no slot. */
#define OBJECT_OWNER_BEDROCK UINT32_MAX
/* A Cell object's holder while its capability is in no table: in transit
 * inside a message. */
#define OBJECT_NO_HOLDER UINT32_MAX

struct object {
    uint32_t kind;  /* SYS_OBJ_*; 0: the entry is free, and but for peer and queue_made zero */
    uint32_t holds; /* the capabilities naming it: in every table, in transit inside
                       messages, and Bedrock's own; at zero the object is freed */
    uint32_t owner; /* the slot charged for it, or OBJECT_OWNER_BEDROCK */
    uint32_t peer;  /* Channel: the index of the other endpoint */
    uint64_t size;  /* Memory: bytes, a multiple of SYS_PAGE_SIZE */
    uint8_t* host;  /* Memory: the pages, SYS_MAP_ALIGN aligned */
    /* Memory, an object of a block or more: the mapping of Bedrock's that is
     * the object's alone, as vm_extent_free takes it (NULL for an object
     * of the pool); the object's part of what Bedrock owes for such objects
     * (bedrock/cap.c, large_owed), its promise when it is made and what a
     * recount found it to lack after that; and whether a recount found
     * it whole, which it then stays, no page leaving a mapping Bedrock holds. */
    uint8_t* mapping;
    uint64_t owed;
    bool     whole;
    bool     start_root;     /* Space: ownerless NEW record awaiting a successful CELL_SPAWN */
    bool     retiring_root;  /* Space: init opened this inactive label root to retire it */
    bool     labelled_store; /* the default-store derivation below was checked by Bedrock */
    uint64_t table_root[2];  /* key for named tables on disks written before owners */
    uint32_t bound;          /* Memory: one plus its list of bound objects (object_bind), 0 */
                             /* for none */
    uint32_t snapshot_holds; /* Space: handles limited to committed pages */
    uint32_t space; /* Space: the store's index of it (bedrock/store.h); its writers below */
    /* A Channel endpoint, a mailbox (docs/mailbox.md 1, 2, 4; Decision 1
     * of docs/mailbox.md 13: a Channel stays a pair of endpoints, each
     * direction a mailbox): the
     * capabilities with SEND and with RECV on it, in every table, in
     * transit inside messages, and Bedrock's own on the ends it keeps; a count
     * at zero stays there, since a capability is only made from one. The
     * depth is the buffer a send completes into at once. The records of
     * the cells that hold RECV on it (struct receiver), a list in the
     * order of their indices, and how many; the cursor is the index of the
     * taker served last. */
    uint32_t         senders;
    uint32_t         receivers;
    uint32_t         dormant_receivers; /* loans that can restore a receiver in a live table */
    uint32_t         depth;
    uint32_t         discarded; /* 1: closed for senders and the queue discarded, once */
    uint32_t         cursor;
    uint32_t         recv_count; /* the records in the list */
    struct receiver* recv_first; /* the lowest cell's; NULL when no cell holds RECV on it */
    /* A Cell (docs/mailbox.md 6): the slot and the incarnation that ran in
     * it when the object was made, so that a drop after the slot was
     * reused is a no-op. */
    uint32_t cell;
    uint64_t incarnation;
    /* What the holder of its capability is told (cell/sys.h,
     * SYS_EVENT_READY and SYS_EVENT_ENDED; bedrock/mailbox.c, cell_tell): the
     * slot of the cell whose table holds the capability, OBJECT_NO_HOLDER
     * while it is in transit, and its handle there, which the events name;
     * whether the cell rang CELL_READY, whether it has ended, and its code;
     * and whether an event waits for the holder, which goes with the
     * capability to its next table. */
    uint32_t holder;
    uint64_t holder_handle;
    bool     ready;
    bool     ended;
    bool     tell;
    /* Whatever the kind, and of a free entry too: the queue at this index
     * is made, its pages the host's, an endpoint's or kept for the next
     * (bedrock/cap.c, queue_open). In the padding, as writers is. */
    bool queue_made;
    /* Memory and Space: the capabilities with WRITE on the object, in every table and in
     * transit inside messages, as holds counts them. A frozen Memory mapping
     * requires zero writers. A start of a program
     * whose store has one writer is refused while a live cell's is among
     * them (cell/sys.h, SYS_BINARY_ONE_WRITER; bedrock/space.c,
     * space_has_writer). Here, in the padding before code, so that the
     * table of objects, Bedrock's static data, does not grow by it. */
    uint32_t writers;
    int64_t  code;
};

/* A capability inside a message: in transit between tables. */
struct loan_claim {
    uint64_t handle; /* zero on an ordinary move */
    uint64_t incarnation;
    uint32_t lender;
};
struct msg_cap {
    struct loan_claim claim;
    uint32_t          object;
    uint32_t          rights;
};

/* A message queued at an endpoint for its takers (docs/mailbox.md 3). */
struct message {
    uint64_t seq;           /* send order across every endpoint: the oldest goes first */
    uint32_t size;          /* payload bytes, 0..SYS_MSG_MAX */
    uint32_t payer;         /* the slot whose share pays one object for each Space */
                            /* capability inside until a cell takes it; OBJECT_OWNER_BEDROCK */
                            /* for none: Bedrock's own messages, whose capabilities pay nothing */
    uint32_t       ncaps;   /* the capabilities moving with it */
    uint32_t       pending; /* 1: its sender waits for TAKEN or CLOSED */
    struct msg_cap caps[SYS_MSG_CAPS];
    uint32_t       sender;      /* the sender's slot; UINT32_MAX for a message of Bedrock's */
    uint32_t       then_object; /* the endpoint then_pull named when it was left here */
    uint64_t       sender_incarnation;
    uint64_t       sender_handle; /* what the sender's TAKEN or CLOSED names */
    uint64_t       then_pull;     /* a handle of the sender's with RECV that one credit is */
                                  /* pulled on when the send completes, 0 for none: a */
                                  /* MSG_RECV with SYS_RECV_IF_SENT behind it (op_msg_recv) */
    uint8_t payload[SYS_MSG_MAX];
};

struct queue {
    struct message msgs[SYS_CHANNEL_DEPTH];
    uint32_t       head;  /* the oldest message, when count > 0 */
    uint32_t       count; /* 0..SYS_CHANNEL_DEPTH */
    /* The slots that wait for room here (docs/mailbox.md 3): capabilities
     * with SEND on the peer endpoint whose send could not proceed and
     * asked to be told (SYS_MSG_ROOM), a list through them in the order
     * they came (struct cap, room): the first's cell and its index in that
     * cell's table, and the last's, a slot 0 for none. A port uses this
     * list for space in its byte ring instead of message slots. In the queue's last page, which its
     * messages leave room in. */
    uint32_t room_cell;
    uint32_t room_slot;
    uint32_t room_last_cell;
    uint32_t room_last_slot;
};

/* A slot of a cell's table. Free, generation 0, it is on the table's free
 * list, object naming the next free slot. In use, two words are the kind's
 * own: a Memory capability's mapping, a Space capability's REVISION
 * waiting for the cell (bedrock/mailbox.c, "REVISION events"), and a Channel
 * capability's place in its record's list of slots with RECV, with a separate
 * return claim for a loan. A Channel capability with SEND that waits for
 * room has its place among the waiters in the word after those two. */
struct cap {
    uint64_t generation; /* 0: the slot is free; else the generation in the handle */
    uint32_t object;     /* index into the object table; free: the next free slot, 0 for none */
    uint32_t rights;     /* SYS_RIGHT_* */
    union {
        uint64_t mapped_ipa; /* Memory: where MEM_MAP put it in this cell, 0 if not yet */
        uint64_t revision;   /* Space: the generation of the REVISION waiting, 0 for none */
        struct {
            uint32_t recv_next; /* Channel with RECV: the next and the one before in its */
            uint32_t recv_prev; /* record's slots (struct receiver), indices, 0 for none */
        };
    };
    union {
        uint32_t unmapped;      /* Memory: released outside the lock during its current op */
        uint32_t revision_next; /* Space: the slot whose REVISION waits after this one's; 0 */
        uint32_t room_slot;     /* Channel, room set: the slot that waits after this one at */
                                /* the peer's queue (struct queue), 0 for none */
    };
    uint32_t          room_cell; /* and the cell whose table that slot is in */
    struct loan_claim claim;     /* borrower: where its handle returns on close */
    bool              dormant;   /* lender: reserved until return or abandonment */
    bool              charged;   /* Space: one object of the holder's share pays for it */
                                 /* (cap_charge); Bedrock's own installs pay nothing */
    bool room;                   /* Channel with SEND: it waits for room at the peer's queue, */
                                 /* one of its cell's pending sends, until the ROOM is noted */
                                 /* or the slot leaves the table (bedrock/mailbox.c, waiter_add) */
    bool     scoped_pull;        /* COUNTED: retire this handle’s unused credit when it leaves */
    uint32_t receiver; /* an endpoint held with RECV: 1 + the index of the cell's record */
                       /* of it in the table's records; 0 for every other slot */
};
_Static_assert(sizeof(struct cap) == 64, "a slot and its return claim fit a cache line");

/* The endpoints a cell may be counted on at once before it holds them
 * (endpoint_count_ahead). 5: the ports' ends, which init is counted on at
 * boot (bedrock/main.c, give_port, which asserts that the ports are no more). */
#define CAP_AHEAD_MAX 5

/* What a table grows by: slots, and records with them. 128 slots are
 * 8 KiB and their records 6 KiB: a cell of a few capabilities,
 * which most are, keeps its first step for life, and a cell of thousands
 * takes 14 KiB of its slot's share for 128 more. The share counts a step's
 * bytes: on a host of 16 KiB pages a step shares its pages with the steps
 * beside it, and the host backs up to a page more of slots and of records
 * than the share counts. */
#define CAP_STEP       128
#define CAP_STEP_BYTES (CAP_STEP * (sizeof(struct cap) + sizeof(struct receiver)))
_Static_assert(SYS_CAP_SLOTS % CAP_STEP == 0, "a table's steps reach every index there is");
/* The records a table has at most (struct receiver): one for each slot
 * that can hold a capability, since a cell holds RECV on no more endpoints
 * than it holds slots, and one for each endpoint it may be counted on
 * ahead of a slot. A table of top slots has top - 1 + CAP_AHEAD_MAX,
 * grown with its slots, so that a slot that enters finds a free record,
 * and what bounds a cell's records is its table. */
#define CAP_RECORDS_MAX (SYS_CAP_SLOTS - 1 + CAP_AHEAD_MAX)

/* A cell's capability table. Its slots and records are its cell slot's
 * span of one region that Bedrock maps at its start (cap_tables_init), room
 * for SYS_CAP_SLOTS slots and CAP_RECORDS_MAX records, of which the host
 * backs what the table has grown into: so the table never moves, and a
 * pointer to a slot or a record is good while it is in use, whatever the
 * table grows by meanwhile. top slots are made: a step at the cell's
 * start, then a step more where too few are free for what an op is about
 * to make (bedrock/cell.c, cell_cap_grow). Nothing reads past them. No step
 * goes back while the cell lives: a cell that once held tens of thousands
 * of capabilities, or was sent them, keeps their steps charged to its
 * slot's share until it ends (cap_table_end). */
struct cap_table {
    struct cap*      slots;   /* SYS_CAP_SLOTS of room; slot 0 is never used: index 0 is invalid */
    struct receiver* records; /* CAP_RECORDS_MAX of room */
    uint32_t         top;     /* slots made, a multiple of CAP_STEP; 0 before the first start */
    uint32_t         free;    /* the free slots of those, 0..top - 1 */
    uint32_t         free_first;      /* the free slots, the last dropped first, through object */
                                      /* (struct cap); 0 for none */
    uint32_t ahead;                   /* records in use that no slot names yet, 0..CAP_AHEAD_MAX */
    uint32_t records_first;           /* the records in use, a list through cell_next: 1 + */
                                      /* the first's index; 0 for none */
    uint64_t         next_generation; /* 1..SYS_HANDLE_GENERATION_MAX, then 1 again */
    struct receiver* receiver_free;   /* the free records, through next; NULL for none */
};

/* The cell's records in use (struct receiver), a list: the first, and the
 * one after r; NULL past the last. Bound a walk by the records made. */
static inline struct receiver* cap_records_first(struct cap_table* t) {
    return t->records_first == 0 ? NULL : &t->records[t->records_first - 1];
}
static inline struct receiver* cap_records_next(struct cap_table* t, const struct receiver* r) {
    return r->cell_next == 0 ? NULL : &t->records[r->cell_next - 1];
}

/* The region of every cell slot's table, mapped at Bedrock's start: address
 * space the host backs a page at a time where tables grow. -1 after
 * printing why, if the host refuses. */
int64_t cap_tables_init(void);
/* The table of cell slot index: its span of the region, where the slot is
 * made (bedrock/main.c, slot_make). Nothing made yet: top 0. */
void cap_table_place(struct cap_table* t, uint32_t index);
/* A cell's start: the first step, every slot and every record free. No
 * record of the table is in use: an endpoint would list it still. */
void cap_table_init(struct cap_table* t);
/* A step more: CAP_STEP slots and their records, each written as it goes
 * onto its free list, which has the host back their pages here. 0, or
 * SYS_E_FULL when the table has every index there is. The caller asked
 * the slot's share and the machine's room for CAP_STEP_BYTES. */
int64_t cap_table_grow(struct cap_table* t);
/* What the table holds past its first step, in bytes: its part of its
 * slot's share. */
uint64_t cap_table_bytes(const struct cap_table* t);
/* A cell's end, after its every slot left: what it was counted on ahead of
 * a capability that never came is forgotten, and then no slot is in use,
 * no record is, and every record is on the free list. The pages past the
 * first step go back to the host, and the table is its first step again,
 * which the next cell's start writes anew. */
void cap_table_end(struct cap_table* t);
/* A free slot naming object with rights: its handle. The slot alone: the
 * object's counts are object_hold's and the cell's record of an endpoint
 * is endpoint_enter's. The caller made sure of the slot
 * (bedrock/cell.c, cell_cap_grow): none free is a bug. */
int64_t cap_alloc(struct cap_table* t, uint32_t object, uint32_t rights);
/* The slot a handle names, if the handle is well formed, current and names
 * an object of the given kind (0: any kind). NULL otherwise. */
struct cap* cap_lookup_reserved(struct cap_table* t, uint64_t handle);
struct cap* cap_lookup(struct cap_table* t, uint64_t handle, uint32_t kind);
/* The handle of a slot of t. */
int64_t cap_handle(const struct cap_table* t, const struct cap* c);
/* Retires the slot onto t's free list: its handle is refused until the
 * table has gone round and filled the slot at its generation again
 * (cell/sys.h, SYS_HANDLE). */
void cap_drop(struct cap_table* t, struct cap* c);

/* Maps the pool of the small Memory objects, and reserves the object
 * table and its queues, with no entry made. -1 after printing why, if the
 * host refuses. */
int64_t objects_init(void);
/* A table by object index, row bytes an index, for a file that keeps one:
 * Bedrock's address space for every index there is. A step of the object table
 * asks the machine's room for its rows of every such table with its
 * entries and writes them zero, so the host backs the rows of every entry
 * made and none past them. After objects_init and before the first
 * object; NULL after printing why, if the host refuses. */
void* objects_side_table(uint64_t row);
/* Every maker below takes the slot to charge, owner, and its share, or
 * OBJECT_OWNER_BEDROCK and NULL for an object of Bedrock's own; a new object has no
 * holder yet (object_hold).
 *
 * A Memory object of size bytes (a multiple of SYS_PAGE_SIZE to
 * SYS_MEMORY_SIZE_MAX, checked by the caller), every byte zero: one of a
 * block or more in a mapping of its own, a smaller one from the pool.
 * Its index, or SYS_E_FULL when the table has no entry, the share no room
 * for what the object takes and its entry, the machine no memory for it
 * (bedrock/room.h), the pool no run of units for a small one, or the host no
 * mapping for a large one. */
/* Private, frozen startup Memory changes owner only on Instance admission.
 * Ordinary capability moves and same-image spawns retain the owner's charge. */
uint64_t object_memory_charge(const struct object* o);
void    object_adopt_memory(struct object* o, struct share* from, uint32_t owner, struct share* to);
int64_t object_create_memory(uint64_t size, uint32_t owner, struct share* share);
/* The Memory objects' part of what Bedrock has promised and the host has not
 * backed (bedrock/room.h). An object's bytes are promised whole when it is
 * made, and taken from the host when a cell or Bedrock touches them, which Bedrock
 * is not told of. For the pool: the bytes the host has no page for in
 * the blocks that hold an object; a sum that rises by what a new object's
 * blocks lack and falls by what a freed block lacked when it went. For
 * the objects of a block or more: the sum of each one's part (struct
 * object, owed), its whole promise when it is made, a mapping new from
 * the host holding no page, and off the sum when it is freed, with no
 * read of the host. memory_owed is the two sums, never below what is
 * owed. memory_recount gives the pool's blocks that hold no object back
 * to the host, then asks the host, for each block of the pool that
 * holds an object and each large object that was not found whole before
 * (room_absent, 1.2 us for each 2 MiB on the Mac,
 * docs/measurements/memory-room.md), and is the sum from then on: for
 * room_has, when the sum alone would say no. */
uint64_t memory_owed(void);
uint64_t memory_recount(void);
/* The free entries objects_room keeps made while the machine has room for
 * a step, the most it is asked about, and what a trim of the table keeps
 * free (bedrock/cap.c, table_trim): more than a caller asks about at once, of
 * which init's objects at boot are the most (bedrock/main.c, give_init). */
#define OBJECTS_AHEAD 64
/* Whether the owner may make n objects now, 1 to OBJECTS_AHEAD: its
 * share, NULL for Bedrock's own, and its chain have room for what they cost
 * (objects_charge), and the table has n free entries, after a step
 * more where few are free and the machine has room for one (bedrock/room.h). No is SYS_E_FULL to
 * the caller's cell. A yes holds until the objects are made, whatever the room is asked in between,
 * and while nothing else is charged to the share. */
int objects_room(const struct share* share, uint32_t n);
/* Whether share has room for n objects more that it pays for and does not
 * make: a Space capability each, or an object bound to a blob table
 * (share_pay). */
int share_room(const struct share* share, uint32_t n);
/* The entries the table has now, in use or free: every index below it is
 * an entry, for a walk of the table. And those of them that are free. */
uint32_t objects_made(void);
uint32_t objects_free(void);
/* Whether the owner may make a Channel now: its share has room for two
 * entries and two queues, the table has the entries (objects_room), and
 * the machine has room for the queues that the entries they take have
 * not kept. Asked right before object_create_channel, with no object
 * made in between. */
int channels_room(const struct share* share);
/* Two Channel endpoint objects, each the other's peer, with empty queues
 * and the depth (0..SYS_CHANNEL_DEPTH, checked by the caller); the caller
 * checked channels_room(), or at boot, where the machine has the room,
 * objects_room() for two. */
void object_create_channel(
    uint32_t depth, uint32_t owner, struct share* share, uint32_t* endpoint0, uint32_t* endpoint1);
/* The one object for a space (a store index), shared by every capability
 * to it while one exists: its index, or -1 when it has none now. */
int64_t object_find_space(uint32_t space);
/* The Space object with the lowest index of from or above, or -1: every
 * Space object, each once, in a walk of the table from 0. */
int64_t object_next_space(uint32_t from);
/* The Cell object of the lowest index that the cell holder's table holds
 * and that has an event waiting for it (struct object, tell), or -1: a
 * walk of the object table, whatever the holder's table holds. */
int64_t object_next_told(uint32_t holder);
/* A new object for a space, Bedrock's own: its index, or SYS_E_FULL when the
 * table is full. What pays for it is each capability a cell's op makes
 * to it (cap_charge). */
int64_t object_create_space(uint32_t space);
/* A Space capability k, in the table of a cell charged to share or about
 * to enter it, is charged to that share from now on: one object, as an
 * object of the share's own takes (objects_charge); the caller checked
 * the share has room (share_room). cap_uncharge gives the charge back, if
 * k has one; share_pay and share_repay are the same for the capabilities
 * of a message, which have no slot of a table to say so (struct message,
 * payer). */
void cap_charge(struct share* share, struct cap* k);
void cap_uncharge(struct share* share, struct cap* k);
void share_pay(struct share* share, uint32_t n);
void share_repay(struct share* share, uint32_t n);
/* The objects for the display (docs/m4.md 2), the input (docs/m5.md 3) and
 * the Instance (docs/m6.md 1), Bedrock's own: the index, or SYS_E_FULL. */
int64_t object_create_display(void);
int64_t object_create_input(void);
int64_t object_create_instance(void);
int64_t object_create_clipboard(void);
/* The object for a spawned cell (docs/mailbox.md 6): its index, or SYS_E_FULL. */
int64_t object_create_cell(
    uint32_t cell, uint64_t incarnation, uint32_t owner, struct share* share);
/* At the end of a run: the entries in use and the pool's units taken, which
 * are Bedrock's own once every cell has ended and released what it held. */
void objects_report(void);
/* The object at the index of a live object (one a capability names). */
struct object* object_at(uint32_t index);
/* A capability to object was made (object_hold), or destroyed
 * (object_release): the count of its holders, and for an endpoint the
 * counts of the close rule (ENDPOINT_NO_SENDERS and ENDPOINT_NO_RECEIVERS
 * below, which object_release returns). After a release that leaves no holder,
 * object_unheld says so and the caller frees the object: at once
 * (object_free), or for an endpoint once its queue is discarded and its
 * peer has no holder either (endpoint_pair_free). */
void     object_hold(uint32_t object, uint32_t rights);
uint32_t object_release(uint32_t object, uint32_t rights);
int      object_unheld(uint32_t object);
/* Frees an object nothing holds that is not an endpoint: a Memory
 * object's units go back to the pool, zero; the entry is free; share, the
 * owner's or NULL for Bedrock's, is charged no longer. */
void object_free(uint32_t object, struct share* share);
/* A blob table's objects (cell/sys.h, SYS_OP_ASSETS_BIND). object_bind:
 * count objects, 1 to SYS_ASSET_OBJECTS_MAX, are the Memory's from here
 * on, after those it has, in that order, Bedrock holding SEND for a pager and READ otherwise: 0;
 * SYS_E_FULL at SYS_ASSET_TABLES_MAX bound Memory objects or past
 * SYS_ASSET_OBJECTS_MAX objects bound to tables no share pays for yet,
 * SYS_E_INVALID past SYS_ASSET_OBJECTS_MAX objects a Memory, with nothing
 * held. object_bound: the object at index, or SYS_E_INVALID for a Memory
 * with none there. object_bound_count: how many objects a Memory has
 * bound, and into payer the slot that pays for them, OBJECT_OWNER_BEDROCK for
 * none yet. object_bound_adopt: a frozen table's objects one each of to,
 * owner's share, from here on, and no longer of from, the share that paid
 * for them, NULL for none, as object_adopt_memory moves the table's own
 * charge; the caller checked to has room. object_unbind,
 * of what a freed Memory's bound field held: its objects into objects,
 * room for SYS_ASSET_OBJECTS_MAX, its payer, and how many; the caller
 * repays the payer's share and releases Bedrock's hold of each. */
static inline uint32_t bound_rights(uint32_t object) {
    return object_at(object)->kind == SYS_OBJ_CHANNEL ? SYS_RIGHT_SEND : SYS_RIGHT_READ;
}
int64_t  object_bind(uint32_t memory, const uint32_t* objects, uint32_t count);
int64_t  object_bound(uint32_t memory, uint64_t index);
uint32_t object_bound_count(uint32_t memory, uint32_t* payer);
void     object_bound_adopt(uint32_t memory, struct share* from, uint32_t owner, struct share* to);
uint32_t object_unbind(uint32_t bound, uint32_t* objects, uint32_t* payer);
/* The same for an endpoint and its peer, both with no holder and empty
 * queues: 1 when they were freed, 0 when the peer is still held. */
int endpoint_pair_free(uint32_t endpoint, struct share* share);
/* Whether the entry at index, any index of the table, is an endpoint with
 * no holder; 0 also for an entry that is free: the peer of a pair that
 * was freed is. */
int endpoint_unheld(uint32_t index);
/* The queue of messages waiting at a Channel endpoint object. */
struct queue* object_queue(uint32_t index);

/* The holders of an endpoint by right (docs/mailbox.md 2), kept by
 * object_hold and object_release: a capability with rights on it was made
 * (CHANNEL_CREATE, CAP_CLONE, Bedrock's own), or destroyed (CAP_DROP, a cell's
 * end, a discarded message), and which counts reached zero by it; 0 for
 * an object that is not an endpoint. */
#define ENDPOINT_NO_SENDERS   1
#define ENDPOINT_NO_RECEIVERS 2
/* The slot k of cell's table t was made, or is about to go (cap_alloc,
 * cap_drop): for an endpoint held with RECV, the cell's record of it and
 * the record's count of the cell's slots. The record is made with the
 * cell's first slot, standing, at its place in the endpoint's list, and
 * goes with its last, so that the cell is standing again if it ever holds
 * one again; a record the cell was counted ahead by is taken up by its
 * first slot. endpoint_enter finds the cell's record, or the place of a
 * new one, by a walk of the endpoint's list. Nothing for a slot that is
 * not an endpoint's with RECV. */
void endpoint_enter(struct cap_table* t, struct cap* k, uint32_t cell);
void endpoint_leave(struct cap_table* t, struct cap* k);
/* The record of the slot k of t, which names an endpoint with RECV: what
 * endpoint_enter left in the slot, in use, the endpoint's, holding a slot.
 * Good until the cell's last slot for the endpoint leaves. */
struct receiver* cap_receiver(struct cap_table* t, const struct cap* k);
/* cell, whose table t is, is counted on the endpoint object, with no
 * credit, before it holds a slot there: for an endpoint nobody holds yet,
 * whose first capability is on its way to that cell. The cell's first
 * slot takes the record up. */
void endpoint_count_ahead(uint32_t object, struct cap_table* t, uint32_t cell);
/* The first record of the endpoint o's list whose cell's index is from or
 * above, or NULL: where a walk of the list goes on after a call that may
 * have changed it, a walk of the list from its first. */
struct receiver* endpoint_receiver_from(const struct object* o, uint64_t from);
/* The list of the endpoint object is what it must be: its records in use
 * and the endpoint's, in the order of their cells, no cell twice, each
 * linked both ways, as many as the count says. For the cold places.
 * Nothing for an object that is not an endpoint. */
void endpoint_check(uint32_t object);

/* The endpoints whose queues nothing can ever take, though a receiver is
 * counted (docs/mailbox.md 3): every RECV on them is inside a queued
 * message that only such a RECV could take, as when two Channels each
 * hold the other's last RECV. The endpoints a RECV in a table reaches are
 * those the tables hold, which the endpoints' own lists of receivers say
 * with no walk of the cells, and, from there, the ones inside the queues
 * of the reached, each once; the rest that count a receiver and are not
 * discarded yet are written at out, room for every object, and counted.
 * Bedrock holds no RECV, so it reaches none. */
uint32_t reach_unreached(uint32_t* out);
/* Whether the entry at index, any index of the table, is an endpoint that
 * counts a receiver; 0 also for an entry that is free. */
int endpoint_receiving(uint32_t index);
/* The next message sequence number: send order across every endpoint. */
uint64_t message_seq_next(void);
/* Appends a message: the payload and the capabilities are copied now, the
 * send not pending, and no share paying for its Space capabilities, which
 * a cell's send names after (struct message, payer). The message, or NULL
 * when the queue is full. */
struct message* queue_push(
    struct queue*         q,
    const uint8_t*        payload,
    uint64_t              size,
    const struct msg_cap* caps,
    uint32_t              ncaps,
    uint32_t              sender,
    uint64_t              sender_incarnation,
    uint64_t              sender_handle);
/* The capabilities inside the queue's messages, in transit. */
uint32_t queue_caps(const struct queue* q);
/* The oldest message, or NULL when empty. */
struct message* queue_peek(struct queue* q);
/* The message at position i from the oldest; i < count. */
struct message* queue_at(struct queue* q, uint32_t i);
/* Removes the oldest message; the queue was not empty. */
void queue_pop(struct queue* q);
/* Removes the newest message: a send with SYS_MSG_NOW that could not
 * complete (docs/mailbox.md 3); the queue was not empty. */
void queue_pop_last(struct queue* q);

#endif /* BEDROCK_CAP_H */
