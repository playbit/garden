/* cell/sys.h: the ABI between sv and cells. The single source of truth: sv and
 * the cell runtime both include it and neither redefines anything in it.
 *
 * Usable from C11 and from assembly. Assembly sees the constants and the
 * offsets; the structs and the static assertions that pair the offsets with
 * the structs are C only.
 *
 * Pointers that cross the cell boundary are IPAs carried as uint64_t, never
 * as C pointers. sv bounds-checks every one against the cell's committed
 * RAM before use (SYS_CELL_RAM_SIZE) and treats every byte it reads from a
 * cell as untrusted input.
 */
#ifndef CELL_SYS_H
#define CELL_SYS_H

/* Integer constants need a 64-bit suffix in C and no suffix in assembly. */
#ifdef __ASSEMBLER__
    #define SYS_U64(x) x
#else
    #define SYS_U64(x) x##ULL
#endif

/* ---- Guest memory map (IPA) ------------------------------------------- */

/* RAM memslot. One GiB up so the first GiB stays free for device windows
 * (the doorbell); the same split as the common arm64 "virt" layout. */
#define SYS_CELL_RAM_IPA SYS_U64(0x40000000)

/* 511 GiB, to 512 GiB: the rest of level-0 entry 0 of the cell's map, its
 * first GiB in blocks of 2 MiB and each GiB after it a level-1 block
 * entry (cell/mmu.S), and the first half of the 40 bits of
 * guest-physical addresses, the window regions having the second.
 * More than any machine this runs on holds, so that what a cell may hold
 * of memory is the machine's to say and its slot's share's (below) and no
 * constant's: a program's tables can be .bss as large as a compiler's,
 * 118 MiB of them for the source cell (apps/source.c, WORK_BYTES), and
 * the data stacks' page pool goes on past them for as long as sv gives
 * it memory. RAM is address space before it is memory: the host backs a
 * page at its first touch, and sv asks the machine for what a cell
 * commits (below). Of the host's address space a slot keeps 1 GiB and a
 * block, for RAM's first GiB, 128 TiB for every index there is
 * (SYS_CELL_INDEX_LIMIT), half of what a process has on a host of 48-bit
 * addresses; a cell that commits past it has an extent more at a time
 * for as long as it lives (sv/cell.c, ram_extent). A multiple of 64 KiB
 * so the memslots work unchanged on 4 KiB, 16 KiB and 64 KiB host kernels
 * (Raspberry Pi OS uses 16 KiB pages).
 *
 * What sv guarantees of it when a cell starts: the binary at its base, the
 * boot state at the end of its first GiB (SYS_BOOT_END: the completion
 * queue's pages, the boot info and the ring, below), and every other byte
 * zero. The cell's runtime relies on it: it does not zero .bss
 * (cell/start.S), so that RAM a program never touches is RAM the host
 * never backs.
 *
 * What sv commits of it, a memslot over each part: at the start the
 * blocks from its base that the binary's word names (SYS_BINARY_RAM), and
 * the boot state from SYS_STACK_BOTTOM to SYS_BOOT_END; every other unit
 * (SYS_RAM_UNITS, below) at the cell's first load or store in it, which
 * leaves the cell for sv (sv/cell.c, ram_access). Only in order: the
 * unit after the highest one committed. RAM past the start's blocks is
 * the page pool's, which hands its pages out from the lowest up
 * (cell/stack.c), so its first touches arrive one unit after another,
 * and a first touch anywhere else is a stray store, refused like the
 * guard: it would otherwise commit, and promise, up to 512 MiB that
 * nobody asked for. The 832 KiB below the native stack is never
 * committed: a touch there, an overflow of the native stack, is handed
 * back to the cell as an external abort, which its vectors take to the
 * fault record.
 *
 * What the machine is asked for (sv/room.h): every block past the first
 * two, the start's and those of a unit committed at a first touch, is
 * promised whole and charged to the slot's share of memory, to which its
 * cells' Memory objects are charged too (SYS_MEMORY_SIZE_MAX, below): an
 * eighth of what the machine held at
 * sv's startup, or what the CELL_START that began in the slot named
 * (struct sys_cell_start, ram_share), so that a cell that needs more than
 * an eighth can be given it by whoever starts it, and one that runs away
 * still ends at an eighth. A share is a limit and no reservation: the
 * machine's room is asked all the same.
 * A start the share or the machine cannot hold is SYS_E_FULL to SPAWN and
 * CELL_START; a unit at a first touch is refused like the guard, the
 * external abort in the store's place, and the cell's vectors write the
 * stack's line before its fault record (cell/stack.c, cell_stack_refused).
 * There is no op: a program sees a refusal as its cell's end. */
#define SYS_CELL_RAM_SIZE SYS_U64(0x7FC0000000)
#define SYS_CELL_RAM_END  (SYS_CELL_RAM_IPA + SYS_CELL_RAM_SIZE) /* 0x8000000000 */

/* The end of RAM's first GiB, where RAM ended while it was 1 GiB. The boot
 * state ends here and keeps its addresses: it is the last block of the
 * first GiB, which the page pool steps over (cell/stack.c). Decision: not
 * moved to RAM's end or to its base. At the end, 510 GiB from the binary,
 * it would be in a GiB of its own, a stage-2 table more of the host's for
 * every cell; at the base it would move every binary's address. Where it
 * is, a cell that stays under 1 GiB has the memslots and the host's
 * mappings it had. The price: a binary's static data ends below this
 * block (SYS_RAM_BLOCKS_MAX). */
#define SYS_BOOT_END SYS_U64(0x80000000)

/* The binary is loaded at RAM base and _start is its first byte. */
#define SYS_CELL_ENTRY_IPA SYS_CELL_RAM_IPA

/* Doorbell: one 4 KiB page inside the device GiB with no memslot behind it,
 * so every access leaves the cell as KVM_EXIT_MMIO. The cell maps exactly
 * this page as Device-nGnRnE at stage 1 and nothing else below RAM, so a wild
 * access anywhere else faults inside the cell instead. 0x09000000 is the
 * first MMIO window of the arm64 "virt" layout, recognisable in dumps. */
#define SYS_DOORBELL_IPA  SYS_U64(0x09000000)
#define SYS_DOORBELL_SIZE SYS_U64(0x1000)

/* Ring: the last 64 KiB of RAM's first GiB. 64 KiB is one host page on 64 KiB kernels and
 * a whole number of pages on 4 KiB and 16 KiB kernels. */
#define SYS_RING_IPA  (SYS_BOOT_END - SYS_U64(0x10000)) /* 0x7FFF0000 */
#define SYS_RING_SIZE SYS_U64(0x10000)

/* Boot info: the 64 KiB below the ring, written by sv before boot. Only the
 * first 112 bytes carry data; a whole 64 KiB keeps it on host pages distinct
 * from the ring on any host page size. */
#define SYS_BOOT_INFO_IPA (SYS_BOOT_END - SYS_U64(0x20000)) /* 0x7FFE0000 */

/* The completion queue (CQ): the 64 KiB below the boot info, SYS_CQ_ENTRIES
 * events of one page each (struct sys_event), written by sv as messages
 * arrive for the cell and read by the cell in place. The counters are in
 * the ring header. */
#define SYS_CQ_IPA     (SYS_BOOT_END - SYS_U64(0x30000)) /* 0x7FFD0000 */
#define SYS_CQ_SIZE    SYS_U64(0x10000)
#define SYS_CQ_ENTRIES 16

/* The native stack: 1 MiB, growing down from the CQ; set by the cell's
 * _start. 16-byte aligned, as AAPCS64 and SCTLR_EL1.SA require. Exactly
 * 1 MiB, not at least, so that the page pool is every page from the end of
 * .bss to its bottom (docs/stacks.md 3); cell/cell.ld asserts that the
 * binary and .bss leave at least SYS_POOL_MIN of pool below it. */
#define SYS_STACK_TOP    SYS_CQ_IPA
#define SYS_STACK_SIZE   SYS_U64(0x100000)
#define SYS_STACK_BOTTOM (SYS_STACK_TOP - SYS_STACK_SIZE) /* 0x7FED0000 */

/* The last block of RAM's first GiB: the native stack's guard, 832 KiB
 * that no memslot ever covers, then the boot state from SYS_STACK_BOTTOM,
 * committed at the start as a memslot of its own. The blocks below it are
 * the ones a start may commit, SYS_RAM_BLOCKS_MAX of them, and the page
 * pool steps over this one. */
#define SYS_BOOT_BLOCK_IPA (SYS_BOOT_END - SYS_BLOCK_SIZE) /* 0x7FE00000 */
#define SYS_RAM_BLOCKS_MAX 511

/* The unit sv commits at a first touch, by its offset from RAM's base
 * (sys_ram_unit_of, below): a block, 2 MiB, in the first 2 GiB, unit i
 * being block i; and from there a size that doubles each time the offset
 * does, 512 units to a doubling: 4 MiB from 2 GiB, 8 MiB from 4 GiB, and
 * so on to 512 MiB from 256 GiB. So a unit past 2 GiB is at most 1/512 of
 * the RAM below it, which is what promising it whole overshoots by, and a
 * cell has SYS_RAM_UNITS memslots for its RAM at the most, 3,583 when it
 * holds 64 GiB, where the host allows a VM 32,767 (sv/cell.h,
 * CELL_RAM_MEMSLOT): blocks alone would end at 56 GiB, and a memslot does
 * not grow. Unit 511 is the boot state's block, never committed as one.
 *
 * The numbers, which the assertions at this file's end tie to RAM's size
 * and to each other, since sys_ram_unit_of takes a logarithm that is right
 * only while they hold: a GiB is SYS_RAM_UNIT_STEP blocks, so a doubling
 * is that many units; the units of one block are RAM's first 2 GiB, two
 * steps, where the offset's logarithm in GiB is 1 and the doublings
 * begin; there are SYS_RAM_UNIT_DOUBLINGS of those, the last cut short by
 * RAM's end at SYS_RAM_UNIT_LAST units. */
#define SYS_RAM_UNIT_STEP      512
#define SYS_RAM_UNIT_BLOCKS    (2 * SYS_RAM_UNIT_STEP) /* 1,024 */
#define SYS_RAM_UNIT_DOUBLINGS 8
#define SYS_RAM_UNIT_LAST      510
#define SYS_RAM_UNITS                                                       \
    (SYS_RAM_UNIT_BLOCKS + (SYS_RAM_UNIT_DOUBLINGS - 1) * SYS_RAM_UNIT_STEP \
     + SYS_RAM_UNIT_LAST) /* 5,118 */

/* The binary's word at this byte, which cell/start.S branches over: the
 * blocks of RAM from its base that its runtime touches before main, the
 * binary, .bss and SYS_POOL_MIN of the page pool, rounded up to a block
 * (cell/cell.ld computes it). sv reads it from the binary at every start,
 * refuses a binary whose word is below its own blocks or past
 * SYS_RAM_BLOCKS_MAX, and commits those blocks, at least two, before the
 * cell runs, so that no access the host cannot hand to sv happens there:
 * a fetch of an instruction and a walk of a translation table outside
 * every memslot the host turns into an external abort in the cell, with
 * no exit (Linux 7.3.3, arch/arm64/kvm/mmu.c, kvm_handle_guest_abort). */
#define SYS_BINARY_RAM 8

/* The binary's flags, 32 bits at this byte, before its word, which
 * cell/start.S branches over too: what the program says of itself that
 * sv holds a start to. The value of the absolute symbol cell_binary_flags
 * when the program defines one, which lang does, and 0 when it does not,
 * the value a weak reference to it takes. sv reads them with the word at
 * every start and refuses a binary with a bit it does not know. */
#define SYS_BINARY_FLAGS 4
/* The program keeps persistent roots, which it writes in its default
 * store's table at its start and at its commits (docs/lang.md 3): the
 * store has one writer. sv refuses its start with SYS_E_BUSY while a
 * capability with WRITE to the default store the start would get is
 * held other than the replicator's, in a live cell's table or in a
 * message in transit (docs/kv.md 5): another cell of the program, or one
 * it gave the handle to. A cell it spawns without a word gets the store
 * with READ alone. A start under fork= gets a fork that nobody holds.
 * lang sets it in every program with a root, as the literal 1, which the
 * C it writes holds to this value. */
#define SYS_BINARY_ONE_WRITER 1

/* sv aligns the host address of every memslot to this, so one binary works on
 * 4 KiB, 16 KiB and 64 KiB host kernels. */
#define SYS_MEMSLOT_ALIGN SYS_U64(0x10000)

/* ---- Cells and scheduling (docs/m1.md 2.4) ---------------------------- */

/* A cell's index, the slot it runs in, is below this: what every op,
 * message and record that names a cell carries, in 32 bits. How many cells
 * run at once is no constant: sv's table of slots grows as cells start, and
 * sv asks the machine's memory at each start whether it holds one more
 * (sv/main.c, "The cells' limit"); this bounds the table's directory.
 * 131,072: a small cell is 0.40 to 0.44 MiB of the host's memory
 * (docs/measurements/gc-sections.md), so the index space is 51 to
 * 56 GiB of them, more than a host this runs on has; its two
 * descriptors a cell are a quarter of the kernel's default ceiling for a
 * process, 1,048,576 (fs.nr_open); and the directory, a pointer for every
 * 64 slots, is 16 KiB of sv. Not more, since nothing could use it, and a
 * larger number is this line and nothing else. What a host reaches first
 * on the way there is the kernel's count of a process's mappings, 65,530
 * by default (vm.max_map_count): a slot from the eighth on is five of
 * them, its RAM's two small-page ends, the blocks between, the mapping's
 * slack and its vCPU's exit record, so some 13,000 slots, and the start
 * past them is one the host refuses (docs/m6.md 5). A cell that ends
 * leaves its slot to the next start (docs/m6.md 5). */
#define SYS_CELL_INDEX_LIMIT 131072

/* The latest a flush begins after a COMMIT without SYNC, or once the flush
 * being written then has ended (docs/m2.md 3): sv's one-shot tick. The
 * host's scheduler preempts cells; nothing of sv's does (docs/m3.md 3). */
#define SYS_FLUSH_NS 10000000 /* 10 ms */

/* ---- Capabilities (docs/m1.md 2.1) ------------------------------------ */

/* The slots a cell's table grows to, and the objects in all of sv. A
 * table starts with a step of slots and grows a step at a time as its
 * cell takes capabilities, each step charged to its slot's share of RAM
 * (sv/cap.h, CAP_STEP), and gives them back at the cell's end: 65,536,
 * every index a handle has (SYS_HANDLE), so 65,535 capabilities at once,
 * slot 0 being none, where the share has room; a network server holds a
 * handle a connection. The object table is allocated at startup. A slot is
 * retired by CAP_DROP and filled again under another generation
 * (SYS_HANDLE); an object lives while a capability names it, in a table or
 * in a queued message, and its entry is the next object's after that.
 * 1024 objects: spaces are few even when blocks are many (docs/m2.md 5),
 * and a slot's share below is an eighth of the table. */
#define SYS_CAP_SLOTS   65536
#define SYS_OBJECTS_MAX 1024
/* A slot's share of the table: the objects its cells' ops made (MEM_CREATE
 * one, CHANNEL_CREATE two, SPAWN one and a named spawn's table one, the
 * first capability to a space one) that are not freed yet; an op that
 * would pass it is SYS_E_FULL. An eighth, however many cells there are: the cells of one share do
 * not take the table from the others. Init makes Channels for the cells it wires, each two objects
 * of its own share, so its share is what bounds the cells it wires at once, a SYS_E_FULL it passes
 * on (apps/init.c, INIT_CELLS_MAX). A spawned cell has no share of its own: what it makes is
 * charged to the slot its spawner is charged to, for its life, so that a booted or started cell and
 * every cell spawned under it have one share between them, and a program gains nothing by spawning
 * into the slots that are free. A quota and no reservation: the table can still be full when eight
 * slots are at theirs. What sv makes for itself (a cell's binary, its heap's and its binary's
 * store's Space objects, the ports) is charged to no slot; a named spawn's table is the spawner's
 * to have, one a word. */
#define SYS_OBJECTS_SHARE (SYS_OBJECTS_MAX / 8)

/* A handle names a slot of the cell's table: the index in bits 0..15, the
 * slot's generation in bits 16..62, bit 63 zero so that a handle is a
 * positive int64_t result. Index 0 and generation 0 are invalid. A slot
 * that is filled takes its table's next generation, 1 to
 * SYS_HANDLE_GENERATION_MAX and then 1 again: a generation for every
 * capability that ever enters the table, by an op of the cell's own or in
 * a message, and none given back by a drop. So a handle to a retired slot
 * is refused until the table has gone round and filled that slot at that
 * generation again. The generation catches a use after a drop, which no
 * correct program makes, and nothing ends for its going round: a table is
 * never out of generations, whatever another cell sends it. 16 bits of
 * index: a table's 65,535 capabilities (SYS_CAP_SLOTS). 47 bits of
 * generation: a cell that does nothing but CAP_CLONE and CAP_DROP, 86 ns
 * a pair (docs/measurements/handle-wrap.md), goes round in 140 days; a
 * program that keeps a handle's value after the handle left the cell may
 * take a later capability for it then. */
#define SYS_HANDLE_INDEX_BITS         16
#define SYS_HANDLE_GENERATION_MAX     ((SYS_U64(1) << 47) - 1)
#define SYS_HANDLE(generation, index) (((generation) << SYS_HANDLE_INDEX_BITS) | (index))
#define SYS_HANDLE_INDEX(h)           ((h) & ((SYS_U64(1) << SYS_HANDLE_INDEX_BITS) - 1))
#define SYS_HANDLE_GENERATION(h)      ((h) >> SYS_HANDLE_INDEX_BITS)

#define SYS_OBJ_MEMORY  1 /* host pages a cell maps (docs/m1.md 2.2)            */
#define SYS_OBJ_CHANNEL 2 /* one endpoint of a Channel: a mailbox where the     */
                          /* messages sent on the peer endpoint queue for the   */
                          /* cells holding RECV on it (docs/mailbox.md 1)       */
#define SYS_OBJ_SPACE   3 /* a persistent space: blocks on the store (docs/m2.md 1) */
#define SYS_OBJ_DISPLAY 4 /* the display: a mode, two frame buffers, presents (docs/m4.md 2) */
#define SYS_OBJ_INPUT   5 /* the input devices as one source of records (docs/m5.md 3) */
#define SYS_OBJ_SYSTEM \
    6 /* the system: READ is the inspector, WRITE changes what runs (docs/m6.md 1) */
#define SYS_OBJ_CELL \
    7 /* a cell SPAWN started: WRITE alone, whose drop ends the cell (docs/mailbox.md 6) */

#define SYS_RIGHT_READ  0x1 /* Memory, space: the cell may read the pages */
#define SYS_RIGHT_WRITE 0x2 /* Memory, space: the cell may write them; never on a clone */
#define SYS_RIGHT_SEND  0x4 /* Channel endpoint: the cell may MSG_SEND on it */
#define SYS_RIGHT_RECV  0x8 /* Channel endpoint: messages sent to it reach the */
                            /* cell: standing, or by MSG_RECV (docs/mailbox.md 4) */

/* ---- Messages (docs/mailbox.md 3, 4, 5) ------------------------------- */

/* Payload bytes per message: SYS_PAGE_SIZE minus the 96-byte header of a
 * struct sys_event, so that an event, a CQ entry, is exactly one page. */
#define SYS_MSG_MAX 4000

/* Handles one message moves (docs/mailbox.md 5; Decision 8 of
 * docs/mailbox.md 13): a request with its reply channel and a Memory
 * object is a few; eight keep the event's header at 96 bytes, and the
 * array is in every event. */
#define SYS_MSG_CAPS 8

/* The slots of an endpoint's queue: one page of payload each. A send into
 * a queue with all 16 used is SYS_E_FULL; nothing in sv ever waits for
 * room. The depth CHANNEL_CREATE sets, 0 to SYS_CHANNEL_DEPTH, is how many
 * of them are the buffer a send completes into at once (docs/mailbox.md
 * 3); a Channel sv makes has depth 16. */
#define SYS_CHANNEL_DEPTH 16

/* Sends a cell may have pending at once, counting the TAKEN and CLOSED
 * events they will produce until those are on its CQ: a send beyond it is
 * SYS_E_FULL. 128: the language's coroutine table has 128 slots and a
 * coroutine parks on at most one send (docs/mailbox.md 3; Decision 13 of
 * docs/mailbox.md 13). */
#define SYS_SENDS_PENDING_MAX 128

/* MSG_SEND's slot flag: succeed only if the send would complete at once,
 * else SYS_E_FULL with nothing queued (docs/mailbox.md 3). */
#define SYS_MSG_NOW 0x1
/* MSG_RECV's slot flag, with b = 0: the cell's credits on the endpoint are
 * cleared (docs/mailbox.md 4). */
#define SYS_RECV_CANCEL 0x1

/* ---- Memory objects and the window region ----------------------------- */

/* Object sizes are multiples of the smallest page any host has. */
#define SYS_PAGE_SIZE SYS_U64(0x1000)

/* A Memory object is as large as its maker asks, to SYS_MEMORY_SIZE_MAX,
 * the window region a cell maps it in (SYS_WINDOW_SIZE, below): what
 * bounds it is the machine's room and its slot's share, and no pool. sv
 * keeps one of a block or more in a mapping of its own, whose blocks are
 * the host's huge pages, and gives that back to the host when the
 * object's last capability is destroyed; the smaller ones it cuts from a
 * pool of its own in units of SYS_MEMSLOT_ALIGN, so that each can be a
 * memslot on any host page size, and clears when they are freed. The
 * pool is address space of sv's, twice what the objects of its table
 * hold at the most, so that it is not what refuses a small object before
 * the table, the share or the room does (sv/cap.c, POOL_SIZE).
 *
 * An object is promised whole when it is made: the machine is asked for
 * all of it then (sv/room.h), whatever a cell touches of it later, which
 * sv is not told of; one of a block or more as whole blocks, since the
 * host backs a block at the touch of a byte. And it is charged whole to
 * its slot's share of memory, the one RAM is charged to
 * (SYS_CELL_RAM_SIZE): what a slot's cells hold of RAM past their first
 * blocks, what the Memory objects they made hold, and their capability
 * tables past the first step of each (SYS_CAP_SLOTS), stay within the
 * share together, an eighth of the machine or what the start named. A
 * MEM_CREATE that would pass it is SYS_E_FULL, as a start is, and a unit
 * of RAM past it is refused. One number for a slot: a program holds a
 * large value as a data stack or as an object, and whoever gives it room
 * should not have to know which. Charged to the slot, not the cell, and
 * until the object is freed, whoever holds it by then: a cell cannot shed
 * its charge by handing what it made to another and ending, and no cell
 * is started in the slot until that holder lets go (a CELL_START that
 * names the slot is SYS_E_FULL, and SYS_CELL_ANY passes it over), so
 * that none is charged with memory it never made.
 * The slot is the cell's own, or for a spawned cell the one its spawner
 * is charged to, as SYS_OBJECTS_SHARE says. A quota and no reservation. */
#define SYS_MEMORY_SIZE_MAX SYS_WINDOW_SIZE

/* Where mapped objects appear inside a cell: 256 GiB from 512 GiB, the
 * third quarter of the 40 bits of guest-physical addresses, whose first
 * half is RAM's to grow into and whose last quarter is the space windows'
 * (SYS_SPACE_WINDOW_IPA), under level-0 entry 1 of the cell's stage-1
 * map, where an address is its own. sv picks each object's IPA inside it,
 * SYS_MEMSLOT_ALIGN aligned, and for a mapping of SYS_BLOCK_SIZE or more
 * at the same place in a block as its host memory, for the stage-2
 * blocks: up to a block less one unit of IPAs is skipped in front of each
 * such mapping. An IPA is handed out once in a cell's life. The cell
 * runtime maps each whole block of a mapping with one level-2 block entry
 * and the rest of it a page at a time, in tables it takes from the page
 * pool when a mapping first needs one (cell/mmu_window.c). 256 GiB: the
 * largest object a cell can map, and what a cell maps in its life, where
 * its slot's share of memory holds the tables, which are not given back
 * either: 4 KiB of the cell's RAM for each 2 MiB mapped by pages. */
#define SYS_WINDOW_IPA  SYS_U64(0x8000000000)
#define SYS_WINDOW_SIZE SYS_U64(0x4000000000)

/* ---- Persistent spaces (docs/m2.md) ----------------------------------- */

/* The block: 2 MiB, so that one block is one level-2 block entry in a cell's
 * tables, one memslot, one revision on disk and one hash (docs/m2.md 9). */
#define SYS_BLOCK_SIZE SYS_U64(0x200000)

/* A space is an array of blocks with an id sv assigns (docs/m2.md 1). The
 * one flag at SPACE_CREATE: stored for sync (docs/store.md); nothing reads
 * it in M2. An inspection says two more of a space (SYS_INSPECT_SPACES),
 * which SPACE_CREATE refuses: new, made by SPACE_CREATE and not yet named
 * by a COMMIT, and being deleted, found by no id and let go of once no
 * capability names it (docs/store_plan.md 13). */
#define SYS_SPACE_SYNCED   0x1
#define SYS_SPACE_NEW      0x2
#define SYS_SPACE_DELETING 0x4
/* SPACE_MAP's e (docs/kvr.md 2): the blocks at their committed revision,
 * read-only whatever the handle's rights and pinned there, each in a pool
 * unit of its own; 0 maps the live blocks. SYS_EVENT_REVISION says when
 * the space commits a newer one. */
#define SYS_SPACE_MAP_SNAPSHOT 0x1
/* The largest space a cell may map at once: every window it has. */
#define SYS_SPACE_BLOCKS_MAX 2048
/* Where mapped blocks appear in a cell: 2048 windows of one block from
 * 768 GiB, the start of the last quarter of the 40 bits of
 * guest-physical addresses, one memslot each, allocated in runs for a
 * SPACE_MAP so that a run is one array. The quarter below it, from
 * 512 GiB, is the Memory objects' windows' (SYS_WINDOW_IPA): the half of
 * the addresses that RAM does not have is split even between the two
 * kinds of window, so that either can grow to 256 GiB mapped at once. */
#define SYS_SPACE_WINDOW_IPA SYS_U64(0xC000000000)
#define SYS_SPACE_WINDOWS    2048
/* Host memory for blocks, the least of it: 1 GiB in units of one block on
 * the host's huge pages, a cache of what cells touch (docs/project.md 10).
 * sv sizes it at startup, half of what the machine holds then and never
 * less than this, and keeps that size for the run: a machine of
 * 2,048 MiB has this, one of 128 GiB caches 64 GiB of blocks
 * (sv/space.c, space_init). A block is loaded into a unit at the first
 * access through a window that maps it, not at the map, and stays while a
 * window maps it, until a load finds no free unit and evicts it: a block
 * with writes not yet committed, or that a snapshot window maps, is not
 * evicted. Block 0 of every space is not in it: sv holds it in a unit of
 * its own on the host's small pages, 512 of them whatever the machine,
 * which takes what the block holds and no more (sv/space.c), so that a
 * small object costs what it touches. */
#define SYS_BLOCK_POOL_LEAST SYS_U64(0x40000000)
/* A slot's share of the block pool's units that hold writes not yet
 * committed, in units of each kind: of the huge units, and as many of
 * the small ones that hold the spaces' blocks 0. A unit with such writes
 * cannot be evicted, so without it a program that stores and never
 * commits fills the pool, and every other cell's first access to a block
 * of the kind then ends that cell. A store that would make a clean block
 * dirty past the share ends the storing cell instead, with a line that
 * names it, since a store has no result to return (docs/project.md 10).
 * A dirty unit is charged to the slot of the cell whose store found it
 * clean, as a Memory object is charged, until a commit writes it or its
 * space's last capability goes, or its last but the replicator's (sv/space.c,
 * space_cap_gone), which discards the writes, so that what
 * a cell leaves uncommitted at its end is charged on only while another
 * holder can still commit it. Half of the least pool, whatever the
 * machine, where the others are an eighth: the largest transaction a
 * program makes, tests/bench's 512 MiB, is 255 huge units and a small
 * one, a slot's whole share is half of what one COMMIT writes at the most
 * (lib/ostore.h, OSTORE_TX_BLOCKS_MAX, 1,024 blocks), and on the least
 * pool a program at its share leaves the other half to every other cell.
 * A quota and no reservation: two programs at theirs fill the least
 * pool. The dirty blocks of one space, every slot's together, are no
 * more than one COMMIT writes either, so that a COMMIT of the space alone
 * can always write them: a store past that ends the storing cell as one
 * past the share does, which only a space that cells of three slots or
 * more write can meet (sv/space.c, SPACE_DIRTY_MAX); and a COMMIT of
 * several spaces whose dirty blocks are more is SYS_E_FULL (SYS_OP_COMMIT).
 * Both go when a block's writes can leave RAM for the drive before their
 * commit (docs/project.md 10). */
#define SYS_DIRTY_SHARE (SYS_BLOCK_POOL_LEAST / SYS_BLOCK_SIZE / 2)
/* Where a cell sees its heap: the first address of the high half, which
 * TTBR1_EL1 translates with T1SZ 16 (48-bit VA), block i at the base plus
 * i blocks, in every cell and every run, so that a pointer into the heap
 * is just a pointer (docs/m2.md 1). The runtime maps it before cell_main. */
#define SYS_HEAP_VA SYS_U64(0xFFFF000000000000)
/* The largest heap in M2: one level-2 table of 512 blocks, 1 GiB, the
 * least block pool. The terabyte above the base is reserved for a bigger
 * one. */
#define SYS_HEAP_BLOCKS_MAX 512
/* Where the runtime maps other spaces: SYS_SPACE_SLOTS slots of one block
 * from one TiB above the heap's base, chosen per mapping and per run, so
 * that nothing persistent may hold such an address. 4 GiB: every window
 * a cell has, four level-2 tables. */
#define SYS_SPACE_VA    SYS_U64(0xFFFF010000000000)
#define SYS_SPACE_SLOTS 2048
/* Spaces in one COMMIT: a 512-byte list of handles in the cell's RAM. */
#define SYS_TX_SPACES_MAX 64
/* COMMIT's slot flag: the doorbell returns after the flush, so the
 * revisions are on the drive. Without it, after the writes; the flush
 * follows (docs/m2.md 3). */
#define SYS_COMMIT_SYNC 0x1

/* ---- Data stacks and the page pool (docs/lang.md 3, docs/stacks.md) --- */

/* Stack k is SYS_DATA_STACK_SIZE of virtual address space at
 * SYS_DATA_STACK_VA + k * SYS_DATA_STACK_STRIDE in the low half, TTBR0,
 * whose pages are RAM pages from the pool, mapped a second time on first
 * touch by the cell's own fault handler (cell/vectors.S, cell/stack.c).
 * These are VAs, not IPAs: the identity convention of the low half holds
 * for RAM, the doorbell and the window region only. 1 TiB is past every
 * guest-physical address a cell has, 40 bits of them (cell/mmu.S, IPS),
 * so that no identity mapping is ever in the stacks' way, and it is
 * level-0 entry 2, whose level-1 table (1 GiB an entry) is the stacks'
 * own: stack k is its entries 4k and 4k + 1, 2 GiB, so that one value
 * can grow that large, and entries 4k + 2 and 4k + 3 are never mapped:
 * the guard that turns a stack overrun into a fault record. The guard is
 * as wide as the stack because generated code stores past a value's
 * length with no check, and an element can be as large as a stack holds:
 * a store to any byte of an element that begins inside the stack lands
 * in the stack or in its guard, never in the next stack. */
#define SYS_DATA_STACK_VA     SYS_U64(0x10000000000) /* 1 TiB */
#define SYS_DATA_STACK_SIZE   SYS_U64(0x80000000)    /* 2 GiB: two level-1 entries */
#define SYS_DATA_STACK_STRIDE SYS_U64(0x100000000)   /* 4 GiB: the stack, then its guard */
/* 64: the compiler's limit (lang/stacks.h STACKS_MAX), 256 of the 512
 * entries of the stacks' level-1 table, and 128 level-2 tables of 4 KiB
 * in .bss, 512 KiB. */
#define SYS_DATA_STACKS_MAX 64
/* Pages the handler maps per fault: the faulting page and the ones after
 * it that are unmapped and inside the stack. 1: a page-in is about 100 ns
 * on the Mac (docs/stacks.md 7) against about 2 us for the host's own
 * first touch of the RAM page behind it, so fewer faults would save
 * nothing measurable and would map memory a program never touches. */
#define SYS_DATA_STACK_PAGES_PER_FAULT 1

/* The pool: every page of RAM from the end of .bss (rounded up) to RAM's
 * end, but the boot state's block (SYS_BOOT_BLOCK_IPA), handed out one at
 * a time by the handler, from the lowest up, and taken back by trim
 * (cell/stack.c); sv commits a unit of it at the cell's first touch
 * (SYS_CELL_RAM_SIZE). The least the binary and .bss must leave for it
 * below that block (cell/cell.ld): 256 pages, twice what 64 stacks need
 * for a level-3 table and a page each. */
#define SYS_POOL_MIN SYS_U64(0x100000)

/* ---- The ISA baseline (docs/m1.md 2.6, docs/concurrency.md 7) --------- */

/* What a cell sees in its ID registers: the Cortex-A76 feature set, ARMv8.2-A
 * with FP16, dot product, RCpc, CRC32, LSE and the AES, SHA1 and SHA2
 * extensions, so that the same binaries run unchanged on the Pi 5. sv writes
 * each register before the vCPU first runs as (host & ~MASK) | VALUE: the
 * fields in MASK are set to the baseline, every other field stays what the
 * host reports (KVM does not let a VM write them, or they describe the MMU
 * the cell runtime does not depend on). A field can only be lowered; a host
 * that lacks a baseline feature cannot run cells and sv says so. Field
 * positions: Arm ARM, "ID_AA64*_EL1". Four bits per field; a comment per
 * field names what the baseline value means.
 */

/* ID_AA64PFR0_EL1: DIT[51:48] = 0 (no data-independent timing). EL0..EL3,
 * FP and AdvSIMD (1: FP16), GIC, RAS, SVE (0), CSV2, CSV3 stay the host's. */
#define SYS_ID_AA64PFR0_MASK  SYS_U64(0x000F000000000000)
#define SYS_ID_AA64PFR0_VALUE SYS_U64(0)

/* ID_AA64PFR1_EL1: BT[3:0] = 0 (no BTI), SSBS[7:4] = 0. MTE and the rest
 * stay the host's (0 here). */
#define SYS_ID_AA64PFR1_MASK  SYS_U64(0x00000000000000FF)
#define SYS_ID_AA64PFR1_VALUE SYS_U64(0)

/* ID_AA64ISAR0_EL1, every field: AES[7:4] = 2 (AES and PMULL), SHA1[11:8]
 * = 1, SHA2[15:12] = 1 (SHA256, no SHA512), CRC32[19:16] = 1, Atomic[23:20]
 * = 2 (LSE), TME[27:24] = 0, RDM[31:28] = 1 (ARMv8.1 RDMA), SHA3[35:32] = 0,
 * SM3[39:36] = 0, SM4[43:40] = 0, DP[47:44] = 1 (dot product), FHM[51:48] =
 * 0, TS[55:52] = 0 (no flag manipulation), TLB[59:56] = 0 (no TLB range),
 * RNDR[63:60] = 0. */
#define SYS_ID_AA64ISAR0_MASK  SYS_U64(0xFFFFFFFFFFFFFFF0)
#define SYS_ID_AA64ISAR0_VALUE SYS_U64(0x0000100010211120)

/* ID_AA64ISAR1_EL1: DPB[3:0] = 1 (DC CVAP), JSCVT[15:12] = 0, FCMA[19:16]
 * = 0, LRCPC[23:20] = 1 (RCpc loads), FRINTTS[35:32] = 0, SB[39:36] = 0,
 * SPECRES[43:40] = 0, BF16[47:44] = 0, DGH[51:48] = 0, I8MM[55:52] = 0,
 * XS[59:56] = 0, LS64[63:60] = 0. The pointer authentication fields APA,
 * API, GPA, GPI are KVM's: 0 unless the vCPU asks for PAC, which it does
 * not. */
#define SYS_ID_AA64ISAR1_MASK  SYS_U64(0xFFFFFFFF00FFF00F)
#define SYS_ID_AA64ISAR1_VALUE SYS_U64(0x0000000000100001)

/* ID_AA64ISAR2_EL1: every ARMv8.7 and later feature here is 0: WFxT[3:0],
 * RPRES[7:4], MOPS[19:16], BC[23:20], PAC_frac, CLRBHB and the rest. GPA3
 * and APA3 (PAC) are KVM's, 0. */
#define SYS_ID_AA64ISAR2_MASK  SYS_U64(0xFFFFFFFFFFFF00FF)
#define SYS_ID_AA64ISAR2_VALUE SYS_U64(0)

/* ID_AA64MMFR0_EL1: FGT[59:56] = 0, ECV[63:60] = 0 (ARMv8.6). The page
 * sizes, PARange (KVM: the VM's IPA size) and the rest stay the host's. */
#define SYS_ID_AA64MMFR0_MASK  SYS_U64(0xFF00000000000000)
#define SYS_ID_AA64MMFR0_VALUE SYS_U64(0)

/* ID_AA64MMFR1_EL1: PAN[23:20] = 2 (PAN with ATS1E1), TWED[35:32] = 0,
 * ETS[39:36] = 0, HCX[43:40] = 0, AFP[47:44] = 0, nTLBPA[51:48] = 0,
 * TIDCP1[55:52] = 0, CMOW[59:56] = 0, ECBHB[63:60] = 0. HAFDBS, VMIDBits,
 * VH, HPDS, LO and XNX stay the host's, and so does SpecSEI[27:24]: KVM
 * treats it as a field that may only rise. */
#define SYS_ID_AA64MMFR1_MASK  SYS_U64(0xFFFFFFFF00F00000)
#define SYS_ID_AA64MMFR1_VALUE SYS_U64(0x0000000000200000)

/* ID_AA64MMFR2_EL1: LSM[11:8] = 0, VARange[19:16] = 0 (48-bit VA),
 * ST[31:28] = 0, AT[35:32] = 0 (no LSE2 unaligned atomics), TTL[51:48] =
 * 0, BBM[55:52] = 0, E0PD[63:60] = 0. CnP, UAO, IESB, CCIDX, NV, IDS, FWB
 * and EVT stay the host's. */
#define SYS_ID_AA64MMFR2_MASK  SYS_U64(0xF0FF000FF00F0F00)
#define SYS_ID_AA64MMFR2_VALUE SYS_U64(0)

/* ---- Ring layout ------------------------------------------------------ */

/* 64-byte header, then 64-byte slots: (64 KiB - 64) / 64 = 1023 slots. */
#define SYS_RING_HEADER_SIZE 64
#define SYS_SLOT_SIZE        64
#define SYS_RING_SLOT_COUNT  1023

/* Offsets used by assembly. The C side pairs each with a static assertion. */
#define SYS_RING_HEAD_OFFSET    8
#define SYS_RING_TAIL_OFFSET    12
#define SYS_RING_CQ_HEAD_OFFSET 16
#define SYS_RING_CQ_TAIL_OFFSET 20
#define SYS_FAULT_ESR_OFFSET    0
#define SYS_FAULT_ELR_OFFSET    8
#define SYS_FAULT_FAR_OFFSET    16
#define SYS_FAULT_SPSR_OFFSET   24
#define SYS_FAULT_X_OFFSET      32
#define SYS_FAULT_SP_OFFSET     280
#define SYS_FAULT_SIZE          288

/* "CELLBOT2" and "RING" read as little-endian integers. The boot magic
 * changes when a cell built against an older cell/sys.h would be misread
 * rather than refused: "CELLBOOT" is from before SYS_OP_STARTED, and a cell
 * that never rings it would have every end read as an end in its start, so
 * cell_init refuses it instead (cell/hcall.c). */
#define SYS_BOOT_MAGIC SYS_U64(0x32544F424C4C4543)
#define SYS_RING_MAGIC 0x474E4952

/* Protocol.
 *
 * Two queues share the ring header. The submission queue is the slots: head
 * and tail are slot positions in [0, SYS_RING_SLOT_COUNT), the pending slots
 * are [tail, head) modulo the slot count, so at most 1022 can be pending at
 * once; head is written only by the cell, tail only by sv. The completion
 * queue is the SYS_CQ_ENTRIES pages at SYS_CQ_IPA: cq_head and cq_tail are
 * free-running counters, entry i lives at page i % SYS_CQ_ENTRIES, the
 * unread events are [cq_tail, cq_head), and cq_head - cq_tail never exceeds
 * SYS_CQ_ENTRIES; cq_head is written only by sv, cq_tail only by the cell.
 *
 * An endpoint's queue is a mailbox (docs/mailbox.md): a message sent on
 * the peer endpoint lands in it, and goes to one cell holding RECV on the
 * endpoint, a taker, whose CQ has room. A cell is a taker of every
 * endpoint it holds RECV on from the moment it holds it, standing: the
 * messages flow to its CQ as it has room. Its first MSG_RECV on the
 * endpoint makes it counted there, for as long as it holds the endpoint:
 * it takes a message only while it has a credit, and each message takes
 * one. The oldest message at an endpoint goes to a taker with room, the
 * one after the last served when several have; a message nobody can take
 * waits in the queue, SYS_CHANNEL_DEPTH slots, and a sender sees
 * SYS_E_FULL only when that is full. Events arrive in send order across
 * every endpoint, at the send and at the cell's next doorbell once it has
 * released entries by advancing cq_tail or added credits.
 *
 * A send whose message a taker takes during the MSG_SEND, or which lands
 * in the buffer, the first depth slots of the queue, completes at once,
 * result 0; any other is pending, result the message's seq, and the
 * sender gets SYS_EVENT_TAKEN with the seq when the message enters the
 * buffer, which for depth 0 is its take. A direction closes by the count
 * of its holders: when no capability with SEND on the sending endpoint
 * exists, what is queued is still delivered, then a MSG_RECV on an empty
 * queue is SYS_E_CLOSED and a counted cell with credits outstanding gets
 * SYS_EVENT_CLOSED; when no capability with RECV on the receiving endpoint
 * exists, MSG_SEND is SYS_E_CLOSED, the queue is discarded, and a sender
 * pending on a discarded message gets SYS_EVENT_CLOSED with its seq.
 *
 * The cell's own events come first: a COMMITTED event (docs/m2.md 3) when
 * the flush that made the cell's transactions durable is done, a later
 * flush before it is read replacing its generation; a FRAME event
 * (docs/m4.md 2) after it, when a present of the cell's is on screen, a
 * later frame before it is read replacing it; REVISION events; the
 * STARTED and ENDED events of the cells whose Cell capabilities it holds
 * (docs/mailbox.md 6); INPUT events; then the cell's TAKEN and CLOSED
 * events in the order they arose; then messages, oldest first. WAIT
 * completes once the CQ is not empty, with the number of unread events;
 * the cell reads them in place and releases each by advancing cq_tail,
 * oldest first. The unread entries are the cell's, which sv does not
 * write: to release one behind the oldest, the cell moves those before
 * it one entry toward the newest, in their order, and then advances
 * cq_tail (cell/hcall.c, cell_event_remove).
 *
 * sv may append while the cell runs (docs/m3.md 2): it writes the entries,
 * executes "dmb ish", then writes cq_head; the cell executes "dmb ishld"
 * after it reads cq_head and before it reads an entry, and "dmb ish"
 * before it advances cq_tail, so that an entry is complete when the
 * counter says so and released when the counter says so.
 *
 * The cell writes its slots, advances head, executes "dmb ish", then stores
 * to the doorbell. sv drains every pending slot before it resumes the vCPU,
 * so after every doorbell tail == head and the cell reads its results from
 * the slots it wrote. Nothing is asynchronous in M0. sv serves a slot at
 * the store to the doorbell and at no other exit of the cell, a fault it
 * resolves or a load from the doorbell page: what a cell pushed stays
 * pending, tail where it was, until the cell rings.
 *
 * The doorbell store must be a single general-purpose-register store such as
 * "str w1, [x0]": only those carry a syndrome (ESR_EL2.ISV = 1) that lets KVM
 * report the access as KVM_EXIT_MMIO. A pair, exclusive or writeback form has
 * no syndrome and makes KVM_RUN fail with ENOSYS instead.
 *
 * A doorbell with nothing pending is a protocol error and terminates the
 * cell. The cell runtime uses that as its last resort when its own fault
 * handler faults.
 *
 * Every field of a submitted slot that the op does not define must be zero;
 * sv returns SYS_E_INVALID otherwise. Slots outside [tail, head) are never
 * read by sv.
 */

/* ---- Operations ------------------------------------------------------- */

#define SYS_OP_NOP   0            /* no args. result 0. The round-trip benchmark.       */
#define SYS_OP_WRITE 1            /* a = IPA of bytes, b = length. result = bytes       */
                                  /* written to sv's stdout, or a negative error. A     */
                                  /* line goes out whole, at its newline.               */
#define SYS_OP_EXIT  2            /* a = exit code. Does not return.                    */
#define SYS_OP_CLOCK 3            /* no args. result = host CLOCK_MONOTONIC in ns.      */
#define SYS_OP_PANIC 4            /* a = IPA of a struct sys_fault. sv prints the       */
                                  /* record and terminates the cell. Does not return.   */
#define SYS_OP_MEM_CREATE 5       /* a = size, a multiple of SYS_PAGE_SIZE, at     */
                                  /* most SYS_MEMORY_SIZE_MAX. result = a Memory   */
                                  /* handle with READ and WRITE to a new object,   */
                                  /* every byte zero; SYS_E_FULL with no free      */
                                  /* slot, no room in the table, past the slot's   */
                                  /* share of the table or of memory               */
                                  /* (SYS_OBJECTS_SHARE, SYS_MEMORY_SIZE_MAX), or  */
                                  /* with less memory left in the machine than the */
                                  /* object (docs/m6.md 5, "How many cells").      */
#define SYS_OP_MEM_MAP 6          /* a = Memory handle, b = IPA of a struct        */
                                  /* sys_mem_info that sv fills. result = IPA of   */
                                  /* the window the object is now visible at, with */
                                  /* the handle's rights. Mapping a handle again   */
                                  /* returns the same IPA.                         */
#define SYS_OP_CHANNEL_CREATE 7   /* a = IPA of a uint64_t, b = the depth, 0 to */
                                  /* SYS_CHANNEL_DEPTH, c = endpoint 0's rights,*/
                                  /* d = endpoint 1's, each a nonzero subset of */
                                  /* SEND and RECV. result = handle of endpoint */
                                  /* 0; endpoint 1's handle is written at a.   */
#define SYS_OP_MSG_SEND 8         /* a = endpoint handle (SEND), b = payload   */
                                  /* IPA, c = payload size (0..SYS_MSG_MAX),   */
                                  /* d = IPA of a uint64_t handles[e] or 0, e  */
                                  /* = their count, 0..SYS_MSG_CAPS; flags =   */
                                  /* SYS_MSG_NOW or 0. The payload is copied   */
                                  /* at once; each handle leaves this cell's   */
                                  /* table, its mappings removed, and arrives  */
                                  /* in the receiver's with its rights; the    */
                                  /* message queues at the peer endpoint. The  */
                                  /* handles must be distinct, valid, and      */
                                  /* neither a nor its peer, where the message */
                                  /* lands. result = 0 when the send completed at*/
                                  /* once, the message's seq when it is pending*/
                                  /* (docs/mailbox.md 3), or SYS_E_FULL,       */
                                  /* SYS_E_CLOSED, SYS_E_RIGHTS, SYS_E_BOUNDS. */
#define SYS_OP_WAIT 9             /* no args. result = the number of unread    */
                                  /* events on the CQ, at least 1 but for the  */
                                  /* one case below. The one op that does not  */
                                  /* complete inside the doorbell: with the CQ */
                                  /* empty the cell stops with its tail at     */
                                  /* this slot, and when sv appends an event   */
                                  /* it sets the result, serves the slots      */
                                  /* after this one and resumes the cell.      */
                                  /* SYS_E_INVALID, at once, when a MSG_RECV   */
                                  /* of the same doorbell was refused with     */
                                  /* other than SYS_E_CLOSED and the CQ is     */
                                  /* empty: a pushed pull's refusal            */
                                  /* (docs/mailbox.md 4). 0, at once, when the */
                                  /* latest MSG_SEND before it in the same     */
                                  /* doorbell was refused and the CQ is empty: */
                                  /* nothing was sent, so the cell does not    */
                                  /* wait for its answer (docs/mailbox.md 3).  */
                                  /* The same doorbell, in both: the slots     */
                                  /* pending at one store to it, whatever the  */
                                  /* cell did between pushing them.            */
#define SYS_OP_CAP_DROP 10        /* a = handle. result = 0; the slot's        */
                                  /* generation is retired and the handle is   */
                                  /* refused from now on, until the table goes */
                                  /* round (SYS_HANDLE). Every mapping made    */
                                  /* from it is removed: an access to it after */
                                  /* that is a fault that ends the cell. An    */
                                  /* object no capability names any more is    */
                                  /* freed, its slot's share charged no longer. */
#define SYS_OP_SPACE_CREATE 11    /* a = blocks, 1..SYS_SPACE_BLOCKS_MAX; b =   */
                                  /* SYS_SPACE_SYNCED or 0; c = IPA of a       */
                                  /* uint64_t id[2] that sv fills; d = a handle */
                                  /* of the owner, a space, with WRITE         */
                                  /* (docs/store_plan.md 13). result = a handle */
                                  /* with READ and WRITE to a new space, every */
                                  /* block zero, at generation 0, owned by the */
                                  /* owner's and new: it exists from the first */
                                  /* COMMIT that names it, and is deleted when */
                                  /* no capability names it before, or at the  */
                                  /* store's next open. SYS_E_INVALID for no   */
                                  /* such handle, one that is no space's, or   */
                                  /* an owner being deleted; SYS_E_RIGHTS      */
                                  /* without WRITE.                            */
#define SYS_OP_SPACE_OPEN 12      /* a = a handle of the owner, a space; b = id */
                                  /* low, c = id high. result = a handle with  */
                                  /* the owner handle's rights, or             */
                                  /* SYS_E_INVALID when no space has that id   */
                                  /* and when its owner is another, one answer */
                                  /* for both, so that an id tells nothing. A  */
                                  /* space sv made, a heap, a default store,   */
                                  /* the boot space, has no owner and is       */
                                  /* opened by nobody: its holders have it     */
                                  /* from sv; a named spawn's table is owned   */
                                  /* by its spawner's store (docs/mailbox.md   */
                                  /* 6). a = 0 is the replicator's alone,      */
                                  /* by id, READ and WRITE, the boot space     */
                                  /* READ, since it watches every space        */
                                  /* (docs/kvr.md 2); SYS_E_INVALID for anyone */
                                  /* else.                                     */
#define SYS_OP_SPACE_MAP 13       /* a = handle, b = first block, c = count,   */
                                  /* d = IPA of a struct sys_space_info that   */
                                  /* sv fills, e = SYS_SPACE_MAP_SNAPSHOT or 0. */
                                  /* result = IPA of the first of count        */
                                  /* windows, back to back, with the handle's  */
                                  /* rights, or read-only at the committed     */
                                  /* revision with SNAPSHOT (docs/kvr.md 2);   */
                                  /* SYS_E_INVALID when the handle already     */
                                  /* maps one of the blocks or the range is    */
                                  /* outside the space; SYS_E_BOUNDS when d is */
                                  /* not in RAM; SYS_E_FULL when the cell has  */
                                  /* no run of count free windows. A live map  */
                                  /* loads nothing: a block is loaded at the   */
                                  /* first access through its window, and the  */
                                  /* cell ends there when the block pool has   */
                                  /* no unit for it or the block cannot be     */
                                  /* read: a page fails its hash, or both      */
                                  /* copies of a node do. A SNAPSHOT map loads */
                                  /* its blocks: SYS_E_FULL when the pool has  */
                                  /* no unit, SYS_E_IO when a block cannot be  */
                                  /* read.                                     */
#define SYS_OP_SPACE_GROW 14      /* a = handle (WRITE), b = blocks to add, at */
                                  /* least 1. result = the new block count, or */
                                  /* SYS_E_FULL past SYS_SPACE_BLOCKS_MAX or   */
                                  /* without room in the store for the nodes a */
                                  /* taller tree needs.                        */
#define SYS_OP_COMMIT 15          /* a = IPA of an int64_t handles[count],     */
                                  /* b = count, 1..SYS_TX_SPACES_MAX; flags =  */
                                  /* SYS_COMMIT_SYNC or 0. Every dirty block of */
                                  /* each space becomes a revision, all in one */
                                  /* transaction, and each new space among     */
                                  /* them exists from now on, in the same      */
                                  /* flush (SPACE_CREATE), its owner born      */
                                  /* already or new among them: SYS_E_INVALID  */
                                  /* for one whose owner is new and not among  */
                                  /* them, or being deleted, and for a space   */
                                  /* being deleted, before anything is written */
                                  /* (docs/store_plan.md 13, decision 31).     */
                                  /* result = the generation now current       */
                                  /* (unchanged when nothing was dirty), or,   */
                                  /* when it wrote no block and gave birth,    */
                                  /* the generation of the flush to come that  */
                                  /* makes the births durable, which a         */
                                  /* COMMITTED at or past says;                */
                                  /* SYS_E_RIGHTS when a                       */
                                  /* handle lacks WRITE, before anything is    */
                                  /* written; SYS_E_FULL when the store has no */
                                  /* room for the transaction's pages and      */
                                  /* nodes, or the spaces' dirty blocks are    */
                                  /* more than one transaction writes, 1,024   */
                                  /* (lib/ostore.h, OSTORE_TX_BLOCKS_MAX),     */
                                  /* likewise before: a COMMIT of fewer of     */
                                  /* them can succeed, since one space's are   */
                                  /* at most that (SYS_DIRTY_SHARE); or, in a  */
                                  /* commit that writes no block, for its new  */
                                  /* spaces' records, those that had room made */
                                  /* to exist (docs/store_plan.md 13). With    */
                                  /* SYNC the transaction is on the drive when */
                                  /* the doorbell returns; without, it is      */
                                  /* written and the flush begins within       */
                                  /* SYS_FLUSH_NS, after a flush being written */
                                  /* then, or as soon as no cell can run, and  */
                                  /* the cell gets SYS_EVENT_COMMITTED at its  */
                                  /* end.                                      */
#define SYS_OP_DISPLAY_INFO 16    /* a = Display handle, b = IPA of a struct    */
                                  /* sys_display_info that sv fills. result = 0 */
#define SYS_OP_DISPLAY_MAP 17     /* a = Display handle (WRITE), b = buffer, 0  */
                                  /* or 1, c = IPA of a struct sys_mem_info     */
                                  /* that sv fills. result = IPA of the buffer  */
                                  /* in the Memory window region, writable; the */
                                  /* same IPA again for a buffer already mapped.*/
#define SYS_OP_DISPLAY_PRESENT 18 /* a = Display handle (WRITE), b = buffer,  */
                                  /* 0 or 1. result = the number of the frame   */
                                  /* the buffer becomes, at the next vblank;    */
                                  /* SYS_E_FULL while the previous present is   */
                                  /* not on screen yet. SYS_EVENT_FRAME comes   */
                                  /* when it is (docs/m4.md 2).                 */
#define SYS_OP_HALT 19            /* a = System handle (WRITE), b = 0 or        */
                                  /* SYS_HALT_RESTART. The run ends as when     */
                                  /* every cell has exited: the reports, a due  */
                                  /* flush, the power off (docs/m6.md 2); with  */
                                  /* RESTART, sv executes itself with no binary */
                                  /* instead and boots the boot space           */
                                  /* (docs/store.md, "The boot space"). Does    */
                                  /* not return.                                */
#define SYS_HALT_RESTART   1      /* HALT's b: restart, do not power off        */
#define SYS_OP_INPUT_WRITE 20     /* a = Input handle (WRITE), b = IPA of struct */
                                  /* sys_input records with time_ns 0, c = their */
                                  /* count, 1..SYS_INPUT_WRITE_MAX. Each is what */
                                  /* a device would have said (docs/m6.md 4):   */
                                  /* sv stamps the time, a move sets the pointer*/
                                  /* and the rest carry it, and the holder gets */
                                  /* them in order. result = c; a record with a */
                                  /* bad kind, code, value, pointer or time     */
                                  /* refuses them all with SYS_E_INVALID.       */
#define SYS_OP_CELL_START 21      /* a = System handle (WRITE), b = IPA of a     */
                                  /* struct sys_cell_start. A cell in the slot  */
                                  /* it names, or the lowest free one, runs the */
                                  /* binary, its heap named by the name; its boot*/
                                  /* and sync handles leave this cell's table   */
                                  /* for the new cell's, with their rights, and */
                                  /* are its boot_cap and sync (docs/m6.md 5).  */
                                  /* result = its index; SYS_E_FULL with no free*/
                                  /* slot, no room for its spaces, or a host    */
                                  /* that refuses it a thread, its RAM or a VM, */
                                  /* with no handle moved and nothing of the    */
                                  /* cell written; SYS_E_BUSY                   */
                                  /* when the replicator writes its heap or     */
                                  /* store, or for a binary of                  */
                                  /* SYS_BINARY_ONE_WRITER while another live   */
                                  /* cell holds its store with WRITE, which sv  */
                                  /* says on the console; SYS_E_INVALID for a   */
                                  /* slot that runs a cell, bad handles, a bad  */
                                  /* name, a binary that does not fit or has a  */
                                  /* flag sv does not know, a share of RAM that */
                                  /* is not whole blocks or is more than RAM, or*/
                                  /* REPLICATOR while a replicator lives.       */
#define SYS_OP_CELL_STOP 22       /* a = System handle (WRITE), b = a cell's     */
                                  /* index, c = the incarnation the cell there  */
                                  /* must be, as the inspector said it, or 0    */
                                  /* for whichever runs there. The cell ends as */
                                  /* if it had exited with SYS_EXIT_STOPPED;    */
                                  /* SYS_E_INVALID for a slot not running or    */
                                  /* init's (first=), or one whose cell is not  */
                                  /* of incarnation c: it ended, and another    */
                                  /* may have started there since. result = 0.  */
#define SYS_CELL_CLIENT     1     /* CELL_START: a client of the compositor, for the inspector */
#define SYS_CELL_REPLICATOR 2     /* CELL_START: the replicator, whom the exclusion rule of   */
                                  /* docs/kvr.md 2 exempts                                   */
#define SYS_CELL_DISCARD 4        /* CELL_START, and the boot info's flags: a development     */
                                  /* start, whose runtime reads a persistent root whose      */
                                  /* stored value is of another form as its zero value and   */
                                  /* says so in the log; damage still ends the cell          */
                                  /* (docs/lang.md 3, "A type that changed"); sv's           */
                                  /* discard=<cell> for a cell of the line                   */
#define SYS_OP_INSPECT 23         /* a = System handle (READ), b = IPA of a     */
                                  /* buffer, c = its bytes, d = SYS_INSPECT_*,  */
                                  /* e = for CELLS and SPACES the index to      */
                                  /* start from, for CAPS the cell's index, for */
                                  /* DISPLAY a rectangle; f = for CAPS the slot */
                                  /* to start from, else 0. As many whole       */
                                  /* records as fit, in the order of their      */
                                  /* indices (docs/m6.md 6). result = their     */
                                  /* count, for CELLS, CAPS and SPACES 0 when   */
                                  /* there is none from where the page starts,  */
                                  /* which ends a listing; SYS_E_INVALID when   */
                                  /* the buffer holds none or e names no cell's */
                                  /* table.                                     */
#define SYS_INSPECT_CELLS 1       /* a struct sys_inspect_cell per slot in use   */
                                  /* with an index of e or above: the next page  */
                                  /* starts at the last record's index + 1       */
#define SYS_INSPECT_CAPS 2        /* a struct sys_inspect_cap per capability     */
                                  /* in a slot of f or above: the next page      */
                                  /* starts at the last record's slot + 1        */
#define SYS_INSPECT_SPACES 3      /* a struct sys_inspect_space per space with   */
                                  /* an index of e or above, 512 at the most, a  */
                                  /* record given back passed: the next page     */
                                  /* starts at the last record's index + 1       */
#define SYS_INSPECT_DISPLAY 4     /* the frame presented last, as the Display's  */
                                  /* buffer holds it: a struct                   */
                                  /* sys_inspect_display, then the rows of the   */
                                  /* rectangle e names, w * 4 bytes each, the    */
                                  /* buffer's own bytes, XRGB8888. e is x, y, w  */
                                  /* and the rows, 16 bits each from the low     */
                                  /* end; 0 asks for the header alone. Every row */
                                  /* or none: result = the rows, 0 when nothing  */
                                  /* was presented yet; SYS_E_INVALID for a      */
                                  /* rectangle not within the display or with a  */
                                  /* side of 0, SYS_E_FULL for a buffer the rows */
                                  /* do not fit.                                 */
#define SYS_OP_TIME 24            /* a = 0, or the IPA of a struct sys_zone that  */
                                  /* sv fills with the time zone in force then.   */
                                  /* result = the wall clock in ns since          */
                                  /* 1970-01-01 UTC (docs/time.md): the kernel's  */
                                  /* CLOCK_REALTIME, which a time source keeps    */
                                  /* right and may step, back as well as forward. */
#define SYS_OP_MSG_RECV 25        /* a = endpoint handle (RECV), b = credits to   */
                                  /* add, 1..SYS_CQ_ENTRIES; flags =              */
                                  /* SYS_RECV_CANCEL with b = 0 clears them. The  */
                                  /* cell is counted on the endpoint from its     */
                                  /* first MSG_RECV (docs/mailbox.md 4). result = */
                                  /* the credits outstanding once what they let   */
                                  /* in is on the CQ; SYS_E_CLOSED when no SEND on */
                                  /* the peer exists and the queue is empty, the  */
                                  /* credits then one SYS_EVENT_CLOSED on the CQ, */
                                  /* so that a pull pushed with a WAIT ends it;   */
                                  /* SYS_E_INVALID when they would exceed         */
                                  /* SYS_CQ_ENTRIES.                              */
#define SYS_OP_CAP_CLONE 26       /* a = handle, b = rights, a nonzero subset of  */
                                  /* the handle's without WRITE. result = a new   */
                                  /* handle to the same object with those rights  */
                                  /* and no mapping; SYS_E_RIGHTS for rights the  */
                                  /* handle lacks or WRITE; SYS_E_FULL with no    */
                                  /* free slot and none a step of the table can   */
                                  /* give: past every index, or the slot's share  */
                                  /* or the machine's room has not the step       */
                                  /* (SYS_CAP_SLOTS; docs/mailbox.md 5).          */
#define SYS_OP_SPAWN 27           /* a = the entry index, b = payload IPA, c =    */
                                  /* its size, d = IPA of a uint64_t handles[e]   */
                                  /* or 0, e = their count, as MSG_SEND's; f = 0, */
                                  /* or the IPA of a word, SYS_SPAWN_WORD_MAX     */
                                  /* bytes holding its NUL, in RAM's first GiB,   */
                                  /* below SYS_BOOT_END, as an op's buffer is. A  */
                                  /* new cell from a copy of this cell's binary,  */
                                  /* with boot_cap 0 and entry a, on this         */
                                  /* binary's heap; with f = 0 named by this      */
                                  /* cell's name, "#" and a, on this binary's     */
                                  /* store; with a word named by this cell's      */
                                  /* name, "." and the word, on its table, a      */
                                  /* store whose id is chained from this cell's   */
                                  /* table and the word, or this cell's start     */
                                  /* name and the word, so that no name reaches   */
                                  /* it but this chain of words (docs/mailbox.md  */
                                  /* 6). Its first event the message. result = a  */
                                  /* Cell handle, WRITE, whose drop ends the      */
                                  /* cell; SYS_E_FULL with no free slot, object   */
                                  /* or handle slot, or a host that refuses the   */
                                  /* cell a thread, its RAM or a VM, the handles  */
                                  /* left in this table; SYS_E_INVALID,           */
                                  /* SYS_E_BOUNDS as MSG_SEND, a word that is no  */
                                  /* word, a word from a cell spawned without     */
                                  /* one, or a name past SYS_BOOT_PATH_MAX;       */
                                  /* SYS_E_BOUNDS for a word not there;           */
                                  /* SYS_E_BUSY for a table a cell spawned with a */
                                  /* word that runs or waits holds, its chain of  */
                                  /* words the same, or when the replicator       */
                                  /* writes the binary's heap or the store        */
                                  /* (docs/kvr.md 2). The holder of the Cell      */
                                  /* capability, wherever it moves, gets          */
                                  /* SYS_EVENT_STARTED when the cell rings        */
                                  /* STARTED and SYS_EVENT_ENDED when it ends.    */
#define SYS_OP_STARTED 28         /* a .. f = 0: the cell's start is done and its */
                                  /* program's entry runs next; the runtime rings */
                                  /* it alone, so that it reaches sv before the   */
                                  /* program runs (docs/mailbox.md 6). The holder */
                                  /* of its Cell capability gets                  */
                                  /* SYS_EVENT_STARTED, and its EXITED does not   */
                                  /* carry SYS_BOOT_EXITED_START. result = 0;     */
                                  /* SYS_E_INVALID for a nonzero argument or      */
                                  /* flag, or the second time.                    */
#define SYS_OP_CELL_PAUSE 29      /* a = a Cell handle, or the System handle, b = */
                                  /* with the System the cell's index, else 0;    */
                                  /* c = SYS_PAUSE or SYS_RESUME; d = with the    */
                                  /* System the incarnation the cell must be, or  */
                                  /* 0 for whichever runs there, as CELL_STOP's   */
                                  /* c, else 0: a Cell capability names its own.  */
                                  /* The cell is paused or resumed ("Pausing a    */
                                  /* cell" below: a result of 0 is the pause      */
                                  /* asked, and a cell running on another CPU is  */
                                  /* off it a moment later). result = 0; 1 when   */
                                  /* it was so already: a pause of a paused cell, */
                                  /* a resume of one not paused. SYS_E_RIGHTS for */
                                  /* a handle without WRITE; SYS_E_INVALID for    */
                                  /* any other argument, a slot not running, a    */
                                  /* cell of another incarnation than d, a cell   */
                                  /* being stopped or ended (a Cell handle to it  */
                                  /* is inert), init's cell (first=) and the      */
                                  /* caller's own.                                */
#define SYS_PAUSE  1              /* CELL_PAUSE's c */
#define SYS_RESUME 2

/* Pausing a cell (SYS_OP_CELL_PAUSE). Who may: whoever may end the cell,
 * by the same handles and rights: the holder of its Cell capability, a
 * spawned cell's, and the System's holder of WRITE, by index, as with
 * CELL_STOP; init's cell is refused as its stop is. A cell does not pause
 * itself: nothing it holds would resume it, and a pause it asked for in
 * a doorbell would leave the rest of that doorbell served for a cell that
 * runs no instruction.
 *
 * A paused cell runs no instruction once it is off its CPU. sv takes a
 * running one off as it does one it stops: the vCPU's immediate exit and
 * a signal to the thread in KVM_RUN, so a cell that loops without an exit
 * is off within the time a signal takes to reach its CPU, and its thread
 * sleeps until a resume or a stop (of the two ways asked, "suspend the
 * Linux task" and "suspend at its next exit", the second, with the exit
 * forced: the thread that runs a cell may be running another's vCPU by
 * the hand-off, and a SIGSTOP stops every thread of sv). The op does not
 * wait for that exit: its result says that the pause is asked and the
 * exit forced, and a cell running on another CPU may run on for that
 * moment after the caller has the result. So a result of 0 is not yet a
 * cell at rest. A caller that would read what the cell writes, a Memory
 * object the two share or, for a debugger to come, its registers, must
 * not take it for one, and nothing tells it when the cell is at rest:
 * no caller reads a paused cell's state today, the home and the agent
 * port pause a cell to stop its work, and an acknowledgement, an event
 * on the Cell capability or a state the inspector tells apart, is to
 * come with the first caller that does. A doorbell the cell rang before
 * the pause is served. A cell in WAIT stays in it: an event for it lands
 * on its completion queue and does not make it runnable until it is
 * resumed.
 *
 * It keeps everything: its RAM, its capabilities, its slot, its tree on
 * the compositor's screen. What is sent to it waits as for any cell slow
 * to take it: on its completion queue while there is room, then in the
 * endpoint's queue, SYS_CHANNEL_DEPTH slots, then a sender's SYS_E_FULL;
 * input records for the Input's holder in its queue, SYS_INPUT_QUEUE.
 * Resumed, it goes on where it was and takes what waited. Ending a paused
 * cell works as ending any cell: CELL_STOP, the drop of its Cell
 * capability, the end of its spawner. The cells it spawned run on:
 * pausing a tree is its holder's to do, a cell at a time.
 *
 * The hand-off (docs/m3.md 2): a paused cell that lent its thread lends
 * on, the cell it lent to running there until it waits, since the lender
 * waits either way; a paused cell that runs on a borrowed thread is given
 * back to its own, where it sleeps. A paused cell does not run: a run in
 * which every other live cell waits for ever is a deadlock, which sv
 * reports as such, the paused cells named "paused". The inspector's state
 * of a paused cell is SYS_CELL_STATE_PAUSED, whether it was running or in
 * WAIT. */

/* ---- The display (docs/m4.md 2) ---------------------------------------- */

/* The one pixel format of a frame buffer, in struct sys_display_info: 4
 * bytes per pixel, in memory B, G, R and a byte nothing reads. */
#define SYS_DISPLAY_XRGB8888 1
/* The boot messages (docs/source.md 8): a struct sys_boot_message each,
 * with one capability at most, but for CLIENT's and GPU_CELL's two, each
 * in the slot of its kind (struct sys_cap_slot). sv sends them on the boot endpoint of init,
 * the cell first=<cell> names or the root's init: DISPLAY, INPUT twice,
 * SYSTEM, AGENT when the line has gateway= (a root's init: when the agent
 * port is open), PEER when it has peer= or replicator= (a root's init:
 * when the peer port is open), GPU_RING and GPU when it has gpu= (a
 * root's init: when its line has gpu= and the GPU port is open), WORDS
 * with the boot space, a BINARY per other binary of a test run, and EXITED
 * as cells end.
 * Init sends the rest, and the same kinds on, to the cells it wires: the
 * compositor, the gateway, the replicator and the GPU's cell.
 *
 * DISPLAY, the compositor's first: the Display as its capability, with
 * READ and WRITE. CLIENT, one per client: that cell's index and binary
 * path, and the compositor's end of the Channel to it as two
 * capabilities, a clone with SEND and one with RECV, which init makes and
 * drops the end; the cell holds the other end as its boot capability.
 * GONE: that cell exited. */
#define SYS_BOOT_DISPLAY 1
#define SYS_BOOT_CLIENT  2
#define SYS_BOOT_GONE    3
/* The binary path in a CLIENT, EXITED, OWNER or BINARY message, a test
 * run's words in WORDS, a CELL_START's name and a spawned cell's, with
 * its NUL: sv refuses a longer one. */
#define SYS_BOOT_PATH_MAX 232
/* A spawn's word, with its NUL: 1 to 63 bytes of ASCII letters, digits,
 * "-" and "_", so that no word holds a ".", "/", "#" or NUL and a named
 * cell's name is its spawner's and one word more, never a name outside
 * it. 64: a namespace's word, the language's default, is an identifier,
 * and three words of 63 still fit SYS_BOOT_PATH_MAX below a path of 39
 * bytes. */
#define SYS_SPAWN_WORD_MAX 64
/* INPUT: the Input as its capability, with READ for the compositor
 * (docs/m5.md 3), with WRITE for the gateway: the agent's records through
 * INPUT_WRITE (docs/m6.md 4). Init gets both, the WRITE one with the flag
 * SYS_BOOT_INPUT_WRITE. */
#define SYS_BOOT_INPUT 4
/* EXITED: a cell ended (docs/m6.md 5), the message's cell, code and path
 * saying which, how and what it ran, and its flags whether it faulted and
 * whether it ended in its start, before it rang STARTED (SYS_OP_STARTED),
 * as a CELL_START whose binary is refused at its start does; init hears
 * every cell's from sv and tells the gateway and the replicator. */
#define SYS_BOOT_EXITED 5
/* To the gateway (docs/m6.md 3): AGENT, its end of the Channel whose peer
 * is the agent port, with SEND and RECV; SYSTEM, the System with READ.
 * Init gets the System with READ and WRITE. */
#define SYS_BOOT_AGENT  6
#define SYS_BOOT_SYSTEM 7
/* TREE, to the compositor with READ and WRITE and to the gateway with
 * READ: the Memory object of SYS_TREE_SIZE the compositor writes its
 * scene into after every composite and the inspector reads (docs/m6.md
 * 6); the records are cell/scene.h's. After them, on a window's WebGPU
 * surface, the desktop's picture, which the compositor takes when the
 * scene comes to rest (cell/scene.h, "The picture"). */
#define SYS_BOOT_TREE 8
#define SYS_TREE_SIZE \
    SYS_U64(0x1400000) /* 20 MiB: the tree's 4, then a picture of 2560 by 1600 and its header */
/* PEER, to the replicator (docs/kvr.md 3), with its index as the cell:
 * its end of the Channel whose peer is the peer port, SEND and RECV; its
 * SYSTEM message carries the System with READ. EXITED follows for every
 * other cell's end, as to the gateway. */
#define SYS_BOOT_PEER 9
/* OWNER, to the replicator (docs/kvr.md 5): the replicator's end of a
 * Channel to the cell the message names, with its binary path, SEND and
 * RECV; the cell holds the other end as its boot info's sync word. One
 * per other cell, at boot and at every start. */
#define SYS_BOOT_OWNER 10
/* WORDS, to init: in a test run path holds the role words of sv's line
 * (compositor=, gateway=, peer=, replicator=, gpu=), each followed by one
 * space, NUL-terminated, and code is how many BINARY messages follow; in a
 * boot from the boot space flags is SYS_BOOT_WORDS_ROOT, cell the slot
 * booted (SYS_BOOT_SLOT_*), code 0 and path empty: init reads the root's
 * line from that slot. Its capability is the boot space, READ and WRITE
 * (docs/store.md, "The boot space"), in a test run too, where the first
 * root is staged: what init boots and what it may boot next in one
 * message, since sv's queue of boot messages has no slot for another
 * kind. */
#define SYS_BOOT_WORDS 11
/* BINARY, to init, one per other binary of sv's line in line order: cell
 * its place on the line, code its size in bytes, path its path, and a
 * Memory object holding it, READ, for CELL_START. */
#define SYS_BOOT_BINARY 12
/* The most BINARY messages a line gives init, which is the most binaries a
 * line has beside init's: sv puts every boot message of init's into one
 * queue of SYS_CHANNEL_DEPTH, 16, before init runs, and at most nine are
 * of the other kinds (DISPLAY, INPUT twice, SYSTEM, AGENT, PEER, GPU_RING,
 * GPU and WORDS), which leaves seven. */
#define SYS_BOOT_BINARIES_MAX 7
/* INIT, to the gateway: its end of a Channel to init, SEND and RECV, whose
 * records are cell/init.h's: the starts, stops and halts the agent asks for. */
#define SYS_BOOT_INIT 13
/* To the cell gpu= names (docs/m7.md 3, 4; cell/gpu.h): GPU_RING, the GPU
 * ring, a Memory object of GPU_RING_SIZE with READ and WRITE, which vzrun
 * maps from the Mac; GPU, its end of the Channel whose peer is the GPU
 * port, SEND and RECV, on which a message of one byte wakes vzrun and
 * vzrun's knock arrives as one. Init gets both from sv and moves them on,
 * GPU with the number of the cell's clients as its code; a CLIENT message
 * for each follows, as the compositor's, the Channel of depth 0 and its
 * messages cell/gpu.h's notes, and a GONE when one has ended. */
#define SYS_BOOT_GPU_RING 14
#define SYS_BOOT_GPU      15
/* SOURCE, to the gateway: its end of the Channel to the source cell
 * (docs/source.md 6), SEND and RECV, whose records are cell/source.h's,
 * and as its cell the source cell's index, whose EXITED says that the
 * other end is gone. The source cell holds that end as its boot
 * capability. */
#define SYS_BOOT_SOURCE 16
/* GPU_CELL, to the compositor on a line that has a GPU's cell too, after
 * its DISPLAY, whose flags say that it comes, its INPUT and its TREE, and
 * before its first CLIENT (docs/m7.md 7): the
 * compositor's end of a Channel to that cell, of which it is then a
 * client as any other (docs/m7.md 4; cell/gpu.h), as CLIENT's two
 * capabilities, a clone with SEND and one with RECV, in slots of their
 * own, since their messages are of another type than a client's. The
 * GPU's cell holds the other end, from a CLIENT message that names the
 * compositor's cell. A compositor that does not draw with the GPU drops
 * both. */
#define SYS_BOOT_GPU_CELL 17
/* The flags of a boot message, by kind. */
#define SYS_BOOT_DISPLAY_STAY \
    1 /* DISPLAY: stay when the last client is gone, a gateway loads more */
#define SYS_BOOT_DISPLAY_GPU  2 /* DISPLAY: a GPU_CELL message comes before the first CLIENT */
#define SYS_BOOT_EXITED_FAULT 1 /* EXITED: the cell faulted; its code is SYS_EXIT_FAULTED */
#define SYS_BOOT_EXITED_START 2 /* EXITED: the cell ended in its start: it never rang STARTED */
#define SYS_BOOT_INPUT_WRITE  1 /* INPUT: the capability has WRITE, not READ */
#define SYS_BOOT_WORDS_ROOT   1 /* WORDS: a boot from the boot space; cell is the slot */

/* ---- The boot space (docs/store.md, "The boot space") -------------------
 *
 * A raw space of SYS_BOOT_SLOTS blocks whose id sv derives as a heap's,
 * under the salt "garden boot"; sv creates it when it is missing, gives it
 * to init, and refuses SPACE_OPEN of its id but the replicator's, which is
 * READ alone. Block k
 * is slot k. A slot is a struct sys_boot_slot, zero to 4 KiB, the sv
 * binary at SYS_BOOT_SLOT_SV, init's binary at SYS_BOOT_SLOT_INIT, each zero
 * after its size. Init writes it (STAGE, ACTIVATE, GOOD of cell/init.h);
 * sv reads it at a boot with no binary, checks every field, looks in the
 * line for a word gpu= and no further, and writes the
 * attempts of current while its root is not the one good holds. A root's hash is SHA-256 over the 8
 * bytes "GRDNROOT", a uint32_t SYS_ROOT_VERSION, the sv binary's hash, init's, the line's length as
 * a uint32_t and the line, little-endian. */
#define SYS_BOOT_SLOTS         3
#define SYS_BOOT_SLOT_CURRENT  0 /* what a boot with no binary boots */
#define SYS_BOOT_SLOT_GOOD     1 /* what it falls back to after two attempts */
#define SYS_BOOT_SLOT_TRIAL    2 /* what STAGE writes */
#define SYS_BOOT_SLOT_MAGIC    SYS_U64(0x544F4C534E445247) /* "GRDNSLOT" little-endian */
#define SYS_BOOT_SLOT_VERSION  2
#define SYS_BOOT_SLOT_EMPTY    0                 /* state: no root */
#define SYS_BOOT_SLOT_ROOT     1                 /* state: a root */
#define SYS_BOOT_SLOT_SV       SYS_U64(0x1000)   /* the sv binary's offset in a slot */
#define SYS_BOOT_SLOT_SV_MAX   SYS_U64(0xFF000)  /* its region: 1,044,480 bytes */
#define SYS_BOOT_SLOT_INIT     SYS_U64(0x100000) /* init's binary's offset */
#define SYS_BOOT_SLOT_INIT_MAX SYS_U64(0x100000) /* its region: 1 MiB, the rest of the block */
#define SYS_ROOT_MAGIC         SYS_U64(0x544F4F524E445247) /* "GRDNROOT" little-endian */
#define SYS_ROOT_VERSION       1
/* A root's line with its NUL, the slot's field: 13 words of the longest
 * role, 11 bytes, a hash in 64 hex digits and a space each, where five
 * roles take 365 bytes, so that the line holds every role init gains
 * while a root is init and a line (docs/source.md 8). */
#define SYS_BOOT_LINE_MAX 1024
/* How many boots of current without a GOOD sv makes before it boots good. */
#define SYS_BOOT_ATTEMPTS_MAX 2
/* The code in an EXITED message when the cell did not choose it. */
#define SYS_EXIT_STOPPED (-1) /* CELL_STOP */
#define SYS_EXIT_FAULTED (-2) /* a fault record, printed */

/* ---- Input (docs/m5.md 3) ---------------------------------------------------
 *
 * The Input's holder gets what a person does as SYS_EVENT_INPUT events,
 * each a struct sys_input. Moves are coalesced: sv keeps the latest and
 * delivers it when the queue has room; buttons, wheels and keys are
 * queued in order, SYS_INPUT_QUEUE of them, then the oldest is dropped
 * and counted. The pointer is in the display's pixels, with every record;
 * a wheel's value is the distance the content is to move, in pixels of
 * the screen the hand is on (docs/m5.md 3); a key's code is the kernel's
 * KEY_* number. */
#define SYS_INPUT_QUEUE      256   /* records sv holds for a slow holder, besides the latest move */
#define SYS_INPUT_WRITE_MAX  64    /* records one INPUT_WRITE may carry (docs/m6.md 4) */
#define SYS_INPUT_SCRIPT_MAX 65536 /* bytes of input=<file> */

#define SYS_INPUT_MOVE   1 /* x, y: the pointer */
#define SYS_INPUT_BUTTON 2 /* code: SYS_BUTTON_*; value: 1 down, 0 up */
#define SYS_INPUT_WHEEL  3 /* code: 0 vertical, 1 horizontal; value: pixels, positive away */
#define SYS_INPUT_KEY    4 /* code: the kernel's KEY_*; value: 1 down, 0 up, 2 repeat */

#define SYS_BUTTON_LEFT   1
#define SYS_BUTTON_MIDDLE 2
#define SYS_BUTTON_RIGHT  3

/* ---- Errors (negative results) ---------------------------------------- */

#define SYS_E_INVALID (-1)     /* nonzero flags, a nonzero undefined arg, a bad */
                               /* size, or a handle that is not valid, current */
                               /* and of the kind the op wants                 */
#define SYS_E_UNSUPPORTED (-2) /* unknown op                                   */
#define SYS_E_BOUNDS      (-3) /* an IPA range is not inside the first GiB of  */
                               /* the cell's RAM as committed (SYS_BOOT_END)   */
#define SYS_E_IO (-4)          /* the host write failed, or a block cannot be  */
                               /* read: a page fails its hash, or both copies  */
                               /* of a node do                                 */
#define SYS_E_FULL (-5)        /* no free slot, object, pool space, window or  */
                               /* queue room, the slot's share of memory or of */
                               /* the table is spent, the host refused a new   */
                               /* cell, or the machine has not the memory for  */
                               /* a cell, a Memory object or a block to map,   */
                               /* or a start's RAM passes its slot's share, or */
                               /* a capability table has no free slot and      */
                               /* cannot grow by a step: at every index, past  */
                               /* its slot's share or the machine's room       */
                               /* (SYS_CAP_SLOTS; docs/m6.md 5); sv never      */
                               /* waits for one                                */
#define SYS_E_RIGHTS (-6)      /* the handle lacks the right the op needs, or  */
                               /* a clone asks for rights its handle lacks or  */
                               /* for WRITE                                    */
#define SYS_E_CLOSED (-8)      /* MSG_SEND: no RECV on the peer endpoint      */
                               /* exists; MSG_RECV: no SEND on the peer and    */
                               /* the queue is empty (docs/mailbox.md 2)       */

#ifndef __ASSEMBLER__

    #include <stddef.h>
    #include <stdint.h>

/* SYS_RAM_UNITS: the unit that holds the byte at offset from RAM's base,
 * below SYS_CELL_RAM_SIZE; where unit u begins; and its size. Past the
 * units of one block, the n-th doubling, n from 1 to 8, is the offsets
 * from 2^n GiB to 2^(n+1) GiB in units of 2^n blocks. */
static inline uint32_t sys_ram_unit_of(uint64_t offset) {
    if (offset < (uint64_t)SYS_RAM_UNIT_BLOCKS * SYS_BLOCK_SIZE) {
        return (uint32_t)(offset / SYS_BLOCK_SIZE);
    }
    /* The doubling: the base-2 logarithm of the offset in GiB, 1 at the
     * least here, since the offset is 2 GiB or more (asserted below). */
    uint32_t n = 63 - (uint32_t)__builtin_clzll(offset >> 30);
    uint64_t into = offset - (SYS_U64(0x40000000) << n);
    return SYS_RAM_UNIT_BLOCKS + (n - 1) * SYS_RAM_UNIT_STEP
         + (uint32_t)(into / (SYS_BLOCK_SIZE << n));
}
static inline uint64_t sys_ram_unit_size(uint32_t unit) {
    if (unit < SYS_RAM_UNIT_BLOCKS) {
        return SYS_BLOCK_SIZE;
    }
    return SYS_BLOCK_SIZE << ((unit - SYS_RAM_UNIT_BLOCKS) / SYS_RAM_UNIT_STEP + 1);
}
static inline uint64_t sys_ram_unit_offset(uint32_t unit) {
    if (unit < SYS_RAM_UNIT_BLOCKS) {
        return (uint64_t)unit * SYS_BLOCK_SIZE;
    }
    uint32_t n = (unit - SYS_RAM_UNIT_BLOCKS) / SYS_RAM_UNIT_STEP + 1;
    return (SYS_U64(0x40000000) << n)
         + (uint64_t)((unit - SYS_RAM_UNIT_BLOCKS) % SYS_RAM_UNIT_STEP) * (SYS_BLOCK_SIZE << n);
}

/* Written by sv at SYS_BOOT_INFO_IPA before the cell boots; x0 at entry. */
struct sys_boot_info {
    uint64_t magic; /* SYS_BOOT_MAGIC */
    uint64_t ram_ipa, ram_size;
    uint64_t ring_ipa, ring_size;
    uint64_t doorbell_ipa;
    uint64_t boot_cap;    /* the Channel endpoint sv or the starter gave this cell, 0 if none */
    uint64_t heap;        /* the cell's heap space, READ and WRITE (docs/m2.md 1) */
    uint64_t store;       /* the cell's default store space, READ and WRITE, named by */
                          /* the binary as the heap is and forked with it, or a named  */
                          /* spawn's table, by its chain of words; READ alone for a    */
                          /* spawn without a word of SYS_BINARY_ONE_WRITER; the runtime */
                          /* maps it at the first cell_store() (docs/kv.md 5)         */
    uint64_t identity[2]; /* the store's identity (docs/store.md, the superblock),  */
                          /* the same for every cell of a run: what tells this     */
                          /* Garden's copy of a tree from another Garden's, in the */
                          /* replica id (docs/kvt.md 5)                            */
    uint64_t sync;        /* the cell's end of a Channel to the replicator, SEND   */
                          /* and RECV, whose messages are cell/sync.h's and the    */
                          /* runtime's to answer (docs/kvr.md 5); 0 without one    */
    uint64_t entry;       /* 0 for a booted or loaded cell; the index SPAWN was     */
                          /* given for a spawned one, whose first event is its     */
                          /* first message (docs/mailbox.md 6)                     */
    uint64_t flags;       /* SYS_CELL_DISCARD or 0: how the starter started it; a   */
                          /* spawned cell's its spawner's                          */
};

struct sys_slot { /* 64 bytes */
    uint32_t op;
    uint32_t flags;            /* 0 for now */
    uint64_t a, b, c, d, e, f; /* scalar args; pointers are IPAs into RAM */
    int64_t  result;           /* >= 0 ok or handle, < 0 error */
};

struct sys_ring {               /* 64-byte header, then slots */
    uint32_t        magic;      /* SYS_RING_MAGIC, written by sv before boot */
    uint32_t        slot_count; /* SYS_RING_SLOT_COUNT, written by sv before boot */
    uint32_t        head;       /* written by the cell: slots [tail, head) are pending */
    uint32_t        tail;       /* written by sv after processing */
    uint32_t        cq_head;    /* written by sv: events [cq_tail, cq_head) are unread */
    uint32_t        cq_tail;    /* written by the cell after reading an event */
    uint8_t         pad[40];
    struct sys_slot slots[];
};

/* Written by the cell's exception handler, handed to sv with SYS_OP_PANIC. */
struct sys_fault {
    uint64_t esr, elr, far, spsr;
    uint64_t x[31];
    uint64_t sp;
};

/* Written by sv at the IPA SYS_OP_MEM_MAP's b names: what the cell runtime
 * needs to install the pages. */
struct sys_mem_info {
    uint64_t size;   /* bytes, a multiple of SYS_PAGE_SIZE */
    uint64_t rights; /* the SYS_RIGHT_* bits the mapping has */
};

/* Written by sv at the IPA SYS_OP_SPACE_MAP's d names. */
struct sys_space_info {
    uint64_t id[2];
    uint64_t blocks;     /* the space's size */
    uint64_t rights;     /* the SYS_RIGHT_* bits the mapping has */
    uint64_t generation; /* the transaction that last changed any of its blocks; 0 for none */
    uint64_t flags;      /* SYS_SPACE_SYNCED or 0 */
};

/* Written by sv at the IPA SYS_OP_TIME's a names: the time zone of the
 * person at the machine, as the time source last said it (docs/time.md).
 * Local time is the op's result plus utc_offset_s. */
struct sys_zone {
    int32_t  utc_offset_s; /* seconds east of UTC, daylight saving included */
    uint32_t reserved;     /* 0 */
    char     name[40];     /* the IANA name, "Europe/Stockholm", NUL-terminated; */
                           /* "UTC" with offset 0 when no source has said one    */
};

/* Written by sv at the IPA SYS_OP_DISPLAY_INFO's b names. */
struct sys_display_info {
    uint32_t w, h;      /* the mode */
    uint32_t pitch;     /* bytes per row of a buffer, at least w * 4 */
    uint32_t format;    /* SYS_DISPLAY_XRGB8888 */
    uint64_t period_ns; /* the frame period */
    uint64_t frame;     /* the last frame shown, 0 before the first */
    uint64_t frame_ns;  /* when it was shown, CLOCK_MONOTONIC */
};

/* A capability's place in a message, where the language lays out an opt
 * of a handle (docs/lang.md 3, "Messages are flat"), so that a program in
 * the language receives the message as a record: the tag, 1 when the
 * message carries the capability for this slot, else 0, and the handle's
 * word, 0 from a sender, where the receiver in the language finds its
 * handle. A message's capabilities go in the order of their slots, and
 * as many as the slots tagged. */
struct sys_cap_slot {
    uint8_t  tag;
    uint8_t  pad[7];
    uint64_t handle;
};

/* The payload of a boot message, which sv sends on init's boot endpoint
 * and init on the boot endpoints of the cells it wires. */
struct sys_boot_message {
    uint32_t kind;                /* SYS_BOOT_* */
    uint32_t cell;                /* CLIENT, GONE, EXITED, OWNER, PEER, BINARY: the cell's index; */
                                  /* WORDS with SYS_BOOT_WORDS_ROOT: the slot booted */
    int64_t code;                 /* EXITED: its exit code, or SYS_EXIT_*; BINARY: its */
                                  /* bytes; WORDS: the BINARY messages that follow;   */
                                  /* GPU, from init: the CLIENT messages that follow  */
    uint32_t flags;               /* SYS_BOOT_*_* of the kind, or 0 */
    uint32_t incarnation;         /* EXITED: the low 32 bits of the ended cell's incarnation, */
                                  /* which tells it from a later cell in the same slot */
    char path[SYS_BOOT_PATH_MAX]; /* CLIENT, EXITED, OWNER, BINARY: its binary; WORDS: */
                                  /* a test run's role words; NUL-terminated */
    /* The capability, in the slot of its kind (sys_boot_slots): the
     * Display's, the Input's, a Memory object's, and for CLIENT two, the
     * compositor's end of the Channel with SEND and the same end with
     * RECV, which a program in the language holds as a wchan and an
     * rchan; GPU_CELL's two likewise, in slots of their own, since a
     * slot's handle has one type in the language and the notes of
     * cell/gpu.h are not a client's messages. The System, a space and a
     * Channel with both rights have no slot, since no program in the
     * language receives one yet: they go beside the payload with no tag
     * set. */
    struct sys_cap_slot display;  /* DISPLAY */
    struct sys_cap_slot input;    /* INPUT */
    struct sys_cap_slot memory;   /* TREE, GPU_RING, BINARY */
    struct sys_cap_slot send;     /* CLIENT */
    struct sys_cap_slot recv;     /* CLIENT */
    struct sys_cap_slot gpu_send; /* GPU_CELL */
    struct sys_cap_slot gpu_recv; /* GPU_CELL */
};

/* The slots of the n capabilities that go with a boot message tagged, by
 * its kind: the number tagged, 0 for a kind with no slot, whose
 * capability goes untagged; -1 when n is not what the kind's slots hold. */
static inline int sys_boot_slots(struct sys_boot_message* m, uint32_t n) {
    struct sys_cap_slot* slot =
        m->kind == SYS_BOOT_DISPLAY ? &m->display
        : m->kind == SYS_BOOT_INPUT ? &m->input
        : m->kind == SYS_BOOT_TREE || m->kind == SYS_BOOT_GPU_RING || m->kind == SYS_BOOT_BINARY
            ? &m->memory
            : NULL;
    if (n == 0) {
        return 0;
    }
    if (m->kind == SYS_BOOT_CLIENT || m->kind == SYS_BOOT_GPU_CELL) {
        if (n != 2) {
            return -1;
        }
        if (m->kind == SYS_BOOT_CLIENT) {
            m->send.tag = 1;
            m->recv.tag = 1;
        } else {
            m->gpu_send.tag = 1;
            m->gpu_recv.tag = 1;
        }
        return 2;
    }
    if (slot == NULL) {
        return 0; /* beside the payload, untagged */
    }
    if (n != 1) {
        return -1;
    }
    slot->tag = 1;
    return 1;
}

/* The first 1,280 bytes of a slot of the boot space (docs/store.md, "The
 * boot space"), little-endian; zero from there to SYS_BOOT_SLOT_SV. */
struct sys_boot_slot {
    uint64_t magic;                   /* SYS_BOOT_SLOT_MAGIC */
    uint32_t version;                 /* SYS_BOOT_SLOT_VERSION */
    uint32_t state;                   /* SYS_BOOT_SLOT_EMPTY or SYS_BOOT_SLOT_ROOT */
    uint32_t attempts;                /* boots as current while good held another root */
    uint32_t line_len;                /* the line's bytes, below SYS_BOOT_LINE_MAX */
    uint64_t sv_size;                 /* the sv binary's bytes, 1 to SYS_BOOT_SLOT_SV_MAX */
    uint64_t init_size;               /* init's binary's bytes, 1 to SYS_BOOT_SLOT_INIT_MAX */
    uint8_t  root[32];                /* the root's hash, over the three below */
    uint8_t  sv_hash[32];             /* SHA-256 of the sv binary */
    uint8_t  init_hash[32];           /* SHA-256 of init's binary */
    uint8_t  zero[120];               /* zero */
    char     line[SYS_BOOT_LINE_MAX]; /* the line: compositor=, gateway=, replicator=, */
                                      /* source=, gpu=, home= and a hash each, one */
                                      /* space apart; NUL-padded */
};

    /* What CELL_START reads at its b (docs/m6.md 5). boot and sync are checked
     * before anything moves: each 0 or a Channel endpoint handle, the two not
     * the same object. SYS_CELL_ANY as the slot is the lowest free one, which
     * is what a load at run time asks for; init names the slot of a binary's
     * place on the line, so that a cell's index is the one typed. A slot is
     * free for a start when no cell runs in it and its share holds no unit
     * with writes not yet committed and no live cell spawned under it
     * (SYS_DIRTY_SHARE), whose writes the started cell would be charged
     * with. */
    #define SYS_CELL_ANY (~SYS_U64(0))
struct sys_cell_start {   /* 296 bytes */
    uint64_t binary;      /* a Memory handle, READ, holding the binary */
    uint64_t size;        /* its bytes */
    uint64_t boot;        /* a Channel endpoint handle that becomes the cell's boot_cap, moved */
                          /* with its rights, or 0 */
    uint64_t sync;        /* one that becomes its sync word, moved, or 0 */
    uint64_t flags;       /* SYS_CELL_CLIENT, SYS_CELL_REPLICATOR, SYS_CELL_DISCARD */
    uint64_t slot;        /* the slot to run in, which must be free, or SYS_CELL_ANY */
    uint64_t incarnation; /* out: 0 on entry; on success sv writes the new cell's */
                          /* incarnation, which its EXITED carries (low 32 bits) */
    uint64_t ram_share;   /* the slot's share of memory in bytes, whole blocks, for the */
                          /* cell and every cell spawned under it, their RAM, their */
                          /* Memory objects and their capability tables; 0 for the */
                          /* default, an eighth of the machine (SYS_CELL_RAM_SIZE, */
                          /* SYS_MEMORY_SIZE_MAX) */
    char name[SYS_BOOT_PATH_MAX]; /* the label, NUL-terminated: names heap and store */
};

/* What the Input's holder reads in a SYS_EVENT_INPUT event (docs/m5.md 3). */
struct sys_input { /* 32 bytes */
    uint32_t kind;
    uint32_t code;
    int32_t  value;
    int32_t  x, y; /* the pointer, in the display's pixels, with every record */
    uint32_t reserved;
    uint64_t time_ns; /* when sv read it, CLOCK_MONOTONIC */
};

    /* What INSPECT writes (docs/m6.md 6). */
    #define SYS_E_BUSY (-7)             /* a space the replicator maps with WRITE, or one */
                                        /* another live cell holds when the replicator   */
                                        /* maps it with WRITE (docs/kvr.md 2); a SPAWN's */
                                        /* table a live named cell holds; a start's      */
                                        /* store that has one writer and another live    */
                                        /* cell holds (SYS_BINARY_ONE_WRITER); the       */
                                        /* gateway's SHOT: ask again (cell/agent.h)      */
    #define SYS_CELL_STATE_FREE       0 /* no cell in the slot */
    #define SYS_CELL_STATE_RUNNABLE   1
    #define SYS_CELL_STATE_WAITING    2
    #define SYS_CELL_STATE_DONE       3  /* exited; its EXITED waits for room in init's queue */
    #define SYS_CELL_STATE_PAUSED     4  /* paused, running or in WAIT (SYS_OP_CELL_PAUSE) */
    #define SYS_INSPECT_HOLDS_DISPLAY 1  /* flags of a cell: the Display, with WRITE */
    #define SYS_INSPECT_HOLDS_INPUT   2  /* the Input, as its holder: with READ */
    #define SYS_INSPECT_HOLDS_SYSTEM  4  /* the System, with WRITE: init */
    #define SYS_INSPECT_CLIENT        8  /* a client of the compositor, SYS_CELL_CLIENT */
    #define SYS_INSPECT_REPLICATOR    16 /* the replicator, SYS_CELL_REPLICATOR (docs/kvr.md 3) */
    #define SYS_INSPECT_NO_OBJECT 0xffffffffu /* a space's object: none, no capability names it */

/* A cell's record. Its incarnation is the whole of sv's count of the
 * starts in the slot (docs/mailbox.md 6), from 1, which CELL_STOP and
 * CELL_PAUSE by the System take back, so that what is asked of a cell
 * from a record reaches no other that started in the slot since. Its name
 * is cut at 215 bytes, the field's but its NUL, which a longer name has
 * no room for. */
struct sys_inspect_cell { /* 256 bytes */
    uint32_t index;
    uint32_t state;       /* SYS_CELL_STATE_* */
    int64_t  code;        /* DONE, FREE: the last cell's exit code */
    uint64_t exits;       /* vCPU exits so far */
    uint64_t flags;       /* SYS_INSPECT_* */
    uint64_t incarnation; /* the cell's; DONE, FREE: the last one's */
    char     name[216];   /* its binary or its name, NUL-terminated; empty when free */
};

struct sys_inspect_cap { /* 48 bytes */
    uint32_t slot;
    uint32_t kind;   /* SYS_OBJ_* */
    uint32_t rights; /* SYS_RIGHT_* */
    uint32_t object; /* sv's index of the object: two capabilities to one object share it */
    uint64_t size; /* Memory: bytes; Space: blocks; Channel: messages waiting at this end; Cell: its
                      index */
    uint64_t mapped_ipa; /* Memory: where MEM_MAP put it, 0 if not */
    int64_t  peer;       /* Channel: sv's index of the other endpoint's object, which a */
                         /* capability to the other end has as its object, in whatever */
                         /* table; -1 for a capability that is not a Channel's */
    uint32_t holds;      /* the capabilities naming the object: in every cell's table, in */
                         /* transit inside messages, and sv's own, one of which is the  */
                         /* binary's for every cell that runs from a Memory object      */
    uint32_t reserved;   /* 0 */
};

struct sys_inspect_display { /* 32 bytes */
    uint32_t w, h;           /* the display's mode, in pixels */
    uint64_t frame;          /* the number of the frame presented last, from 1; 0 for none yet */
    uint64_t reserved[2];
};

struct sys_inspect_space { /* 64 bytes */
    uint64_t id[2];
    uint64_t blocks;
    uint64_t generation; /* the transaction that last changed it; 0 for none */
    uint32_t flags;      /* SYS_SPACE_*: SYNCED, NEW, DELETING */
    uint32_t index;      /* the store's number of the space, which sv's lines name it by */
    uint32_t object;     /* sv's index of its object, which a capability to the space has as */
                         /* its object; SYS_INSPECT_NO_OBJECT while no capability names it */
    uint32_t holds;      /* the capabilities naming it: in every cell's table and in transit */
                         /* inside messages; 0 with no object */
    uint64_t owner[2];   /* the owner's id; zero for none: what sv made, and one being deleted */
};

/* One CQ entry: a message that arrived for the cell, or an event of the
 * cell's own, written by sv at SYS_CQ_IPA + (i % SYS_CQ_ENTRIES) *
 * SYS_PAGE_SIZE for event number i. The cell reads it in place, and writes
 * it only to move an unread entry one place toward the newest ("Protocol").
 * The header is 96 bytes (docs/mailbox.md 7). */
struct sys_event {
    uint64_t endpoint; /* the cell's handle of the endpoint a message arrived */
                       /* on, the sender's for TAKEN and CLOSED, the Cell     */
                       /* capability for STARTED and ENDED, else 0            */
    uint32_t size;     /* payload bytes, 0..SYS_MSG_MAX */
    uint32_t kind;     /* SYS_EVENT_*: what the entry is */
    uint64_t seq;      /* send order across every endpoint of every cell; 0 */
                       /* for an event that is not a message */
    uint32_t ncaps;    /* the handles the receiver now holds, in the sender's */
    uint32_t reserved; /* order; 0 for an event that is not a message        */
    uint64_t caps[SYS_MSG_CAPS];
    uint8_t  payload[SYS_MSG_MAX]; /* the sender's bytes */
};

    #define SYS_EVENT_MESSAGE   1 /* a message from a Channel */
    #define SYS_EVENT_COMMITTED 2 /* a flush made the cell's transactions durable: */
                                  /* endpoint 0, size 8, the payload a uint64_t,   */
                                  /* the flushed generation                        */
    #define SYS_EVENT_FRAME 3     /* a frame the cell presented is on screen       */
                                  /* (docs/m4.md 2): endpoint 0, size 24, the      */
                                  /* payload three uint64_t: the frame, when it    */
                                  /* was shown (CLOCK_MONOTONIC), the period       */
    #define SYS_EVENT_INPUT 4     /* a person did something (docs/m5.md 3):         */
                                  /* endpoint 0, size 32, the payload a struct     */
                                  /* sys_input                                     */
    #define SYS_EVENT_REVISION 5  /* a space the cell maps as a snapshot committed a    */
                                  /* newer revision (docs/kvr.md 2): endpoint 0, size   */
                                  /* 16, the payload the handle whose snapshot window   */
                                  /* it is and the generation now current, one event    */
                                  /* per commit per such handle, the newest when        */
                                  /* several are pending, gone when the handle is       */
    #define SYS_EVENT_TAKEN 6     /* a pending send of the cell's completed (6 and 7:    */
                                  /* Decision 12 of docs/mailbox.md 13, K4 took 5)      */
                                  /* (docs/mailbox.md 3): endpoint the handle it sent   */
                                  /* on, or 0 once that handle has left the table,      */
                                  /* size 8, the payload a uint64_t, the seq            */
    #define SYS_EVENT_CLOSED 7    /* for a sender, a pending message of its was          */
                                  /* discarded with its direction: endpoint the handle  */
                                  /* it sent on, or 0 as for TAKEN, the payload the     */
                                  /* seq; for a counted receiver, no sender is left and */
                                  /* the queue is empty: endpoint its last pull's       */
                                  /* handle, the payload 0, its credits cleared         */
                                  /* (docs/mailbox.md 2)                                */
    #define SYS_EVENT_STARTED 8   /* a cell whose Cell capability this cell holds rang   */
                                  /* STARTED: endpoint that handle, size 0              */
    #define SYS_EVENT_ENDED 9     /* that cell ended: endpoint the handle, size 16, a    */
                                  /* struct sys_ended; the handle is inert from here. A */
                                  /* STARTED not yet on the CQ is folded into it, and   */
                                  /* one not yet on the CQ when the handle moves goes   */
                                  /* with it to its next holder (docs/mailbox.md 6)     */

/* SYS_EVENT_ENDED's payload. */
struct sys_ended {
    int64_t  code;  /* its exit code, or SYS_EXIT_STOPPED, SYS_EXIT_FAULTED */
    uint64_t flags; /* SYS_ENDED_STARTED */
};
    #define SYS_ENDED_STARTED 1 /* it rang STARTED: it ended in its program, not its start */

_Static_assert(
    SYS_CAP_SLOTS <= SYS_U64(1) << SYS_HANDLE_INDEX_BITS, "a slot's index fits a handle's");
_Static_assert(sizeof(struct sys_boot_info) == 112, "boot info is 112 bytes");
_Static_assert(offsetof(struct sys_event, payload) == 96, "the event's header is 96 bytes");
_Static_assert(sizeof(struct sys_ended) == 16, "ENDED's payload is 16 bytes");
_Static_assert(sizeof(struct sys_cap_slot) == 16, "a tag, its padding and a handle's word");
_Static_assert(
    sizeof(struct sys_boot_message) == 256 + 7 * sizeof(struct sys_cap_slot),
    "a boot message is 256 bytes and seven slots");
_Static_assert(
    offsetof(struct sys_boot_message, display) == 256
        && offsetof(struct sys_boot_message, gpu_recv) == 256 + 6 * sizeof(struct sys_cap_slot),
    "the slots where the language lays out seven opt handles after the 256 bytes");
_Static_assert(sizeof(struct sys_boot_slot) == 1280, "a slot's header and line are 1,280 bytes");
_Static_assert(offsetof(struct sys_boot_slot, root) == 40, "the root's hash at 40");
_Static_assert(offsetof(struct sys_boot_slot, line) == 256, "the line at 256");
_Static_assert(sizeof(struct sys_boot_slot) <= SYS_BOOT_SLOT_SV, "a slot's header before its sv");
_Static_assert(
    SYS_BOOT_SLOT_SV + SYS_BOOT_SLOT_SV_MAX == SYS_BOOT_SLOT_INIT
        && SYS_BOOT_SLOT_INIT + SYS_BOOT_SLOT_INIT_MAX == SYS_BLOCK_SIZE,
    "a slot's regions fill its block");
_Static_assert(sizeof(struct sys_cell_start) == 296, "a CELL_START's arguments are 296 bytes");
_Static_assert(sizeof(struct sys_inspect_cell) == 256, "a cell's inspection is 256 bytes");
_Static_assert(
    offsetof(struct sys_inspect_cell, incarnation) == 32
        && offsetof(struct sys_inspect_cell, name) == 40,
    "a cell's incarnation at 32 and its name at 40, where garden and the language read them");
_Static_assert(sizeof(struct sys_inspect_cap) == 48, "a capability's inspection is 48 bytes");
_Static_assert(sizeof(struct sys_inspect_space) == 64, "a space's inspection is 64 bytes");
_Static_assert(sizeof(struct sys_inspect_display) == 32, "a display's inspection is 32 bytes");
_Static_assert(SYS_TREE_SIZE % SYS_PAGE_SIZE == 0, "the tree object is whole pages");
_Static_assert(sizeof(struct sys_input) == 32, "an input record is 32 bytes");
_Static_assert(sizeof(struct sys_slot) == SYS_SLOT_SIZE, "slot is 64 bytes");
_Static_assert(sizeof(struct sys_ring) == SYS_RING_HEADER_SIZE, "ring header is 64 bytes");
_Static_assert(offsetof(struct sys_ring, head) == SYS_RING_HEAD_OFFSET, "head offset");
_Static_assert(offsetof(struct sys_ring, tail) == SYS_RING_TAIL_OFFSET, "tail offset");
_Static_assert(offsetof(struct sys_ring, cq_head) == SYS_RING_CQ_HEAD_OFFSET, "cq_head offset");
_Static_assert(offsetof(struct sys_ring, cq_tail) == SYS_RING_CQ_TAIL_OFFSET, "cq_tail offset");
_Static_assert(
    SYS_RING_HEADER_SIZE + SYS_RING_SLOT_COUNT * SYS_SLOT_SIZE == SYS_RING_SIZE,
    "header plus slots fill the ring exactly");
_Static_assert(sizeof(struct sys_fault) == SYS_FAULT_SIZE, "fault record is 288 bytes");
_Static_assert(offsetof(struct sys_fault, esr) == SYS_FAULT_ESR_OFFSET, "esr offset");
_Static_assert(offsetof(struct sys_fault, elr) == SYS_FAULT_ELR_OFFSET, "elr offset");
_Static_assert(offsetof(struct sys_fault, far) == SYS_FAULT_FAR_OFFSET, "far offset");
_Static_assert(offsetof(struct sys_fault, spsr) == SYS_FAULT_SPSR_OFFSET, "spsr offset");
_Static_assert(offsetof(struct sys_fault, x) == SYS_FAULT_X_OFFSET, "x offset");
_Static_assert(offsetof(struct sys_fault, sp) == SYS_FAULT_SP_OFFSET, "sp offset");
_Static_assert(
    SYS_RING_IPA + SYS_RING_SIZE == SYS_BOOT_END, "ring is the last 64 KiB of RAM's first GiB");
_Static_assert(
    SYS_BOOT_INFO_IPA + SYS_U64(0x10000) == SYS_RING_IPA, "boot info is the 64 KiB below the ring");
_Static_assert(
    SYS_CQ_IPA + SYS_CQ_SIZE == SYS_BOOT_INFO_IPA, "the CQ is the 64 KiB below the boot info");
_Static_assert(SYS_CQ_ENTRIES* SYS_PAGE_SIZE == SYS_CQ_SIZE, "the CQ is SYS_CQ_ENTRIES pages");
_Static_assert(
    SYS_CELL_RAM_IPA % SYS_MEMSLOT_ALIGN == 0 && SYS_CELL_RAM_SIZE % SYS_MEMSLOT_ALIGN == 0,
    "RAM memslot is 64 KiB aligned");
_Static_assert(
    SYS_BOOT_BLOCK_IPA + SYS_BLOCK_SIZE == SYS_BOOT_END && SYS_STACK_BOTTOM >= SYS_BOOT_BLOCK_IPA
        && SYS_STACK_BOTTOM % SYS_MEMSLOT_ALIGN == 0,
    "the boot state is a memslot of 64 KiB units inside the last block of RAM's first GiB");
_Static_assert(
    SYS_RAM_BLOCKS_MAX* SYS_BLOCK_SIZE == SYS_BOOT_BLOCK_IPA - SYS_CELL_RAM_IPA,
    "the blocks a start may commit are those of RAM's first GiB but the last");
_Static_assert(SYS_BINARY_RAM % 8 == 0, "the binary's word is aligned");
_Static_assert(
    SYS_BINARY_FLAGS % 4 == 0 && SYS_BINARY_FLAGS + 4 == SYS_BINARY_RAM,
    "the binary's flags are aligned, between its branch and its word");
_Static_assert(SYS_DOORBELL_IPA + SYS_DOORBELL_SIZE <= SYS_CELL_RAM_IPA, "doorbell is below RAM");
_Static_assert(sizeof(struct sys_mem_info) == 16, "mem info is 16 bytes");
_Static_assert(sizeof(struct sys_zone) == 48, "a zone is 48 bytes");
_Static_assert(sizeof(struct sys_space_info) == 48, "space info is 48 bytes");
_Static_assert(
    SYS_SPACE_WINDOW_IPA >= SYS_WINDOW_IPA + SYS_WINDOW_SIZE,
    "space windows are above the Memory windows");
_Static_assert(
    SYS_SPACE_WINDOW_IPA + SYS_SPACE_WINDOWS * SYS_BLOCK_SIZE <= SYS_U64(1) << 40,
    "space windows are inside the 40-bit IPA space");
_Static_assert(
    SYS_SPACE_WINDOW_IPA == SYS_U64(3) << 38,
    "space windows begin the last quarter of the 40-bit IPA space, 768 GiB");
_Static_assert(SYS_SPACE_WINDOWS == SYS_SPACE_BLOCKS_MAX, "a cell can map a whole space");
_Static_assert(SYS_BLOCK_POOL_LEAST % SYS_BLOCK_SIZE == 0, "the block pool is whole blocks");
_Static_assert(SYS_HEAP_VA == ~SYS_U64(0) << 48, "the heap starts the 48-bit high half");
_Static_assert(
    SYS_HEAP_BLOCKS_MAX* SYS_BLOCK_SIZE == SYS_U64(0x40000000),
    "the heap's blocks fill one level-2 table, 1 GiB");
_Static_assert(SYS_SPACE_VA == SYS_HEAP_VA + (SYS_U64(1) << 40), "space slots one TiB up");
_Static_assert(SYS_SPACE_SLOTS == SYS_SPACE_WINDOWS, "a slot per window");
_Static_assert(
    SYS_SPACE_SLOTS* SYS_BLOCK_SIZE == 4 * SYS_U64(0x40000000),
    "the slots fill four level-2 tables, 4 GiB");
_Static_assert(
    sizeof(struct sys_event) == SYS_PAGE_SIZE, "an event, a CQ entry, is exactly one page");
_Static_assert(
    SYS_OBJECTS_SHARE >= 2 && SYS_OBJECTS_SHARE <= SYS_OBJECTS_MAX,
    "a slot's share of the table holds a Channel and is no more than the table");
_Static_assert(
    SYS_MEMORY_SIZE_MAX % SYS_BLOCK_SIZE == 0 && SYS_MEMORY_SIZE_MAX <= SYS_WINDOW_SIZE,
    "the largest object is whole blocks, and no more than a cell can map");
_Static_assert(
    SYS_WINDOW_IPA == SYS_U64(1) << 39,
    "the window region begins level-0 entry 1 of the cell's map: RAM has entry 0 to grow in");
_Static_assert(
    SYS_CELL_RAM_IPA == SYS_U64(0x40000000) && SYS_CELL_RAM_END == SYS_U64(1) << 39,
    "RAM is level-1 entries 1 to 511 of level-0 entry 0 of the cell's map");
_Static_assert(
    SYS_BOOT_END == SYS_CELL_RAM_IPA + SYS_U64(0x40000000) && SYS_BOOT_END <= SYS_CELL_RAM_END,
    "the boot state ends RAM's first GiB");
_Static_assert(
    SYS_RAM_UNIT_STEP* SYS_BLOCK_SIZE == SYS_U64(0x40000000),
    "a GiB is SYS_RAM_UNIT_STEP blocks: the n-th doubling's units of 2^n blocks are its 2^n GiB");
_Static_assert(
    SYS_RAM_UNIT_BLOCKS* SYS_BLOCK_SIZE == 2 * SYS_U64(0x40000000),
    "the units of one block end at 2 GiB, where sys_ram_unit_of's logarithm is 1");
_Static_assert(
    SYS_RAM_UNIT_LAST >= 1 && SYS_RAM_UNIT_LAST <= SYS_RAM_UNIT_STEP
        && (SYS_U64(0x40000000) << SYS_RAM_UNIT_DOUBLINGS)
                   + SYS_RAM_UNIT_LAST * (SYS_BLOCK_SIZE << SYS_RAM_UNIT_DOUBLINGS)
               == SYS_CELL_RAM_SIZE,
    "the last unit ends RAM: 510 of 512 MiB from 256 GiB");
_Static_assert(
    SYS_RAM_BLOCKS_MAX < SYS_RAM_UNIT_STEP,
    "the boot state's block is a unit of one block, of RAM's first GiB");
_Static_assert(
    SYS_WINDOW_IPA % SYS_U64(0x40000000) == 0 && SYS_WINDOW_SIZE % SYS_U64(0x40000000) == 0
        && SYS_WINDOW_SIZE <= SYS_U64(0x40000000) << 9,
    "the window region is whole level-1 entries, 1 GiB each, of one level-1 table of the "
    "cell's map");
_Static_assert(SYS_WINDOW_IPA >= SYS_CELL_RAM_END, "window is above RAM");
_Static_assert(
    SYS_WINDOW_IPA + SYS_WINDOW_SIZE == SYS_SPACE_WINDOW_IPA,
    "the Memory objects' windows end where the space windows begin");
_Static_assert(
    SYS_WINDOW_IPA + SYS_WINDOW_SIZE <= SYS_U64(1) << 40, "window is inside the 40-bit IPA space");
_Static_assert(
    SYS_STACK_BOTTOM > SYS_CELL_RAM_IPA && SYS_STACK_BOTTOM % SYS_PAGE_SIZE == 0,
    "the native stack's bottom is a page boundary in RAM");
_Static_assert(
    SYS_DATA_STACK_VA == 2 * (SYS_U64(1) << 39) && SYS_DATA_STACK_SIZE == 2 * SYS_U64(0x40000000)
        && SYS_DATA_STACK_STRIDE == 2 * SYS_DATA_STACK_SIZE,
    "a data stack is entries 4k and 4k + 1 of level-0 entry 2's table, its guard the two after");
_Static_assert(
    SYS_DATA_STACK_VA >= SYS_U64(1) << 40,
    "the data stacks are above every guest-physical address, 40 bits (cell/mmu.S, IPS)");
_Static_assert(
    SYS_DATA_STACKS_MAX* SYS_DATA_STACK_STRIDE <= SYS_U64(1) << 39,
    "the data stacks and their guards are inside level-0 entry 2, 512 GiB");
_Static_assert(
    SYS_DATA_STACK_PAGES_PER_FAULT >= 1
        && SYS_DATA_STACK_PAGES_PER_FAULT <= SYS_DATA_STACK_SIZE / SYS_PAGE_SIZE,
    "pages per fault is at least one and at most a stack");
_Static_assert(
    SYS_DATA_STACK_PAGES_PER_FAULT <= SYS_BLOCK_SIZE / SYS_PAGE_SIZE,
    "a fault hands out no more pages than the smallest unit has: the pages mapped beside the "
    "touched one are not touched, and more of them than a unit would leave a whole unit "
    "untouched below the next touch, which sv refuses as stray (SYS_CELL_RAM_SIZE)");
_Static_assert(
    SYS_POOL_MIN % SYS_PAGE_SIZE == 0 && SYS_POOL_MIN <= SYS_STACK_BOTTOM - SYS_CELL_RAM_IPA,
    "the pool's minimum is whole pages below the native stack");

#endif /* __ASSEMBLER__ */
#endif /* CELL_SYS_H */
