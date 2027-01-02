/* cell/sys.h: the ABI between Bedrock and cells. The single source of truth: Bedrock and
 * the cell runtime both include it and neither redefines anything in it.
 *
 * Usable from C11 and from assembly. Assembly sees the constants; structs and layout assertions are
 * C only.
 *
 * Pointers that cross the cell boundary are IPAs carried as uint64_t, never
 * as C pointers. Bedrock bounds-checks every one against the cell's committed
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

/* ---- Cell addresses -------------------------------------------------- */

/* The cell's flat binary starts at 1 GiB. IPAs passed through the ring
 * name bytes of its RAM; those addresses have the same values in the cell. */
#define SYS_CELL_RAM_IPA SYS_U64(0x40000000)

/* Put /cell at the start of the same 2 MiB region as the runtime.
 * This reuses its last-level page table on 4 KiB Linux. The kernel's
 * MAP_FIXED_NOREPLACE checks for overlap at every cell start. */
#define SYS_LAUNCHER_IPA SYS_U64(0x3fe00000)

/* One host page of shared runtime code, RX below RAM with a guard of
 * at least SYS_MAP_ALIGN. Close enough for direct branches from small
 * binaries. No cell buffer, stack, window or space can name this range. */
#define SYS_RUNTIME_IPA (SYS_CELL_RAM_IPA - 2 * SYS_MAP_ALIGN)

/* 511 GiB of address space. At start Bedrock maps the initial blocks named
 * by the binary, then the boot state. Everything outside the binary and
 * boot records reads as zero. On a first read or write Bedrock grants only the
 * next RAM unit in order, skipping the boot block. All blocks beyond the
 * first count against the cell's slot and the machine's room. A
 * refused start returns SYS_E_FULL; a refused first touch ends the cell.
 * The native stack's guard is never granted. */
#define SYS_CELL_RAM_SIZE SYS_U64(0x7FC0000000)
#define SYS_CELL_RAM_END  (SYS_CELL_RAM_IPA + SYS_CELL_RAM_SIZE) /* 0x8000000000 */

/* Ring, boot info, CQ, native stack and guard occupy the last block of
 * RAM's first GiB, which the page pool skips. */
#define SYS_BOOT_END SYS_U64(0x80000000)

/* The binary is loaded at RAM base and _start is its first byte. */
#define SYS_CELL_ENTRY_IPA SYS_CELL_RAM_IPA

/* Ring: the last 64 KiB of RAM's first GiB. 64 KiB is one host page on 64 KiB kernels and
 * a whole number of pages on 4 KiB and 16 KiB kernels. */
#define SYS_RING_IPA  (SYS_BOOT_END - SYS_U64(0x10000)) /* 0x7FFF0000 */
#define SYS_RING_SIZE SYS_U64(0x10000)

/* The 64 KiB below the ring: boot info at the start, a single slot for
 * fault handling and stack reuse at the end. Both are committed at boot. */
#define SYS_BOOT_INFO_IPA  (SYS_BOOT_END - SYS_U64(0x20000)) /* 0x7FFE0000 */
#define SYS_FAULT_SLOT_IPA (SYS_RING_IPA - SYS_SLOT_SIZE)

/* The completion queue (CQ): the 64 KiB below the boot info, SYS_CQ_ENTRIES
 * events of one page each (struct sys_event), written by Bedrock as messages
 * arrive for the cell and read by the cell in place. The counters are in
 * the ring header. */
#define SYS_CQ_IPA     (SYS_BOOT_END - SYS_U64(0x30000)) /* 0x7FFD0000 */
#define SYS_CQ_SIZE    SYS_U64(0x10000)
#define SYS_CQ_ENTRIES 16

/* The native stack: 1 MiB, growing down from the CQ; set by the cell's
 * _start. 16-byte aligned, as AAPCS64 requires. Exactly
 * 1 MiB, not at least, so that the page pool is every page from the end of
 * .bss to its bottom (docs/stacks.md 3); cell/cell.ld asserts that the
 * binary and .bss leave at least SYS_POOL_MIN of pool below it. */
#define SYS_STACK_TOP    SYS_CQ_IPA
#define SYS_STACK_SIZE   SYS_U64(0x100000)
#define SYS_STACK_BOTTOM (SYS_STACK_TOP - SYS_STACK_SIZE) /* 0x7FED0000 */

/* The last block of RAM's first GiB: the native stack's guard, 832 KiB
 * that Bedrock never maps, then the boot state from SYS_STACK_BOTTOM,
 * committed at the start as a mapping of its own. The blocks below it are
 * the ones a start may commit, SYS_RAM_BLOCKS_MAX of them, and the page
 * pool steps over this one. */
#define SYS_BOOT_BLOCK_IPA (SYS_BOOT_END - SYS_BLOCK_SIZE) /* 0x7FE00000 */
#define SYS_RAM_BLOCKS_MAX 511

/* The unit Bedrock commits at a first touch, by its offset from RAM's base
 * (sys_ram_unit_of, below): a block, 2 MiB, in the first 2 GiB, unit i
 * being block i; and from there a size that doubles each time the offset
 * does, 512 units to a doubling: 4 MiB from 2 GiB, 8 MiB from 4 GiB, and
 * so on to 512 MiB from 256 GiB. So a unit past 2 GiB is at most 1/512 of
 * the RAM below it, which is what promising it whole overshoots by, and a
 * cell needs at most SYS_RAM_UNITS of them. Unit 511 holds the boot state.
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
 * (cell/cell.ld computes it). Bedrock reads it from the binary at every start,
 * refuses a binary whose word is below its own blocks or past
 * SYS_RAM_BLOCKS_MAX, and commits those blocks, at least
 * SYS_RAM_START_LEAST, before the cell runs. */
#define SYS_BINARY_RAM 8
/* Executable branch to the EL0 signal handler, called with the saved sys_fault. */
#define SYS_BINARY_FAULT 16
/* What the binary's machine code needs of the CPU, 32 bits at this byte,
 * after the fault branch: the bits of the host's AT_HWCAP (Linux arm64
 * UAPI, asm/hwcap.h) for the instruction sets its build's target lets the
 * compiler use (Makefile, CELL_MARCH and CELL_ISA; cell/start.S). A build
 * target compiles for its host, the Mac's for more than the web's, so a
 * binary may meet a host that lacks what it was compiled for: Bedrock reads
 * the word with the others at every start and refuses a binary that names
 * a bit its host's AT_HWCAP has not, before any instruction of it runs. */
#define SYS_BINARY_ISA 20
/* SHA-256 over the runtime target, exports and bytes (tools/cell-runtime.py).
 * A root supplied by init may select another exact build at CELL_SPAWN,
 * and a selected program runs on the one its Image holds. Otherwise the
 * embedded version applies. A fork keeps its parent's. */
#define SYS_BINARY_RUNTIME 24
/* The hashed artifact is packed little-endian. The tag with NUL, the
 * 4-byte ISA word and three 7-byte NUL-terminated names each followed
 * by an 8-byte address precede up to one page of instructions. */
#define SYS_RUNTIME_TAG    "garden-runtime-v3"
#define SYS_RUNTIME_HEADER (18 + 4 + 3 * (7 + 8))
#define SYS_RUNTIME_MAX    (SYS_RUNTIME_HEADER + SYS_PAGE_SIZE)
/* The binary's shared word, 64 bits after the runtime digest: the
 * bytes from its start to the end of its .rodata (cell/cell.ld), which the
 * program never writes. When the binary's Memory object has no writer and
 * so never will again (bedrock/cap.h, writers), Bedrock maps the whole host pages of
 * those bytes into every cell that runs it straight from the object, read
 * and execute only, and copies only the rest: floor(min(word, size) /
 * host page) * host page bytes. A cell's store into them ends the cell
 * with its fault record (bedrock/cell.c, ram_access): a cell cannot write its
 * own code. A binary whose object has a writer is copied whole, as is one
 * whose word is less than a host page, or every binary on a host whose
 * instruction cache is not PIPT (CTR_EL0.L1Ip), and its RAM is all
 * writable. Bedrock
 * refuses a binary whose word is past its end, as one built before the
 * word has. */
#define SYS_BINARY_SHARED 56
/* The least a start commits from RAM's base, and what of it a start is
 * counted as without asking (bedrock/main.c, start_memory): the block that
 * holds the binary's first byte. Every block past it is charged to the
 * slot's share and promised to the machine's room, the start's and a
 * first touch's alike. One, since a cell's touch of RAM outside its
 * mappings is a fault Bedrock hears and grants in order (bedrock/cell.c,
 * ram_access): the binary's word is the least the cell needs. */
#define SYS_RAM_START_LEAST 1

/* The binary's flags, 32 bits at this byte, before its word, which
 * cell/start.S branches over too: what the program says of itself that
 * Bedrock holds a start to. The value of the absolute symbol cell_binary_flags
 * when the program defines one, which lang does, and 0 when it does not,
 * the value a weak reference to it takes. Bedrock reads them with the word at
 * every start. Zero declares no namespaces, SYS_BINARY_ONE_WRITER just
 * the writable default table. Otherwise the word is the aligned link
 * address of a sys_namespace_header in the binary. Its access rows are
 * indexed by entry (zero for main),
 * followed by count-1 namespace names of SYS_NAMESPACE_NAME bytes.
 * Bit i names slot i in reads and writes, bit zero the default table. */
#define SYS_BINARY_FLAGS 4
/* The program keeps persistent roots, which it writes in its default
 * store's table at its start and at its commits (docs/lang.md 3): the
 * store has one writer. Bedrock counts WRITE grants to the selected store
 * in tables and queued messages. It discounts the incoming grant on a
 * direct start and the replicator's other grants. Any remaining WRITE
 * gives SYS_E_BUSY (docs/kv.md 5). An unnamed worker gets the store
 * with READ alone. A start under fork= gets a fork that nobody holds.
 * lang uses the compact value for own-table roots alone. In an extended
 * declaration, main's default WRITE bit carries the same reservation. */
#define SYS_BINARY_ONE_WRITER 1
/* Bit 1 is free in compact flags and aligned namespace addresses. Its presence
 * requires a checked blob manifest even when the trailer was truncated. */
#define SYS_BINARY_ASSETS 2

#define SYS_NAMESPACE_SLOTS 32 /* one bit per name in CELL_FORK flags */
#define SYS_NAMESPACE_NAME  65 /* a G identifier of up to 64 bytes and its NUL */

/* Allocation granularity of Bedrock's backing ranges and Memory windows. */
#define SYS_MAP_ALIGN SYS_U64(0x10000)

/* ---- Cells and scheduling (docs/m1.md 2.4) ---------------------------- */

/* A cell's index, the slot it runs in, is below this: what every op,
 * message and record that names a cell carries, in 32 bits. How many cells
 * run at once is no constant: Bedrock's table of slots grows as cells start, and
 * Bedrock asks the machine's memory at each start whether it holds one more
 * (bedrock/main.c, "The cells' limit"); this bounds the table's directory.
 * 131,072: a small cell is 0.40 to 0.44 MiB of the host's memory
 * (docs/measurements/gc-sections.md), so the index space is 51 to
 * 56 GiB of them, more than a host this runs on has; its three
 * descriptors a cell are three eighths of the kernel's default ceiling
 * for a process, 1,048,576 (fs.nr_open); and the directory, a pointer for every
 * 64 slots, is 16 KiB of Bedrock. Not more, since nothing could use it, and a
 * larger number is this line and nothing else. What a host reaches first
 * on the way there is the kernel's count of a process's mappings, 65,530
 * by default (vm.max_map_count): a slot was five of them when that was
 * counted, some 13,000 slots, two of the five the small-page ends its
 * RAM no longer has, and one more while its cell shares its binary
 * (SYS_BINARY_SHARED: Bedrock's view of those pages is a mapping of its own),
 * and the count has not been taken again; the start
 * past it is one the host refuses (docs/m6.md 5). A cell that ends
 * leaves its slot to the next start (docs/m6.md 5). */
#define SYS_CELL_INDEX_LIMIT 131072

/* The latest a flush begins after a COMMIT without SYNC, or once the flush
 * being written then has ended (docs/m2.md 3): Bedrock's one-shot tick. The
 * host's scheduler preempts cells; nothing of Bedrock's does (docs/m3.md 3). */
#define SYS_FLUSH_NS 10000000 /* 10 ms */

/* ---- Capabilities (docs/m1.md 2.1) ------------------------------------ */

/* The slots a cell's table grows to, and the indices Bedrock's objects have. A
 * table starts with a step of slots and grows a step at a time as its
 * cell takes capabilities, each step charged to its slot's share of RAM
 * (bedrock/cap.h, CAP_STEP), and gives them back at the cell's end: 65,536,
 * every index a handle has (SYS_HANDLE), so 65,535 capabilities at once,
 * slot 0 being none, where the share has room; a network server holds a
 * handle a connection. A slot is
 * retired by CAP_DROP and filled again under another generation
 * (SYS_HANDLE); an object lives while a capability names it, in a table or
 * in a queued message, and its entry is the next object's after that.
 *
 * Bedrock grows the object table a step at a time. SYS_OBJECT_INDEX_LIMIT
 * bounds its address space and that of the I/O pool, at most one full
 * FIFO per index. Bedrock checks machine room for each step and each
 * Channel's usable directions at creation. A refusal is SYS_E_FULL. */
#define SYS_CAP_SLOTS          65536
#define SYS_OBJECT_INDEX_LIMIT 1048576
/* What an object costs the slot that made it: no count of objects bounds a slot. The objects
 * its cells' ops made (MEM_CREATE one, CHANNEL_CREATE two, CELL_FORK one and a named spawn's
 * table one) that are not freed yet, and the Space capabilities its cells hold, below, are
 * charged to the slot's share of memory (SYS_MEMORY_SIZE_MAX) for the bytes Bedrock keeps for each:
 * an entry of its table and its rows of the side tables, plus SYS_CHANNEL_DEPTH
 * records for each direction that can queue messages. Only occupied records
 * need backing (bedrock/cap.c). An op past the share is SYS_E_FULL, as a MEM_CREATE past the
 * share is. Init makes Channels for the cells it wires, each of its own share. A spawned cell
 * has no share of its own: what it makes is
 * charged to the slot its spawner is charged to, for its life, so that a booted or started cell and
 * every cell spawned under it have one share between them, and a program gains nothing by spawning
 * into the slots that are free. A quota and no reservation. What Bedrock makes for itself (a cell's
 * binary, its heap's and its binary's store's Space objects, the ports) is charged to no slot; a
 * named spawn's table is the spawner's to have, one a word.
 * A Space's object is Bedrock's, and what pays for it follows the capabilities to it, not the cell
 * that first opened it, so that a cell that hands spaces out to be mapped (sys.fs,
 * docs/file_system.md) is not charged for what its clients hold. Each capability to a space that
 * a cell's op made (SPACE_CREATE, SPACE_OPEN, CAP_CLONE) or that a cell's message brought is one
 * object of the share of the cell that holds it, two handles to one space two; one inside a
 * message is one of the sender's until a cell takes it, so that MSG_SEND and CELL_FORK are
 * SYS_E_FULL for a share with no room for one that is lent, or that Bedrock gave the cell and that
 * cost it nothing (its heap's and store's, a binding, a blob's from ASSET_OPEN), while a moved one
 * takes its charge along. What a blob table binds (ASSETS_BIND) is one object each of the share
 * that takes the table, with it: a root's slot's at CELL_SPAWN, the catalog owner's at
 * PROGRAM_ASSETS and PROGRAM_IMAGE; Bedrock lends the room while the binder writes it, for one
 * table's. A cell whose share has no room takes such a capability as SYS_E_FULL in the handle's
 * place, the capability released (struct sys_event). */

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
#define SYS_OBJ_INSTANCE \
    6 /* the instance: this running Garden. READ is the inspector, WRITE changes */
      /* what runs (docs/m6.md 1)                                                */
#define SYS_OBJ_CELL \
    7 /* a cell CELL_FORK or CELL_SPAWN made: WRITE and TRANSFER, whose drop ends  */
      /* the cell (docs/mailbox.md 6)                                              */

#define SYS_OBJ_CLIPBOARD 8 /* host clipboard bridge offered to the root */

/* 9..11 encode Channel directions in an entry event. */
#define SYS_OBJ_IMAGE   12 /* init's checked resident code or content, never transferable */
#define SYS_OBJ_PROGRAM 13 /* READ starts this entry, TRANSFER permits forwarding it */

#define SYS_RIGHT_READ  0x1 /* Memory, space: the cell may read the pages */
#define SYS_RIGHT_WRITE 0x2 /* Memory, space: the cell may write the pages */
#define SYS_RIGHT_SEND  0x4 /* Channel endpoint: the cell may MSG_SEND on it */
#define SYS_RIGHT_RECV  0x8 /* Channel endpoint: messages sent to it reach the */
                            /* cell: by MSG_RECV (docs/mailbox.md 4) */

/* Authority over the handle itself. Only the rights explicitly requested
 * on a clone or delivery travel with it. */
#define SYS_RIGHT_DUPLICATE 0x10
#define SYS_RIGHT_TRANSFER  0x20
#define SYS_RIGHT_DELEGATE  (SYS_RIGHT_DUPLICATE | SYS_RIGHT_TRANSFER)
#define SYS_RIGHT_SNAPSHOT  0x40 /* Space: map committed revisions only, also on owned spaces */
#define SYS_RIGHT_SAME      0xffffffffu /* delivery with the source handle's rights */

/* ---- Messages (docs/mailbox.md 3, 4, 5) ------------------------------- */

/* Payload bytes per message: SYS_PAGE_SIZE minus the 96-byte header of a
 * struct sys_event, so that an event, a CQ entry, is exactly one page. */
#define SYS_MSG_MAX 4000

/* Handles one message moves (docs/mailbox.md 5; Decision 8 of
 * docs/mailbox.md 13): a request with its reply channel and a Memory
 * object is a few; eight keep the event's header at 96 bytes, and the
 * array is in every event. */
#define SYS_MSG_CAPS 8

/* Each FIFO position admits a full message with attachments. A send into
 * a queue with all 16 used is SYS_E_FULL, or SYS_E_AGAIN for a send that
 * asks to be told of room (SYS_MSG_ROOM); nothing in Bedrock ever waits for
 * room. The depth CHANNEL_CREATE sets, 0 to SYS_CHANNEL_DEPTH, is how many
 * of them are the buffer a send completes into at once (docs/mailbox.md
 * 3); a Channel Bedrock makes has depth 16. */
#define SYS_CHANNEL_DEPTH 16

/* A pending slot lasts until withdrawal or TAKEN or CLOSED reaches the CQ.
 * Count each active per-handle wait and each unposted per-handle ROOM
 * separately, even on the same handle. The cell-wide retry costs no slot.
 * 128 matches the language's coroutine table (docs/mailbox.md 3, 13). */
#define SYS_SENDS_PENDING_MAX 128
/* Concurrent claims per lender, including returns waiting for CQ room. */
#define SYS_LOANS_MAX 32

/* MSG_SEND: complete at once or refuse without queuing (docs/mailbox.md 3). */
#define SYS_MSG_NOW 0x1
/* MSG_SEND: ask for one SYS_EVENT_ROOM on refusal for a full queue,
 * or with SYS_MSG_NOW for lack of buffer space or a ready receiver.
 * SYS_E_AGAIN means a retry is owed. A slot freed in a full queue,
 * space in the buffer, a taker on an empty rendezvous or a close tells
 * all waiters to retry. Requests on one handle share a wait. Dropping
 * the handle cancels it. A note already owed stays pending until posted
 * and names 0 if the handle leaves before posting. A new wait needs one
 * pending slot, else SYS_E_FULL for an ordinary send. At that limit
 * NOW with ROOM returns SYS_E_AGAIN and shares one cell-wide ROOM
 * (endpoint 0) when a pending slot frees. A byte-stream port tells all
 * waiters on any output drain or close. Clipboard and network device
 * ends give no ROOM on SYS_E_FULL. The next bit after NOW. */
#define SYS_MSG_ROOM 0x2
/* With ROOM, an ordinary blocking send. The sender may withdraw its
 * positive sequence until TAKEN or CLOSED.
 * The next bit after ROOM. */
#define SYS_MSG_OFFER 0x4
/* MSG_RECV: b = 0 clears this handle's credit and returns zero. With b in
 * 1..SYS_CQ_ENTRIES, retire up to b unused credits on this delivery
 * handle and return how many. Already posted messages stay with the cell. */
#define SYS_RECV_CANCEL 0x1
/* MSG_RECV with b = 1 consumes the latest MSG_SEND result in this
 * doorbell, even across WAIT. Only an immediate success (zero) issues
 * the pull and returns its result. Otherwise return zero without demand.
 * For a pending send, wait for TAKEN or CLOSED and pull separately if
 * needed. A failed pull never undoes a send. The next bit after CANCEL. */
#define SYS_RECV_IF_SENT 0x2
/* MSG_RECV with b = 0: query without changing credit or its owner.
 * Result >> 1 identifies this cell's receiver while held, so aliases can
 * coordinate pulls. Bit 0 certifies a bound device port's
 * sole, nondelegable receive handle with no outstanding credit. */
#define SYS_RECV_IDENTIFY 0x4
/* MSG_RECV with b = 1..SYS_CQ_ENTRIES: take up to b messages now, after
 * outstanding credits. Polls and byte-stream prefetch leave no credit that
 * could redirect or crowd out another handle's receive. Next bit after IDENTIFY. */
#define SYS_RECV_NOW 0x8

/* ---- Memory objects and the window region ----------------------------- */

/* Object sizes are multiples of the smallest page any host has. */
#define SYS_PAGE_SIZE SYS_U64(0x1000)

/* A Memory object is as large as its maker asks, to SYS_MEMORY_SIZE_MAX,
 * the window region a cell maps it in (SYS_WINDOW_SIZE, below): what
 * bounds it is the machine's room and its slot's share, and no pool. Bedrock
 * keeps one of a block or more in a mapping of its own, and gives that
 * back to the host when the
 * object's last capability is destroyed; the smaller ones it cuts from a
 * pool of its own in units of SYS_MAP_ALIGN, so that each can be a
 * separately mapped range, and clears when they are freed. The
 * pool is address space of Bedrock's, twice what the objects of its table
 * hold at the most, so that it is not what refuses a small object before
 * the table, the share or the room does (bedrock/cap.c, POOL_SIZE).
 *
 * An object is promised whole when it is made: the machine is asked for
 * all of it then (bedrock/room.h), whatever a cell touches of it later, which
 * Bedrock is not told of; one of a block or more as whole blocks, since the
 * host backs a block at the touch of a byte. And it is charged whole to
 * its slot's share of memory, the one RAM is charged to
 * (SYS_CELL_RAM_SIZE): a megabyte for each of a slot's live cells, what
 * they hold of RAM past their first
 * blocks, what the Memory objects they made hold, their data stack aliases,
 * their capability tables past the first step of each (SYS_CAP_SLOTS), and what
 * Bedrock keeps for the objects they made (SYS_CAP_SLOTS, above) stay within the
 * share together, what the start named or its starter's own limit: init
 * gives a start that names none a half of the machine. A
 * MEM_CREATE that would pass it is SYS_E_FULL, as a start is and an op
 * that makes any other object, and a unit
 * of RAM past it is refused. One number for a slot: a program holds a
 * large value as a data stack or as an object, and spends its room on
 * cells, Channels or bytes, and whoever gives it room
 * should not have to know which. Charged to the slot, not the cell, and
 * until the object is freed, whoever holds it by then: a cell cannot shed
 * its charge by handing what it made to another and ending, and no cell
 * is started in the slot until that holder lets go (a CELL_SPAWN that
 * names the slot is SYS_E_FULL, and SYS_CELL_ANY passes it over), so
 * that none is charged with memory it never made.
 * The slot is the cell's own, or for a spawned cell the one its spawner
 * is charged to, as SYS_CAP_SLOTS says. A quota and no reservation. */
#define SYS_MEMORY_SIZE_MAX SYS_WINDOW_SIZE
/* The most shares on one chain, the top one included (bedrock/cap.h, struct
 * share, parent): what a share holds counts in each share up its chain,
 * each within its own limit. A root's share is a top. 8: a program such
 * as Home, then parts of parts; small, because every charge and every
 * refund walks the chain under Bedrock's lock on the cell-to-Bedrock path. */
#define SYS_SHARE_DEPTH_MAX 8

/* Memory object and display mappings. Bedrock chooses each address here and
 * returns it ready to use. It never reuses a window address in a cell. */
#define SYS_WINDOW_IPA  SYS_U64(0x8000000000)
#define SYS_WINDOW_SIZE SYS_U64(0x4000000000)

/* ---- Persistent spaces (docs/m2.md) ----------------------------------- */

/* A space is mapped, dirtied and committed in blocks of 2 MiB. */
#define SYS_BLOCK_SIZE SYS_U64(0x200000)

/* SPACE_OPEN with d != 0: booted init's Instance WRITE at a, label at b of
 * c bytes excluding NUL (1..SYS_BOOT_PATH_MAX-1), kind at d, e=f=0.
 * Returns the labelled root with READ, WRITE and DELEGATE. With RETIRE,
 * require an existing, unheld root and return only WRITE. Init can name
 * that handle in COMMIT's deletion list while it is the sole holder. */
/* PRIVATE_STORE selects an ownerless PRIVATE store in its own ID domain.
 * Only init can open one by label; a raw replicator cannot open it through
 * either an ID or an owner. */
/* TEMPORARY takes b=c=0. A fresh anonymous root, as for a temporary
 * fork, survives commits but ends on last close or recovery. */
#define SYS_SPACE_OPEN_TEMPORARY     16
#define SYS_SPACE_OPEN_PRIVATE_STORE 8
#define SYS_SPACE_OPEN_RETIRE        4
#define SYS_SPACE_OPEN_HEAP          1
#define SYS_SPACE_OPEN_DEFAULT_STORE 2

/* CELLS, f on page zero only. One empty CELLS event on the next
 * start, exit, pause or resume, for all cells or only display clients.
 * Consume before rearming. Ordinary reads leave the arm alone. */
#define SYS_INSPECT_ARM_CELLS   1
#define SYS_INSPECT_ARM_CLIENTS 2

/* SPACES, f on page zero only, raw replicator only. Arm one SPACES
 * event for a visible ID or generation change, or the last hold of a
 * Space whose WRITE map was refused for conflicting grants. Consume it
 * before another armed scan. Other pages leave the arm alone. */
#define SYS_INSPECT_ARM_SPACES 1

/* Raw replicator with Instance READ only. e,f are the public Space ID.
 * Compare a pending checked disk refusal and arm one coalesced SPACES
 * event for possible relief. 1 if already changed, 0 if armed, INVALID
 * without a refusal. Zero ID cancels the shared arm. No data written. */
#define SYS_INSPECT_ADMISSION 6

/* A space is an array of blocks with an id Bedrock assigns (docs/m2.md 1). The
 * SYNCED flag at SPACE_CREATE is reserved for sync. PRIVATE excludes a
 * space from general replication by id. The two flags are exclusive. An inspection says two more of
 * a space (SYS_INSPECT_SPACES), which SPACE_CREATE refuses: new, made by SPACE_CREATE and not yet
 * named by a COMMIT, and being deleted, found by no id and let go of once no capability names it
 * (docs/store_plan.md 13). */
#define SYS_SPACE_SYNCED    0x1
#define SYS_SPACE_NEW       0x2
#define SYS_SPACE_DELETING  0x4
#define SYS_SPACE_PRIVATE   0x10 /* exclude from general tree discovery and id-only open */
#define SYS_SPACE_DELETABLE 0x8  /* created by a cell with explicit retirement authority */
/* SPACE_MAP's e (docs/kvr.md 2): the blocks at their committed revision,
 * read-only whatever the handle's rights. The revision survives eviction
 * of the blocks. 0 maps the live blocks. SYS_EVENT_REVISION says when
 * the space commits a newer one. */
#define SYS_SPACE_MAP_SNAPSHOT 0x1
/* The largest space a cell may map at once: every window it has. */
#define SYS_SPACE_BLOCKS_MAX 2048
/* Per-cell block grants, shared by the fixed heap and the space slots. */
#define SYS_SPACE_WINDOWS 2048
/* Host memory for blocks, the least of it: 1 GiB in units of one block,
 * a cache of what cells touch (docs/project.md 10).
 * Bedrock sizes it at startup, half of what the machine holds then and never
 * less than this, and keeps that size for the run: a machine of
 * 2,048 MiB has this, one of 128 GiB caches 64 GiB of blocks
 * (bedrock/space.c, space_init). A block is loaded into a unit at the first
 * access through a live or snapshot window. A live write
 * can leave the pool after its grants are revoked and its bytes staged.
 * The edit belongs to the Space across eviction and writer exit.
 * Pending blocks including discards must fit one COMMIT per Space.
 * Naming more across Spaces returns SYS_E_FULL without publication.
 * Block 0 of every space is not in it: Bedrock holds it in a unit of
 * its own on the host's small pages, 512 of them whatever the machine,
 * which takes what the block holds and no more (bedrock/space.c), so that a
 * small object costs what it touches. */
#define SYS_BLOCK_POOL_LEAST SYS_U64(0x40000000)
/* Where a cell sees its heap: the midpoint of the 48-bit TTBR0 range, block i at the base plus
 * i blocks, in every cell and every run, so that a pointer into the heap
 * is just a pointer (docs/m2.md 1). The runtime maps it before cell_main. */
#define SYS_HEAP_VA SYS_U64(0x0000800000000000)
/* The largest heap in M2: 512 blocks, 1 GiB, the
 * least block pool. The terabyte above the base is reserved for a bigger
 * one. */
#define SYS_HEAP_BLOCKS_MAX 512
/* Where the runtime maps other spaces: SYS_SPACE_SLOTS slots of one block
 * from one TiB above the heap's base, chosen per mapping and per run, so
 * that nothing persistent may hold such an address. 4 GiB: every window
 * a cell has. */
#define SYS_SPACE_VA    SYS_U64(0x0000810000000000)
#define SYS_SPACE_SLOTS 2048
/* Where the runtime maps a body kept as many spaces side by side, the
 * extents of a store record (cell/space.c, cell_space_extents): a TiB of
 * addresses one TiB above the slots, of which a body takes a run as long
 * as it is. No window is behind an address until the cell touches it:
 * the runtime then opens that extent's space and maps its blocks, and
 * closes the extent it opened longest ago once it has
 * CELL_EXTENTS_OPEN_MAX open (cell/cell.h). So a body longer than every
 * window a cell has, or than the objects of its slot, is mapped whole,
 * and the windows and objects it takes do not grow with it. */
#define SYS_EXTENT_VA     SYS_U64(0x0000820000000000)
#define SYS_EXTENT_BLOCKS SYS_U64(0x80000)
/* Spaces in one COMMIT: a 512-byte list of handles in the cell's RAM. */
#define SYS_TX_SPACES_MAX 64
/* Bound retirement work per COMMIT. At ordinary exhaustion the smallest
 * volume has 511 pages above the floor. Sixteen unlinks can need 704. */
#define SYS_TX_DELETES_MAX 16
/* COMMIT's slot flag: the doorbell returns after the flush, so the
 * revisions are on the drive. Without it, after the writes; the flush
 * follows (docs/m2.md 3). */
#define SYS_COMMIT_SYNC 0x1
/* Retire only Spaces held solely by the submitted handle. */
#define SYS_COMMIT_UNHELD 0x2
/* CREATE, GROW, write PREPARE and COMMIT can distinguish a disk reservation refusal. */
#define SYS_REPORT_DISK_FULL 0x4

/* ---- Data stacks and the page pool ----------------------------------- */

/* Each stack gets 2 GiB followed by a 2 GiB guard. Bedrock maps ranges
 * backed by cell RAM. Linux faults in the pages as they are accessed.
 * An element as large as the whole stack cannot skip its guard. */
#define SYS_DATA_STACK_VA     SYS_U64(0x10000000000)
#define SYS_DATA_STACK_SIZE   SYS_U64(0x80000000)
#define SYS_DATA_STACK_STRIDE SYS_U64(0x100000000)
#define SYS_DATA_STACKS_MAX   64 /* lang/stacks.h STACKS_MAX */

/* The pool: every page of RAM from the end of .bss (rounded up) to RAM's
 * end, except the boot state's block (SYS_BOOT_BLOCK_IPA), handed out
 * by the stack fault handler and taken back by trim, and in runs that
 * are never given back for coroutine frames (cell/stack.c,
 * cell_pool_run); Bedrock commits a unit of it at the cell's first touch
 * (SYS_CELL_RAM_SIZE). The least the binary and .bss must leave for it
 * below that block (cell/cell.ld): 128 pages, what 64 stacks need for a
 * directory page and a data page each. Not more, since the binary's word
 * counts it: at twice this, the runtime's own .bss took every binary past
 * one block. A pool that runs past it asks Bedrock for its next unit at the
 * first touch. */
#define SYS_POOL_MIN SYS_U64(0x80000)

/* ---- Ring layout ------------------------------------------------------ */

/* The last 256 bytes of the ring hold the 64 data-stack offers. */
#define SYS_RING_HEADER_SIZE 64
#define SYS_SLOT_SIZE        64
#define SYS_RING_SLOT_COUNT  1019

/* stack_offer[k] is zero for no offer, or one plus the number of prefix
 * pages the cell keeps (one offers the whole stack). While the cell is
 * stopped Bedrock can revoke the suffix and tag that boundary before resume. */
#define SYS_STACK_EVICTED (1U << 31)

#define SYS_FAULT_SIZE 288

/* "CELLBOT3" and "RING" in little endian. The boot layout is the EL0 ABI. */
#define SYS_BOOT_MAGIC SYS_U64(0x33544F424C4C4543)
#define SYS_RING_MAGIC 0x474E4952

/* Protocol.
 *
 * Two queues share the ring header. The submission queue is the slots: head
 * and tail are slot positions in [0, SYS_RING_SLOT_COUNT), the pending slots
 * are [tail, head) modulo the slot count, so at most 1018 can be pending at
 * once; head is written only by the cell, tail only by Bedrock. The completion
 * queue is the SYS_CQ_ENTRIES pages at SYS_CQ_IPA: cq_head and cq_tail are
 * free-running counters, entry i lives at page i % SYS_CQ_ENTRIES, the
 * unread events are [cq_tail, cq_head), and cq_head - cq_tail never exceeds
 * SYS_CQ_ENTRIES; cq_head is written only by Bedrock, cq_tail only by the cell.
 *
 * An endpoint's queue is a mailbox (docs/mailbox.md): a message sent on
 * the peer endpoint lands in it, and goes to one cell holding RECV on the
 * endpoint, a taker, whose CQ has room. Holding the endpoint requests
 * nothing. Each delivery takes a MSG_RECV credit or a SYS_RECV_NOW slot.
 * One handle owns all credits per cell and endpoint.
 * Pulling through a different handle returns SYS_E_BUSY until they drain.
 * Leaving the table retires the handle's unused demand, including on loan.
 * The oldest message at an endpoint goes to a taker with room, the
 * one after the last served when several have; a message nobody can take
 * waits in the queue, SYS_CHANNEL_DEPTH slots. Messages arrive in FIFO order on each endpoint.
 * Delivery runs at send and at the cell's next doorbell after it frees
 * CQ entries by advancing cq_tail or adds credits.
 *
 * A send whose message a taker takes during the MSG_SEND, or which lands
 * in the buffer, the first depth slots of the queue, completes at once,
 * result 0. A full queue, lack of a pending slot or SYS_MSG_NOW without
 * immediate acceptance can refuse a send without queuing it. See
 * SYS_MSG_ROOM for SYS_E_AGAIN and SYS_E_FULL. Any other accepted send
 * is pending, result the message's seq, and the
 * sender gets SYS_EVENT_TAKEN with the seq when the message enters the
 * buffer, which for depth 0 is its take. A direction closes by the count
 * of its holders: when no capability with SEND on the sending endpoint
 * exists, what is queued is still delivered, then a MSG_RECV on an empty
 * queue is SYS_E_CLOSED and a cell with credits outstanding gets
 * SYS_EVENT_CLOSED; when no capability with RECV on the receiving endpoint
 * exists, MSG_SEND is SYS_E_CLOSED, the queue is discarded, and a sender
 * pending on a discarded message gets SYS_EVENT_CLOSED with its seq.
 *
 * The cell's own events come first: a COMMITTED event (docs/m2.md 3) when
 * the flush that made the cell's transactions durable is done, a later
 * flush before it is read replacing its generation; a FRAME event
 * (docs/m4.md 2) after it, when a present of the cell's is on screen, a
 * later frame before it is read replacing it; SPACES and REVISION events; the
 * READY and ENDED events of the cells whose Cell capabilities it holds
 * (docs/mailbox.md 6); INPUT events; then the cell's TAKEN and CLOSED
 * events in the order they arose; then messages, oldest first. WAIT
 * completes once the CQ is not empty, or once its head moves past the
 * caller's observation if given, with the number of unread events;
 * the cell reads them in place and releases each by advancing cq_tail,
 * oldest first. The unread entries are the cell's, which Bedrock does not
 * write: to release one behind the oldest, the cell moves those before
 * it one entry toward the newest, in their order, and then advances
 * cq_tail (cell/hcall.c, cell_event_remove).
 *
 * Bedrock may append while the cell runs (docs/m3.md 2): it writes the entries,
 * executes "dmb ish", then writes cq_head; the cell executes "dmb ishld"
 * after it reads cq_head and before it reads an entry, and "dmb ish"
 * before it advances cq_tail, so that an entry is complete when the
 * counter says so and released when the counter says so.
 *
 * The cell writes its slots, advances head, executes "dmb ish", rings
 * with its call to Bedrock (cell/task.h) and waits in it for Bedrock's reply. Bedrock drains every
 * pending slot before replying. The cell then reads the results from the slots it wrote. A fault
 * leaves those slots pending. The fault handler can map or unmap a stack range, OPEN a Space by its
 * id under an owner (a != 0, d = 0), MAP or GROW a Space, drop a Space capability and no other
 * (CAP_DROP), WRITE or PANIC through SYS_FAULT_SLOT_IPA with its own call (TASK_FAULT_CALL). The
 * first use of a retired stack uses that same slot to unmap its tail without flushing a batch. A
 * doorbell with nothing pending is a protocol error and terminates the cell.
 *
 * Every field of a submitted slot that the op does not define must be zero;
 * Bedrock returns SYS_E_INVALID otherwise. Slots outside [tail, head) are never
 * read by Bedrock.
 */

/* ---- Operations ------------------------------------------------------- */

/* Each slot's WRITE scratch space is duplicated in its cell and on its
 * service thread's 64 KiB stack during a drain. One page accommodates the
 * runtime's page-sized chunks and leaves room on that stack for the caller. */
#define SYS_WRITE_MAX SYS_PAGE_SIZE

#define SYS_OP_NOP   0 /* no args. result 0. The round-trip benchmark. */
#define SYS_OP_WRITE 1 /* a = IPA of bytes, b = length up to SYS_WRITE_MAX. */
                       /* Result = bytes written to Bedrock's stdout, or a negative */
                       /* error. A line goes out whole, at its newline. */
#define SYS_OP_EXIT  2 /* a = exit code. Does not return. */
#define SYS_OP_CLOCK 3 /* no args. result = host CLOCK_MONOTONIC in ns. */
#define SYS_OP_PANIC 4 /* a = IPA of a struct sys_fault. Bedrock prints the */
                       /* record and terminates the cell. Does not return. */

#define SYS_OP_MEM_CREATE 5 /* a = size, a multiple of SYS_PAGE_SIZE, at     */
                            /* most SYS_MEMORY_SIZE_MAX. result = a Memory   */
                            /* handle with READ, WRITE, DUPLICATE and        */
                            /* TRANSFER to a zeroed object. SYS_E_FULL with  */
                            /* no free slot, past its share of memory        */
                            /* (SYS_MEMORY_SIZE_MAX), or with less memory    */
                            /* left in the machine than the object and its   */
                            /* entry (docs/m6.md 5, "How many cells").       */
/* Copy between a Memory capability and cell RAM without consuming a window.
 * a = handle, b = byte offset in the object, c = cell buffer IPA, d = bytes,
 * e = SYS_RIGHT_READ (object to RAM) or SYS_RIGHT_WRITE, f = 0.
 * Bound one copy under the Bedrock lock to a filesystem transfer chunk. */
#define SYS_OP_MEM_COPY  39
#define SYS_MEM_COPY_MAX 65536
#define SYS_MAP_FROZEN   1 /* MEM_MAP c: require every writable capability to have been released */
#define SYS_OP_MEM_MAP   6 /* a = Memory handle, b = IPA of a struct        */
                           /* sys_mem_info that Bedrock fills. result = IPA of   */
                           /* the window the object is now visible at, with */
                           /* the handle's rights. Mapping a handle again   */
                           /* returns the same IPA. With b = 0, return the  */
                           /* object's byte size without mapping it.        */
#define SYS_OP_CHANNEL_CREATE 7 /* a = IPA of a uint64_t, b = the depth, 0 to */
                                /* SYS_CHANNEL_DEPTH, c = endpoint 0's rights,*/
                                /* d = endpoint 1's, each a nonzero subset of */
                                /* SEND, RECV and optional delegation rights. */
                                /* Returns endpoint 0 and writes 1 at a.     */
#define SYS_OP_MSG_SEND 8       /* a = endpoint handle (SEND), b = payload   */
                                /* IPA, c = payload size (0..SYS_MSG_MAX),   */
                                /* d = IPA of sys_attachment[e] or 0, e  */
                                /* = their count, 0..SYS_MSG_CAPS; flags =   */
                                /* NOW, ROOM, both, neither or ROOM | OFFER.  */
                                /* The payload is copied                     */
                                /* at once. Each attachment requires TRANSFER*/
                                /* and revokes the sender's mappings. The    */
                                /* receiver takes its delivered rights; the  */
                                /* message queues at the peer endpoint. The  */
                                /* handles must be distinct, valid, and      */
                                /* neither a nor its peer, where the message */
                                /* lands. result = 0 when the send completed at*/
                                /* once, the message's seq when it is pending*/
                                /* (docs/mailbox.md 3), or SYS_E_FULL (also  */
                                /* for a share with no room for the Space    */
                                /* attachments, SYS_MEMORY_SIZE_MAX),        */
                                /* SYS_E_AGAIN with SYS_MSG_ROOM,            */
                                /* SYS_E_CLOSED, SYS_E_RIGHTS, SYS_E_BOUNDS. */
#define SYS_OP_WAIT 9           /* a = a deadline, a reading of SYS_OP_CLOCK, */
                                /* or 0 for none. b = 0 to wait for an unread */
                                /* event, or the observed uint32_t cq_head   */
                                /* plus 1 as a uint64_t to wait for arrivals */
                                /* since that observation. result = unread   */
                                /* events in the CQ. A cell waiting stops    */
                                /* with its submission tail                  */
                                /* at this slot, and when Bedrock appends an      */
                                /* event it sets the result, serves the      */
                                /* slots after this one and resumes the      */
                                /* cell. 0 when the clock reaches the        */
                                /* deadline with no qualifying event, at once */
                                /* for a deadline already reached: a cell's  */
                                /* timer, which its runtime shares out among */
                                /* its program's (docs/m3.md 2).             */
                                /* SYS_E_FULL when waiting for arrivals and  */
                                /* the unchanged CQ has no room.             */
                                /* SYS_E_INVALID, at once, when a MSG_RECV   */
                                /* of the same doorbell was refused with     */
                                /* other than SYS_E_CLOSED and there is no   */
                                /* qualifying event: a pushed pull's refusal */
                                /* (docs/mailbox.md 4). 0, at once, when the */
                                /* latest MSG_SEND before it in the same     */
                                /* doorbell was refused and no event qualifies: */
                                /* nothing was sent, so the cell does not    */
                                /* wait for its answer (docs/mailbox.md 3).  */
                                /* The same doorbell, in both: the slots     */
                                /* pending at one store to it, whatever the  */
                                /* cell did between pushing them.            */
#define SYS_OP_CAP_DROP 10      /* a = handle. result = 0; the slot's        */
                                /* generation is retired and the handle is   */
                                /* refused from now on, until the table goes */
                                /* round (SYS_HANDLE). Every mapping made    */
                                /* from it is removed: an access to it after */
                                /* that is a fault that ends the cell. An    */
                                /* object no capability names any more is    */
                                /* freed, its slot's share charged no longer. */
#define SYS_OP_SPACE_CREATE 11  /* a = blocks, 1..SYS_SPACE_BLOCKS_MAX; b =   */
                                /* SYNCED, PRIVATE or 0; c = IPA of a        */
                                /* uint64_t id[2] that Bedrock fills; d = a handle */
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
                                /* without WRITE; SYS_E_FULL with no room in */
                                /* the cell's share (SYS_MEMORY_SIZE_MAX).   */
#define SYS_OP_SPACE_OPEN 12    /* a = a handle of the owner, a space; b = id */
                                /* low, c = id high. result = a handle with  */
                                /* the owner handle's rights, or             */
                                /* SYS_E_INVALID when no space has that id   */
                                /* and when its owner is another, one answer */
                                /* for both, so that an id tells nothing.    */
                                /* New named tables and program spaces have  */
                                /* owners. Label-derived roots and the boot  */
                                /* space have none. Private ids refuse a=0.  */
                                /* a = 0 is the replicator's alone,           */
                                /* by id, READ and WRITE, the boot space     */
                                /* READ, since it watches every space        */
                                /* (docs/kvr.md 2); SYS_E_INVALID for anyone */
                                /* else. SYS_E_FULL with no room in the      */
                                /* cell's share for the handle, which it     */
                                /* pays for (SYS_MEMORY_SIZE_MAX).           */
#define SYS_OP_SPACE_MAP 13     /* a = handle, b = first block, c = count,   */
                                /* d = IPA of a struct sys_space_info that   */
                                /* Bedrock fills, e = SYS_SPACE_MAP_SNAPSHOT or 0; */
                                /* f = requested aligned VA in the heap, the */
                                /* space slots or the extent range           */
                                /* (SYS_EXTENT_VA). On success, result = f:  */
                                /* count consecutive blocks with the handle's */
                                /* rights, or read-only at the committed     */
                                /* revision with SNAPSHOT (docs/kvr.md 2);   */
                                /* SYS_E_INVALID when the handle already     */
                                /* maps one of the blocks or the range is    */
                                /* outside the space; SYS_E_BOUNDS when d is */
                                /* not in RAM; SYS_E_FULL when the cell has  */
                                /* no run of count free windows. A snapshot  */
                                /* verifies and pins each committed leaf,    */
                                /* returning SYS_E_FULL for lack of pin      */
                                /* storage or SYS_E_IO on a failed read.     */
                                /* Either view can fault on first access or  */
                                /* after eviction. The cell ends on a fault  */
                                /* if there is no frame or verification      */
                                /* fails.                                    */
#define SYS_OP_SPACE_GROW 14    /* a = handle (WRITE), b = blocks to add, at */
                                /* least 1. result = the new block count, or */
                                /* SYS_E_FULL past SYS_SPACE_BLOCKS_MAX or   */
                                /* without room in the store for the nodes a */
                                /* taller tree needs.                        */
/* SPACE_DISCARD: WRITE handle a; b/c point to/count sorted disjoint block
 * ranges in cell RAM. Atomically replace their live bytes with zeros. A
 * snapshot keeps its committed bytes. A later COMMIT naming the space
 * publishes the zeros with its writes. A discard needs no data frame.
 * Returns 0, SYS_E_INVALID for bad
 * arguments, ranges or a deleting space, SYS_E_BOUNDS for an invalid RAM
 * range, SYS_E_RIGHTS for the replicator or without WRITE, SYS_E_FULL if
 * the space would exceed its transaction bound or cannot reserve the
 * replacement paths and record update, or SYS_E_IO for an unreadable
 * leaf. A refusal preserves every working block. */
#define SYS_OP_SPACE_DISCARD 36
/* At most this many disjoint runs are needed to name alternating blocks. */
#define SYS_DISCARD_RANGES_MAX (SYS_SPACE_BLOCKS_MAX / 2)

/* COMMIT: a/b are the IPA/count of WRITE handles to publish (at most
 * SYS_TX_SPACES_MAX), c/d those to retire (at most SYS_TX_DELETES_MAX).
 * At least one list is nonempty. SYNC waits for durability. UNHELD requires a retirement and
 * returns SYS_E_BUSY if another capability names any Space to retire.
 * Each retirement names a distinct space outside the publish list with
 * SYS_SPACE_DELETABLE, or init's exclusive SYS_SPACE_OPEN_RETIRE grant.
 * Success consumes those handles. Other handles keep their
 * mappings but the retired id no longer opens. Births, dirty blocks and
 * retirements publish in one generation. New owners must exist by then.
 * SYS_E_INVALID for a bad handle, owner or list, SYS_E_RIGHTS without
 * WRITE, SYS_E_BOUNDS for a list outside RAM, SYS_E_FULL for insufficient
 * room, SYS_E_IO if a private leaf fails verification.
 * Refusal publishes nothing. SYNC waits for durability, otherwise
 * COMMITTED announces it at or past the returned generation. */
#define SYS_OP_COMMIT       15
#define SYS_OP_DISPLAY_INFO 16     /* a = Display handle, b = IPA of a struct    */
                                   /* sys_display_info that Bedrock fills. result = 0 */
#define SYS_OP_DISPLAY_MAP 17      /* a = Display handle (WRITE), b = buffer, 0  */
                                   /* or 1, c = IPA of a struct sys_mem_info     */
                                   /* that Bedrock fills. result = IPA of the buffer  */
                                   /* in the Memory window region, writable; the */
                                   /* same IPA again for a buffer already mapped.*/
#define SYS_OP_DISPLAY_PRESENT 18  /* a = Display handle (WRITE), b = buffer,  */
                                   /* 0 or 1. result = the number of the frame   */
                                   /* the buffer becomes, at the next vblank;    */
                                   /* SYS_E_FULL while the previous present is   */
                                   /* not on screen yet. SYS_EVENT_FRAME comes   */
                                   /* when it is (docs/m4.md 2).                 */
#define SYS_OP_INSTANCE_HALT 19    /* a = Instance handle (WRITE), b = 0 or      */
                                   /* SYS_HALT_RESTART. The run ends as when     */
                                   /* every cell has exited: the reports, a due  */
                                   /* flush, the power off (docs/m6.md 2); with  */
                                   /* RESTART, Bedrock executes itself with no binary */
                                   /* instead and boots the boot space           */
                                   /* (docs/store.md, "The boot space"). Does    */
                                   /* not return.                                */
#define SYS_HALT_RESTART   1       /* INSTANCE_HALT's b: restart, do not power off */
#define SYS_OP_INPUT_WRITE 20      /* a = Input handle (WRITE), b = IPA of struct */
                                   /* sys_input records with time_ns 0, c = their */
                                   /* count, 1..SYS_INPUT_WRITE_MAX. Each is what */
                                   /* a device would have said (docs/m6.md 4):   */
                                   /* Bedrock stamps the time, a move sets the pointer*/
                                   /* and the rest carry it, and the holder gets */
                                   /* them in order, a button with               */
                                   /* SYS_BUTTON_WRITTEN. result = c; a record with a */
                                   /* bad kind, code, value, pointer or time     */
                                   /* refuses them all with SYS_E_INVALID.       */
#define SYS_OP_CELL_STOP 22        /* a = Instance handle (WRITE), b = a cell's   */
                                   /* index, c = the incarnation the cell there  */
                                   /* must be, as the inspector said it, or 0    */
                                   /* for whichever runs there. The cell ends as */
                                   /* if it had exited with SYS_EXIT_STOPPED;    */
                                   /* SYS_E_INVALID for a slot not running or    */
                                   /* init's (first=), or one whose cell is not  */
                                   /* of incarnation c: it ended, and another    */
                                   /* may have started there since. result = 0.  */
#define SYS_OP_INSTANCE_INSPECT 23 /* a = Instance handle (READ), b = IPA of a   */
                                   /* buffer, c = its bytes, d = SYS_INSPECT_*,  */
                                   /* e = for CELLS and SPACES the index to      */
                                   /* start from, for CAPS the cell's index, for */
                                   /* DISPLAY a rectangle, for LOG a cell. For   */
                                   /* CAPS, f is the first slot. For LOG, f is   */
                                   /* the exact incarnation. CELLS and SPACES    */
                                   /* may arm on page zero. For ADMISSION,       */
                                   /* e,f hold the Space ID. Else f = 0. As many */
                                   /* whole records as fit, in the order of their*/
                                   /* indices (docs/m6.md 6). result = their     */
                                   /* count, for CELLS, CAPS and SPACES 0 when   */
                                   /* there is none from where the page starts,  */
                                   /* which ends a listing; SYS_E_INVALID when   */
                                   /* the buffer holds none or e names no cell's */
                                   /* table.                                     */
#define SYS_INSPECT_CELLS 1        /* a struct sys_inspect_cell per slot in use   */
                                   /* with an index of e or above: the next page  */
                                   /* starts at the last record's index + 1       */
#define SYS_INSPECT_CAPS 2         /* a struct sys_inspect_cap per capability     */
                                   /* in a slot of f or above: the next page      */
                                   /* starts at the last record's slot + 1        */
#define SYS_INSPECT_SPACES 3       /* a struct sys_inspect_space per space with   */
                                   /* an index of e or above, 512 at the most, a  */
                                   /* record given back passed: the next page     */
                                   /* starts at the last record's index + 1       */
#define SYS_INSPECT_DISPLAY 4      /* the frame presented last, as the Display's  */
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
#define SYS_INSPECT_LOG 5          /* sys_log_header and stdout chunks below     */
#define SYS_OP_TIME     24         /* a = 0, or the IPA of a struct sys_zone that  */
                                   /* Bedrock fills with the time zone in force then.   */
                                   /* result = the wall clock in ns since          */
                                   /* 1970-01-01 UTC (docs/time.md): the kernel's  */
                                   /* CLOCK_REALTIME, which a time source keeps    */
                                   /* right and may step, back as well as forward. */
#define SYS_OP_MSG_RECV 25         /* a = endpoint handle (RECV), b = credits to   */
                                   /* add, 1..SYS_CQ_ENTRIES; flags =              */
                                   /* SYS_RECV_CANCEL retires unused credits;     */
                                   /* SYS_RECV_IDENTIFY with b = 0 preserves them  */
                                   /* and identifies the receiver as above;       */
                                   /* SYS_RECV_NOW polls for up to b now, result  */
                                   /* the number posted. With none: SYS_E_CLOSED */
                                   /* if drained and closed, SYS_E_BUSY if other */
                                   /* handle's credit remains, otherwise 0.      */
                                   /* SYS_RECV_IF_SENT skips pending sends and    */
                                   /* refused sends. See flag above. Result =     */
                                   /* the credits outstanding once what they let   */
                                   /* in is on the CQ; SYS_E_CLOSED when no SEND on */
                                   /* the peer exists and the queue is empty, the  */
                                   /* credits then one SYS_EVENT_CLOSED on the CQ, */
                                   /* so that a pull pushed with a WAIT ends it;   */
                                   /* SYS_E_INVALID when they would exceed         */
                                   /* SYS_CQ_ENTRIES.                              */
#define SYS_OP_CAP_CLONE 26        /* a = handle with DUPLICATE, b = granted rights. */
                                   /* A nonzero subset of the handle's rights that */
                                   /* its object kind permits for duplication.     */
                                   /* Space READ may instead grant SNAPSHOT alone  */
                                   /* plus any held delegation rights.             */
                                   /* Returns a new handle with those rights and   */
                                   /* no mapping. SYS_E_RIGHTS for denied rights,  */
                                   /* SYS_E_FULL if the table cannot grow and has */
                                   /* no free slot (SYS_CAP_SLOTS, docs/mailbox.md */
                                   /* 5), or for a Space if the share has no room  */
                                   /* for the clone (SYS_MEMORY_SIZE_MAX).         */
#define SYS_OP_CELL_FORK 27        /* a = the entry index, b = payload IPA, c =    */
                                   /* its size, d = IPA of sys_attachment[e]       */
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
                                   /* table or its starter's descendant key, and   */
                                   /* the word (docs/mailbox.md 6). flags select   */
                                   /* its namespace slots, exactly its external    */
                                   /* reads, with no external writes. A binding    */
                                   /* requires a word.                             */
                                   /* Its first event is the message. result = a  */
                                   /* Cell handle with WRITE and TRANSFER; its drop ends the      */
                                   /* cell; SYS_E_FULL with no free slot, object   */
                                   /* or handle slot, or a host that refuses the   */
                                   /* cell a thread, its RAM or a VM, the handles  */
                                   /* left in this table. MSG_SEND's argument      */
                                   /* errors apply. SYS_E_INVALID for a bad word,  */
                                   /* a word from an unnamed worker, a name past   */
                                   /* SYS_BOOT_PATH_MAX, or a heap and store that  */
                                   /* resolve to one Space. SYS_E_BOUNDS for a     */
                                   /* word outside RAM. SYS_E_BUSY if a live named */
                                   /* cell holds the table, or a named one-writer  */
                                   /* child's table has a WRITE grant in a cell or */
                                   /* queue (except a replicator watch). A writable */
                                   /* replicator window on either space also gives */
                                   /* SYS_E_BUSY (docs/kvr.md 2). The holder of    */
                                   /* the Cell capability, wherever it moves, gets */
                                   /* SYS_EVENT_READY when the cell rings          */
                                   /* CELL_READY and SYS_EVENT_ENDED when it ends. */
#define SYS_OP_CELL_READY 28       /* a .. f = 0: the cell's start is done and its */
                                   /* program's entry runs next; the runtime rings */
                                   /* it alone, so that it reaches Bedrock before the   */
                                   /* program runs (docs/mailbox.md 6). The holder */
                                   /* of its Cell capability gets                  */
                                   /* SYS_EVENT_READY, and its EXITED does not     */
                                   /* carry SYS_BOOT_EXITED_START. result = 0;     */
                                   /* SYS_E_INVALID for a nonzero argument or      */
                                   /* flag, or the second time.                    */
#define SYS_OP_CELL_PAUSE 29       /* a = a Cell handle, or the Instance handle,   */
                                   /* b = with the Instance the cell's index, else */
                                   /* 0; c = SYS_PAUSE or SYS_RESUME; d = with the */
                                   /* Instance the incarnation the cell must be,   */
                                   /* or 0 for whichever runs there, as CELL_STOP's*/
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
                                   /* being stopped or ended, init's cell (first=) */
                                   /* and the caller's own.                        */
/* STACK_UNMAP revokes a page-aligned range wholly within one usable
 * stack, a = VA and b = bytes. Stack growth uses a fault event and leaves
 * the ring pending. SPACE_UNMAP releases the windows of space handle a,
 * preserving the handle. Both return 0 on success. */
#define SYS_OP_STACK_UNMAP 30
#define SYS_OP_SPACE_UNMAP 31
/* a = page-aligned stack VA, b = backing RAM address, c = requested pages.
 * Returns the number granted at the start of the range, or a negative error.
 * The whole request must fit before the guard. The grant can end early at a
 * backing unit boundary or when only part of it fits the available quota. */
#define SYS_OP_STACK_MAP      32
#define SYS_STACK_GRANT_PAGES 256 /* at most 1 MiB at a time */
/* a = Clipboard, b = writable uint64_t in cell RAM. Open one session,
 * returning its SEND handle and writing its RECV handle at b. Each handle
 * inherits only the Clipboard's delegation rights. */
#define SYS_OP_CLIPBOARD_OPEN 34
/* A new cell of another program. a = IPA of a struct sys_cell_spawn in
 * RAM, which Bedrock reads once and writes its two out fields to, b =
 * sizeof(struct sys_cell_spawn), e = f = 0. Only init starting a root from
 * Memory may set c = READ handle to a frozen runtime artifact,
 * d = artifact bytes. Both zero selects the boot runtime. No transfer.
 * CHECK validates the same artifact without retaining it. The struct's instance says
 * what the cell is under.
 * 0, a child, under the caller: main of the supplied Program or, without
 * one, key.code in the caller's reachable selection (the boot catalog for
 * unselected callers). Both require the trailer's boot type to match
 * key.boot. A named child uses the caller's name,
 * "." and a word, on a heap of its own, a table or the default store, the
 * caller's share of memory and the lowest free slot. Heap and store
 * admission follows CELL_FORK, including the named writer check.
 * The Instance with WRITE, a root, under the instance: a Memory handle
 * with size and optional assets (zero key), or a Program with key.boot
 * matching its trailer and key.code, size, assets and boot all zero.
 * The latter supplies its own binary and bindings. The root is named
 * whole, in its slot or the lowest free one whose
 * share is free for it (SYS_CELL_ANY), on a share of its own, with the heap and store
 * moved into its table and its boot info (docs/m6.md 5).
 * Both starts borrow a supplied Program with READ. It cannot double as
 * an argument attachment. The caller keeps it on success and refusal.
 * The new cell acquires its own entry on admission.
 * For either start, a nonzero payload supplies the first message with
 * endpoint zero, including for a zero-length value. The payload and up
 * to SYS_MSG_CAPS moved attachments use the Channel representation.
 * A Memory root may use a native boot endpoint instead of a payload. Its
 * sync endpoint is independent and must be distinct. No loans on entry.
 * The result is a Cell handle with WRITE and TRANSFER, as
 * CELL_FORK's: its drop ends the cell, and its holder gets
 * SYS_EVENT_READY and SYS_EVENT_ENDED. The Cell object is charged to the
 * share the cell is: the caller's for a child, its own slot's for a root.
 * A refusal moves no handle, takes no slot, makes nothing of the cell and
 * writes nothing to the struct. SYS_E_RIGHTS for a root's field without
 * the Instance, an Instance without WRITE, or a handle without the rights
 * its field names. SYS_E_FULL with no free slot or handle slot, no room
 * for the Cell object or the spaces, or a host that refuses the cell a
 * thread, its RAM or a task. SYS_E_BUSY when the replicator writes the
 * heap or store, a live named cell holds the child's table, or for
 * SYS_BINARY_ONE_WRITER a store WRITE remains in a table or a message
 * after discounting the incoming grant and the replicator's; Bedrock reports
 * the reason. SYS_E_INVALID for any other argument: a size that is not
 * the struct's, a field of the other kind that is not 0, a program not in
 * the selection or of another boot type, bad handles, names or flags, an
 * occupied slot, a binary that does not fit or declares an unknown flag,
 * a RAM share outside its block or size limits, or REPLICATOR while a
 * replicator lives. SYS_E_BOUNDS for a struct or names outside RAM.
 * SYS_E_NO_PROGRAM only on a bare miss from an unselected caller, before
 * reading or consuming attachments. PROGRAM_RESOLVE asks for that program. */
#define SYS_OP_CELL_SPAWN 35
#define SYS_PROGRAM_MAGIC "GRNPRG4" /* version of the G binary interface trailer */
/* Cryptographic entropy for any cell. a = output IPA, b = 1..SYS_RANDOM_MAX
 * bytes, c..f = 0. Returns 0 after filling every byte. */
#define SYS_OP_RANDOM  33
#define SYS_RANDOM_MAX 256 /* Linux getrandom(2) guarantees a small read once seeded. */

/* Prepare the mapped window at the block-aligned VA in a, c..f = 0.
 * With b = 0 admit a write and keep its disk reservation through eviction
 * until commit, discard or last live close. SYS_REPORT_DISK_FULL selects
 * DISK_FULL for disk refusal. With b = READ and flags = 0, load it for
 * a read, also from the fault slot. Both can return FULL or IO. */
#define SYS_OP_SPACE_PREPARE 37

/* Instance WRITE, b = boot catalog index. With c = 0, d receives the binary length
 * and the return value is a READ handle to its immutable image. With c = a
 * blob Memory as CELL_SPAWN's assets takes one and d = 0, bind it once for named
 * spawns. A frozen Memory's single allocation, and one object for each
 * object bound to it (ASSETS_BIND), are charged to the catalog owner for
 * the boot.
 * A negative c in SYS_E_CLOSED..SYS_E_INVALID and zero d records the error
 * CELL_SPAWN returns for this entry until a successful bind. */
#define SYS_OP_PROGRAM_ASSETS 38
/* RESOLVE(a=key IPA, b=SYS_OBJ_PROGRAM, c..f=0) requires the caller to
 * accept a Program. Return zero for a resident matching target, otherwise
 * a private reply endpoint for an unselected caller. A successful reply
 * carries status zero and one Program. A refusal carries only a negative status. */
#define SYS_OP_PROGRAM_RESOLVE 40
/* A blob table's objects (cell/assets.h): what a program's blob constants
 * are read from when they are not all in the image's catalog.
 * ASSETS_BIND(a = Instance WRITE, b = the Memory of a blob table being
 * written, WRITE and its only capability, c = IPA of d handles, 1 to
 * SYS_ASSET_OBJECTS_MAX of them, each a Space or the image's catalog with
 * READ, init's sole frozen unbound Memory with READ and DELEGATE charged
 * to init, or a buffered pager endpoint with SEND charged to the binder; e = f = 0) binds the
 * objects to the Memory after those bound to it already, in that order: 0, and Bedrock holds each
 * for as long as the Memory lives, so that a binder can drop each handle as it binds it and hold
 * one at a time. The handles stay the caller's. Once the Memory is frozen, as CELL_SPAWN takes it,
 * its objects are fixed, and the share that takes it pays one object for each (SYS_CAP_SLOTS);
 * until then none does, and Bedrock lends the room for SYS_ASSET_OBJECTS_MAX of them across the
 * tables being written. SYS_E_INVALID for an unsupported object, a zero-depth pager, a list outside
 * RAM or one that would pass SYS_ASSET_OBJECTS_MAX objects, SYS_E_RIGHTS for a Memory without
 * WRITE, with another capability or Bedrock's own, or a handle without READ, SYS_E_FULL at
 * SYS_ASSET_TABLES_MAX bound tables or past the room Bedrock lends. ASSET_OPEN(a = a blob table's
 * Memory, READ, b = which object, c .. f = 0) = a handle with READ alone to that object, the
 * caller's from here on; SYS_E_INVALID for a Memory with no such object, SYS_E_RIGHTS for a handle
 * without READ or a pager endpoint, SYS_E_FULL with no room for a capability. A cell opens what its
 * start needs of boot->assets, each once. */
#define SYS_OP_ASSETS_BIND 42
#define SYS_OP_ASSET_OPEN  43
/* Fault slot only. a indexes a bound SEND endpoint scoped to one asset,
 * b is its block-aligned byte offset. Bedrock sends a sys_asset_page with a
 * fresh reply capability and parks this cell for at most 30 seconds.
 * Result: a read-only Space, a Bedrock error, or -(256 + filesystem status).
 * The reply never enters the interrupted program's completion queue. */
#define SYS_OP_ASSET_PAGE     44
#define SYS_ASSET_PAGE_STATUS 256
/* Encoded std.fs.Status. A missing or offline first chunk leaves an optional
 * installed range empty. A failure on an already-bound range ends the cell. */
#define SYS_ASSET_PAGE_MISSING     (-SYS_ASSET_PAGE_STATUS - 1)
#define SYS_ASSET_PAGE_OFFLINE     (-SYS_ASSET_PAGE_STATUS - 8)
#define SYS_ASSET_PAGE_UNAVAILABLE (-SYS_ASSET_PAGE_STATUS - 10)
#define SYS_ASSET_PAGE_FULL        (-SYS_ASSET_PAGE_STATUS - 4)
#define SYS_ASSET_PAGE_DAMAGED     (-SYS_ASSET_PAGE_STATUS - 7)
#define SYS_ASSET_PAGE_WAIT_NS     SYS_U64(30000000000)
#define SYS_PROGRAM_SIZE_MAX       SYS_U64(0x400000) /* 4 MiB including trailer */
#define SYS_BOOT_PROGRAM_REQUEST   25 /* path: sys_program_key; one SEND-only reply */
#define SYS_BOOT_PROGRAMS_MAX      8
#define SYS_BOOT_PROGRAM_SHIFT     8 /* WORDS flags, one bit per catalog image needing slots */
/* INPUT_CARET(a = Input READ, b = IPA of sys_input_caret, c..f = 0):
 * the current holder reports its focused field and normalized caret only.
 * A machine without a native input method accepts the report locally. */
#define SYS_OP_INPUT_CARET 45

/* MSG_WITHDRAW(a = positive sequence from MSG_SEND with SYS_MSG_OFFER,
 * b..f = 0). One if withdrawn, with no completion owed. Zero if this
 * incarnation has no such pending offer. An earlier TAKEN or CLOSED
 * still determines the outcome, even after the writer has moved.
 * Next operation after INPUT_CARET. */
#define SYS_OP_MSG_WITHDRAW 46

/* CELL_TAKE(a = Cell with WRITE, c..f = 0). Take the end once, even
 * after ENDED was posted to a previous holder. With b = 0 return code
 * minus SYS_EXIT_FAULTED so all outcomes are nonnegative. With b =
 * SYS_CELL_GROUP require a group root and take the same result with
 * its abnormal descendant count in bits 32..47. Faults and positive
 * exits count once each. The reserved maximum means an incomplete count.
 * SYS_E_AGAIN until completion (wait for ENDED), SYS_E_CLOSED after
 * either take. */
#define SYS_OP_CELL_TAKE   47
#define SYS_GROUP_OVERFLOW 65535u

/* Managed preparation, init Instance WRITE only. IMAGE takes a = Instance,
 * b = IPA of sys_image_id, c = READ handle to frozen Memory, d = byte length,
 * e = asset handle as for PUBLISH, f = 1 for non-startable content (code
 * equals binary, no assets), 0 for a G program linked against Bedrock's
 * own runtime. Another program supplies the runtime artifact its header
 * names: f = READ handle to its frozen Memory, d's high half its bytes.
 * The Image holds it for every start of that program. c..e
 * zero with f = 0 or 1 probes for a live binding, returning zero on a
 * miss. Success gives an Image handle.
 * SELECT takes a = Instance, b = IPA of c sys_program_rows, d = IPA of
 * the root sys_program_key, e = f = 0. Row zero is the entry. Each bit
 * names one direct target, including a possible self reference. Return
 * a Program with READ and TRANSFER. An ordinary Channel can carry it
 * with both rights or attenuate it to READ. No DUPLICATE. Neither
 * call consumes input handles. Drop the temporary Images after SELECT. */
#define SYS_OP_PROGRAM_IMAGE    48
#define SYS_IMAGE_CONTENT       1
#define SYS_IMAGE_RUNTIME_SHIFT 32
#define SYS_OP_PROGRAM_SELECT   49
#define SYS_SELECTION_MAX       64 /* one bit per entry in a direct dependency mask */

#define SYS_PAUSE  1 /* CELL_PAUSE's c */
#define SYS_RESUME 2

/* Pausing a cell (SYS_OP_CELL_PAUSE). Who may: whoever may end the cell,
 * by the same handles and rights: the holder of its Cell capability, a
 * spawned cell's, and the Instance's holder of WRITE, by index, as with
 * CELL_STOP; init's cell is refused as its stop is. A cell does not pause
 * itself: nothing it holds would resume it, and a pause it asked for in
 * a doorbell would leave the rest of that doorbell served for a cell that
 * runs no instruction.
 *
 * Bedrock can stop a running cell with SIGSTOP even in a loop that makes
 * no calls. A pause requests the stop; it does not promise the target
 * is already at rest. A caller that would inspect shared Memory must
 * wait for separate confirmation before assuming the cell is at rest;
 * no caller reads a paused cell's state today, the home and the agent
 * port pause a cell to stop its work, and an acknowledgement, an event
 * on the Cell capability or a state the inspector tells apart, is to
 * come with the first caller that does. A doorbell the cell rang before
 * the pause is served. A cell in WAIT stays in it: an event for it lands
 * on its completion queue and does not make it runnable until it is
 * resumed, and neither does its WAIT's deadline, which is then reached
 * at the resume if the clock passed it meanwhile.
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
 * which every other live cell waits for ever is a deadlock, which Bedrock
 * reports as such, the paused cells named "paused". The inspector's state
 * of a paused cell is SYS_CELL_STATE_PAUSED, whether it was running or in
 * WAIT. */

/* ---- The display (docs/m4.md 2) ---------------------------------------- */

/* The one pixel format of a frame buffer, in struct sys_display_info: 4
 * bytes per pixel, in memory B, G, R and a byte nothing reads. */
#define SYS_DISPLAY_XRGB8888 1
/* Each boot message (docs/source.md 8) is a struct sys_boot_message, but
 * for INSTALLATION, which only a verified init gets.
 * Bedrock tags each capability it sends to the first cell in its
 * std.instance.Boot slot. Only INSTANCE can carry two, the Instance
 * followed by the UDP port. All other messages from Bedrock carry at
 * most one. The first cell (first=<cell> or the root's init) receives
 * these on its boot endpoint: DISPLAY, INPUT twice,
 * INSTANCE, AGENT when the line has gateway= (a root's init: when the agent
 * port is open), PEER when it has peer= or replicator= (a root's init:
 * when the peer port is open), GPU_RING and GPU when it has gpu= (a
 * root's init: with an open GPU port and either gpu= or a G root), WORDS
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
 * A CLIENT sent to the gateway carries the Home link. Its cell is the
 * Home index assigned by init, or UINT32_MAX for a root-supplied Home.
 * The latter gets inspection and Source access without management.
 * GONE: that cell exited. */
#define SYS_BOOT_DISPLAY 1
#define SYS_BOOT_CLIENT  2
#define SYS_BOOT_GONE    3
/* The binary path in a CLIENT, EXITED or BINARY message, a test
 * run's words in WORDS, a root's name and a child's (CELL_SPAWN), with
 * its NUL: Bedrock refuses a longer one. */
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
 * whether it ended in its start, before it rang CELL_READY (SYS_OP_CELL_READY),
 * as a CELL_SPAWN whose binary is refused at its start does; init hears
 * every other cell's from Bedrock while its boot reader is open. */
#define SYS_BOOT_EXITED 5
/* To the gateway (docs/m6.md 3): AGENT, its end of the Channel whose peer
 * is the agent port, with SEND and RECV. AGENT without a capability
 * starts the gateway offline. INSTANCE carries the Instance with READ.
 * Init gets the Instance with READ and WRITE. In a quic= boot its second
 * capability is the network Channel, kept beside INSTANCE so every boot
 * message still fits the queue before init runs. */
#define SYS_BOOT_AGENT    6
#define SYS_BOOT_INSTANCE 7
/* TREE, to the compositor with READ and WRITE and to the gateway with
 * READ: the Memory object of SYS_TREE_SIZE the compositor writes its
 * scene into after every composite and the inspector reads (docs/m6.md
 * 6). After the records, on a window's WebGPU
 * surface, the desktop's picture, which the compositor takes when the
 * scene comes to rest (std.scene.host.Picture). */
#define SYS_BOOT_TREE 8
#define SYS_TREE_SIZE                                                                             \
    SYS_U64(0x2400000) /* 36 MiB: 4 for the tree, then a 2560 by 1600 RGBA16Float picture and its \
                          header */
/* PEER, to the replicator (docs/kvr.md 3), with its index as the cell:
 * its end of the Channel whose peer is the peer port, SEND and RECV; its
 * INSTANCE message carries the Instance with READ. */
#define SYS_BOOT_PEER 9
/* OWNER, from the starter to the raw replicator (docs/kvr.md 5).
 * recv holds a SNAPSHOT of the actual default store, gpu_send the
 * SEND + RECV peer of the new cell's sync endpoint.
 * cell is diagnostic only. Only REPLACE supersedes a live binding. */
#define SYS_BOOT_OWNER         10
#define SYS_BOOT_OWNER_REPLACE 1
/* WORDS, to init: in a test run path holds the role words of Bedrock's line
 * (compositor=, gateway=, peer=, replicator=, gpu=), each followed by one
 * space, NUL-terminated, and code is how many BINARY messages follow; in a
 * boot from the boot space flags includes SYS_BOOT_WORDS_ROOT, cell is the
 * slot booted (SYS_BOOT_SLOT_*), code 0 and path empty: init reads the
 * selected slot. Its capability is the boot space, READ and WRITE
 * (docs/store.md, "The boot space"), in a test run too, where the first
 * root is staged: what init boots and what it may boot next in one
 * message, since Bedrock's queue of boot messages has no slot for another
 * kind. */
#define SYS_BOOT_WORDS 11
/* BINARY, to init, one per other binary of Bedrock's line in line order: cell
 * its place on the line, code its size in bytes, path its path, and a
 * Memory object holding it, READ, for CELL_SPAWN. */
#define SYS_BOOT_BINARY 12
/* Init takes its root grants into its CQ before Bedrock queues the binary
 * messages. 11 slots hold the packaged AP desktop, its selected replicator
 * and an explicit fixture owner. STAGE refuses roots exceeding this table.
 * Init's own slot comes next (bedrock/main.c, BEDROCK_INIT_SLOT). */
#define SYS_BOOT_BINARIES_MAX 11
/* INIT, to the gateway: its end of a Channel to init, SEND and RECV, whose
 * records are cell/init.h's: the starts, stops and halts the agent asks for.
 * A gateway restricted to HALT gets only a SEND writer in send. */
#define SYS_BOOT_INIT 13
/* To the cell gpu= names (docs/m7.md 3, 4; cell/gpu.h): GPU_RING, the GPU
 * ring, a Memory object of GPU_RING_SIZE with READ and WRITE, which vzrun
 * maps from the Mac; GPU, its end of the Channel whose peer is the GPU
 * port, SEND and RECV, on which a message of one byte wakes vzrun and
 * vzrun's knock arrives as one. Init gets both from Bedrock and moves them on,
 * GPU with the number of the cell's clients as its code; a CLIENT message
 * for each follows, as the compositor's, the Channel of depth 0 and its
 * messages cell/gpu.h's notes, and a GONE when one has ended. */
#define SYS_BOOT_GPU_RING 14
#define SYS_BOOT_GPU      15
/* SOURCE, to the gateway: its end of the Channel to the source cell
 * (docs/source.md 6), SEND and RECV, whose records are cell/source.h's,
 * and as its cell the source cell's index. The gateway reads through
 * EOF. The source cell holds the other end as its boot capability.
 * send also carries a delegable SEND grant for explicit preparation, on
 * a boot without a compiler too (docs/source-build.md). */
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
#define SYS_BOOT_BUILD                                                             \
    19 /* init to Source: its private job Channel. path has the toolchain identity \
          (cell/build_cache.h) */
/* Optional grants for init's filesystem mount, in path. */
#define SYS_BOOT_FS_MOUNT                                                  \
    20 /* path: fresh 16-byte boot nonce, then the operator's fsids= value \
        */
#define SYS_BOOT_SOURCE_ASSETS                                                             \
    22 /* init to source: its filesystem session for public blobs, and the private channel \
          on which init asks for a program's blobs and renews that session */
#define SYS_BOOT_SYSTEM_ASSETS 23 /* immutable public blob catalog, code is the byte length */
#define SYS_BOOT_FS_PEER       24 /* path: NUL-terminated paired test grants, validated by init */
/* VAULT, to init on a line or root that names vault=, when the host has an
 * unlock source: the cell's end of the Channel whose peer is the vault
 * port, SEND and RECV, which init moves to the vault's cell and to no
 * other (docs/vault.md). Its bytes are the device secret's records. */
#define SYS_BOOT_VAULT      26
#define SYS_BOOT_BLOB_READ  27 /* anonymous browser object reader, duplex Channel for fs */
#define SYS_BOOT_AP_SETUP   28 /* init to gateway: SEND-only development provisioning Channel */
#define SYS_BOOT_FS_CONSENT 29 /* operator-selected invitation action and expected account */
/* INSTALLATION, to init alone, once Bedrock has checked its bytes against
 * the image's manifest: a struct sys_boot_installation instead of a
 * sys_boot_message, and the compiler as its capability, a Memory with READ,
 * when the image carries one. */
#define SYS_BOOT_INSTALLATION 30
#define SYS_MANIFEST_COMPILER 1u /* flags of struct sys_manifest: the image carries /compiler */
#define SYS_BOOT_FS_PAYLOAD   21 /* restrict fsclient to this hex descriptor ID */
#define SYS_BOOT_CLIPBOARD    18 /* device for init when the host offers a clipboard */
#define SYS_BOOT_GPU_CELL     17
#define SYS_UDP_DATAGRAM      1
#define SYS_UDP_ROUTE         3
#define SYS_UDP_MAX           1452 /* fits a 1500-byte path even with a 40-byte IPv6 header */

/* A device event carrying the peer tuple after a minimum-size send fails. */
#define SYS_UDP_PATH_TOO_SMALL 4

/* The flags of a boot message, by kind. */
#define SYS_BOOT_DISPLAY_STAY \
    1 /* DISPLAY: stay when the last client is gone, a gateway loads more */
/* A standalone display owner may request its clipboard session once. Send
 * SYS_BOOT_CLIENT_CLIPBOARD as one u32 without attachments. Init returns the
 * private grant inbox to that incarnation on its display boot channel. On
 * refusal, CLIENT with that flag carries a negative code and no handles. */
#define SYS_BOOT_DISPLAY_CLIPBOARD 4
#define SYS_BOOT_DISPLAY_GPU       2 /* DISPLAY: a GPU_CELL message comes before the first CLIENT */
#define SYS_BOOT_EXITED_FAULT      1 /* EXITED: the cell faulted; its code is SYS_EXIT_FAULTED */
#define SYS_BOOT_EXITED_START      2 /* EXITED: the cell ended in its start: it never rang  */
                                     /* CELL_READY                                          */
#define SYS_BOOT_CLIENT_CLIPBOARD \
    (1u << 31)                           /* CLIENT to Home: its private clipboard service channel */
#define SYS_BOOT_CLIENT_VAULT (1u << 30) /* CLIENT to Home: its control Channel to the vault */
#define SYS_BOOT_CLIENT_LLM   (1u << 28) /* CLIENT to Home: SEND to the llm cell (std.llm.Open) */
/* CLIENT to Home: SEND to the AP client, which opens the hosting service
 * for the signed-in account (std.service.Open). */
#define SYS_BOOT_CLIENT_SERVICE (1u << 29)
#define SYS_BOOT_CLIENT_PEER    (1u << 27) /* CLIENT to Home: the peer port, docs/kvts.md */
/* CLIENT to the Home with the peer port: its compartment of the vault, for the
 * secrets it shares with other Gardens (docs/vault.md) */
#define SYS_BOOT_CLIENT_PAIRS (1u << 26)
#define SYS_BOOT_INPUT_WRITE  1 /* INPUT: the capability has WRITE, not READ */
/* An automatic boot of current: init may confirm the source build on readiness. */
#define SYS_BOOT_WORDS_PROMOTE  4
#define SYS_BOOT_WORDS_PREVIOUS 8 /* system=previous: ask the confirmed owner before starting */
/* Installed panel trial with a fallback. Require a live display before
 * confirming current or restoring good after the last failed attempt. */
#define SYS_BOOT_WORDS_PANEL 16
/* Paired desktops share one protected Space. Each half has the usual
 * three slots. Only the installed C owner may operate this layout. */
#define SYS_BOOT_WORDS_BANK_A   32
#define SYS_BOOT_WORDS_BANK_B   64
#define SYS_BOOT_WORDS_AP_SETUP 2 /* explicitly enable AP provisioning through the agent */
#define SYS_BOOT_WORDS_ROOT     1 /* WORDS: a boot from the boot space; cell is the slot */

/* ---- The boot space (docs/store.md, "The boot space") -------------------
 *
 * By default, SYS_BOOT_SLOTS blocks whose id Bedrock derives as a heap's,
 * under the salt "garden boot"; Bedrock creates it when it is missing, gives it
 * to init, and refuses SPACE_OPEN of its id but the replicator's, which is
 * READ alone. Block k
 * is slot k. A slot is a struct sys_boot_slot, zero to 4 KiB, the Bedrock
 * binary at SYS_BOOT_SLOT_BEDROCK, init's binary at SYS_BOOT_SLOT_INIT, each zero
 * after its size. Init writes it (STAGE, ACTIVATE, GOOD of cell/init.h);
 * Bedrock reads it at a boot with no binary, checks every field, looks in the
 * line for the role words whose ports and grants it gives init (gpu=,
 * vault= and the like; bedrock/main.c, give_init) and no further, and
 * writes the
 * attempts of current until good holds its build. A source root is its source hash
 * and cell/boot.h binds it to its build. A v2 root's hash is SHA-256 over the 8
 * bytes "GRDNROOT", a uint32_t SYS_ROOT_VERSION, the Bedrock binary's hash, init's, the line's
 * length as a uint32_t and the line, little-endian. */
#define SYS_BOOT_SLOTS            3
#define SYS_BOOT_SLOT_CURRENT     0 /* what a boot with no binary boots */
#define SYS_BOOT_SLOT_GOOD        1 /* what it falls back to after two attempts */
#define SYS_BOOT_SLOT_TRIAL       2 /* what STAGE writes */
#define SYS_BOOT_SLOT_MAGIC       SYS_U64(0x544F4C534E445247) /* "GRDNSLOT" little-endian */
#define SYS_BOOT_SLOT_APPROVED    5 /* what STAGE writes: a selection with init's approval of it */
#define SYS_BOOT_SLOT_SELECTION   4 /* the same without one: a saved program, or an older slot */
#define SYS_BOOT_SLOT_SOURCE      3 /* source-selected slot, with a checked program list */
#define SYS_BOOT_SLOT_VERSION     2 /* packaged slot, with a role line */
#define SYS_BOOT_SLOT_EMPTY       0 /* state: no root */
#define SYS_BOOT_SLOT_ROOT        1 /* state: a root */
#define SYS_BOOT_SLOT_BEDROCK     SYS_U64(0x1000)   /* the Bedrock binary's offset in a slot */
#define SYS_BOOT_SLOT_BEDROCK_MAX SYS_U64(0xFF000)  /* its region: 1,044,480 bytes */
#define SYS_BOOT_SLOT_INIT        SYS_U64(0x100000) /* init's binary's offset */
#define SYS_BOOT_SLOT_INIT_MAX    SYS_U64(0x100000) /* its region: 1 MiB, the rest of the block */
#define SYS_ROOT_MAGIC            SYS_U64(0x544F4F524E445247) /* "GRDNROOT" little-endian */
#define SYS_ROOT_VERSION          1
/* A root's line with its NUL, the slot's field: a word per role, at most
 * SYS_BOOT_BINARIES_MAX of them, each of the longest role, 11 bytes, a
 * hash in 64 hex digits and a space, 836 bytes, where five roles take 365
 * bytes, so that the line holds every role init gains while a root is
 * init and a line (docs/source.md 8). */
#define SYS_BOOT_LINE_MAX 1024
/* How many boots of current without a GOOD Bedrock makes before it boots good. */
#define SYS_BOOT_ATTEMPTS_MAX 2
/* The code in an EXITED message when the cell did not choose it. */
#define SYS_EXIT_STOPPED (-1) /* CELL_STOP */
#define SYS_EXIT_FAULTED (-2) /* a fault record, printed */

/* ---- Input (docs/m5.md 3) ---------------------------------------------------
 *
 * The Input's holder gets what a person does as SYS_EVENT_INPUT events,
 * each a struct sys_input. Moves are coalesced: Bedrock keeps the latest and
 * delivers it when the queue has room; buttons, wheels and keys are
 * queued in order, SYS_INPUT_QUEUE of them, then the oldest is dropped
 * and counted. The pointer is in the display's pixels, with every record;
 * a wheel's value is the distance the content is to move, in pixels of
 * the screen the hand is on (docs/m5.md 3); a key's code is the kernel's
 * KEY_* number. */
#define SYS_INPUT_QUEUE 256 /* records Bedrock holds for a slow holder, besides the latest move */
#define SYS_INPUT_WRITE_MAX  64    /* records one INPUT_WRITE may carry (docs/m6.md 4) */
#define SYS_INPUT_SCRIPT_MAX 65536 /* bytes of input=<file> */

#define SYS_INPUT_MOVE    1  /* x, y: the pointer */
#define SYS_INPUT_BUTTON  2  /* code: SYS_BUTTON_*; value: 1 down, 0 up */
#define SYS_INPUT_WHEEL   3  /* code: 0 vertical, 1 horizontal; value: pixels, positive away */
#define SYS_POINTER_TOUCH 1u /* plus device number for a multitouch panel */
#define SYS_TOUCH_DEVICES 8  /* evdev devices, numbered from 1; INPUT_WRITE uses 0 */
#define SYS_TOUCH_SLOTS   16 /* all slots in one 192-byte payload */
#define SYS_WHEEL_PAN     2u /* three-finger horizontal wheel, addressed to the desktop */
#define SYS_WHEEL_SKY     3u /* four-finger vertical wheel, addressed to the desktop */
/* Wheel phase is zero for unphased devices. Begin, end and cancel can
 * carry zero pixels. Momentum follows lift and belongs to the same scroll. */
#define SYS_WHEEL_BEGIN    1u
#define SYS_WHEEL_CHANGE   2u
#define SYS_WHEEL_END      3u
#define SYS_WHEEL_CANCEL   4u
#define SYS_WHEEL_MOMENTUM 5u
#define SYS_INPUT_KEY      4 /* code: the kernel's KEY_*; value: 1 down, 0 up, 2 repeat */

#define SYS_BUTTON_LEFT    1
#define SYS_BUTTON_MIDDLE  2
#define SYS_BUTTON_RIGHT   3
#define SYS_BUTTON_WRITTEN 1u /* button_flags: from INPUT_WRITE, not from a device or input= */

#define SYS_INPUT_TOUCH       6 /* code: device; touches: one complete slot snapshot */
#define SYS_INPUT_COMPOSITION 5 /* code: action; mark_generation, before, start/end and UTF-8 */
#define SYS_INPUT_MARK        0
#define SYS_INPUT_DECIDE      1
#define SYS_INPUT_CANCEL      2
#define SYS_MARK_TEXT_MAX     192u /* one mark fits one ordered input and one scene message */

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
                               /* (SYS_CAP_SLOTS; docs/m6.md 5); Bedrock never      */
                               /* waits for one                                */
#define SYS_E_RIGHTS (-6)      /* the handle lacks the right the op needs, or  */
                               /* a clone asks for rights its handle lacks or  */
                               /* for WRITE                                    */
#define SYS_E_CLOSED (-8)      /* MSG_SEND: no RECV on the peer endpoint      */
                               /* exists; MSG_RECV: no SEND on the peer and    */
                               /* the queue is empty (docs/mailbox.md 2)       */
#define SYS_E_DISK_FULL  (-9)  /* store admission refused with SYS_REPORT_DISK_FULL */
#define SYS_E_NO_PROGRAM (-11) /* CELL_SPAWN: bare program absent, no admission attempted */
#define SYS_E_AGAIN      (-10) /* MSG_SEND with SYS_MSG_ROOM refused the send. */
                               /* SYS_EVENT_ROOM says when to send again.      */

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

    /* CELL_SPAWN identifies the target by code and checks boot against the
     * trusted binary's trailer before moving the argument. */
    /* Optional flat-image section immediately before the program trailer (or
     * EOF in a standalone image): the blobs a G program reaches, a slot
     * each, in bytewise order of their ids. Read entries with memcpy: the
     * flat bytes need not be aligned. */
    #define SYS_ASSET_MAGIC "GRNAS02"
    /* Blob slots per G program. A store blob costs the slot a program starts
     * in two objects of its share of memory (SYS_CAP_SLOTS): its Space bound
     * to the program's blob table, and the extent a cell has open while it
     * reads one of 16 MiB or less (cell/space.c, cell_space_extents). A cell
     * maps a store blob at its first use
     * (cell/assets.c), so each cell the program spawns adds to its
     * spawner's slot the objects of the blobs it uses alone, and a cell
     * closes the extent it opened first when the slot has no room for
     * one more, a debt (docs/file_system.md). 60 * 32 bytes of ids is
     * within SYS_MSG_MAX. */
    #define SYS_ASSETS_MAX 60
    /* The objects of one blob table: a Space for a slot, and the image's
     * catalog for all the slots it holds. */
    #define SYS_ASSET_OBJECTS_MAX SYS_ASSETS_MAX
    /* Bound blob tables shared by running cells, prepared Images and
     * bare targets. Bedrock keeps 248 bytes a table, 23 KiB in all. */
    #define SYS_ASSET_TABLES_MAX 96
struct sys_asset_slot {
    uint8_t blob[32]; /* Blob ID: SHA-256 of the blob's descriptor, both times zero */
};
struct sys_asset_footer {
    char     magic[8];
    uint32_t count, reserved;
};
_Static_assert(
    sizeof(struct sys_asset_slot) == 32 && sizeof(struct sys_asset_footer) == 16
        && SYS_ASSETS_MAX * sizeof(struct sys_asset_slot) <= SYS_MSG_MAX,
    "flat image blob layout");

struct sys_program_key {
    uint8_t code[32], boot[32]; /* semantic code hash and structural boot type hash */
};
struct sys_image_id {
    uint8_t code[32], binary[32];
};
struct sys_program_row {
    uint64_t image, direct;
};
_Static_assert(
    sizeof(struct sys_image_id) == 64 && sizeof(struct sys_program_row) == 16,
    "image identity and direct dependencies");

    #define SYS_PROGRAM_VALUE 1 /* a value with no raw peer adapter */
struct sys_program {            /* compiler-built binary trailer */
    char                   magic[8];
    struct sys_program_key key;
    uint16_t               named;     /* needs a place in the parent's table chain */
    uint16_t               direction; /* 0, VALUE or allowed directions (both for a raw port) */
    char word[SYS_SPAWN_WORD_MAX];    /* implicit name, empty if an explicit one is needed */
};
_Static_assert(sizeof(struct sys_program) == 140, "flat binary program trailer");

struct sys_namespace_header {
    uint32_t count, entries;
};
struct sys_namespace_access {
    uint32_t reads, writes; /* writes is a subset of reads */
};
_Static_assert(
    sizeof(struct sys_namespace_header) == 8 && sizeof(struct sys_namespace_access) == 8,
    "two 32-bit words per namespace header and entry");

/* Written by Bedrock at SYS_BOOT_INFO_IPA before the cell boots; x0 at entry. */
struct sys_boot_info {
    uint64_t magic; /* SYS_BOOT_MAGIC */
    uint64_t ram_ipa, ram_size;
    uint64_t ring_ipa, ring_size;
    uint64_t boot_cap; /* the Channel endpoint Bedrock or the starter gave this cell, 0 if none */
    uint64_t heap;     /* the cell's heap space, READ and WRITE (docs/m2.md 1) */
    uint64_t store;    /* the supplied default store or a named child's table; */
                       /* READ alone for an unnamed worker of a one-writer binary */
    uint64_t identity[2]; /* the store's identity (docs/store.md, the superblock),  */
                          /* the same for every cell of a run: what tells this     */
                          /* Garden's copy of a tree from another Garden's, in the */
                          /* replica id (docs/kvt.md 5)                            */
    uint64_t sync;        /* the cell's end of a Channel to the replicator, SEND   */
                          /* and RECV, whose messages are cell/sync.h's and the    */
                          /* runtime's to answer (docs/kvr.md 5); 0 without one    */
    uint64_t entry;       /* 0 for a booted or loaded cell; the index CELL_FORK was */
                          /* given for a spawned one, whose first event is its      */
                          /* first message (docs/mailbox.md 6)                      */
    uint64_t flags;       /* SYS_CELL_DISCARD or 0: how the starter started it; a   */
                          /* spawned cell's its spawner's                          */
    uint64_t binding;     /* snapshot-only Space for the bound namespaces, zero without a binding */
    uint64_t boot_rights; /* SEND and/or RECV supplied by the starter */
    uint64_t assets;      /* read-only Memory of the program's blobs, or zero: the */
                          /* image's catalog, which holds every slot, or a blob    */
                          /* table that places each (cell/assets.h)                */
};

/* Messages of the UDP Channel. The event size supplies the payload length.
 * IPv4 address octets are in wire order. Port and kind are native integers.
 * Send and receive one complete datagram, including an empty one, or drop it.
 * An over-limit incoming packet is lost in full, as UDP permits. */
struct sys_udp_datagram {
    uint16_t kind; /* SYS_UDP_DATAGRAM, or SYS_UDP_PATH_TOO_SMALL with only the header */
    uint16_t port;
    uint8_t  address[4];
    uint8_t  data[SYS_UDP_MAX];
};
_Static_assert(offsetof(struct sys_udp_datagram, data) == 8, "UDP header");
_Static_assert(sizeof(struct sys_udp_datagram) <= SYS_MSG_MAX, "one datagram per message");

/* Sent, it asks when datagrams have somewhere to go. The answer is this
 * message back, once: at once when the address and route are in place,
 * else when they arrive, which on a network that is asked for its address
 * is some time after boot. A datagram sent before the answer may be lost.
 * SYS_E_FULL when the Channel has no room for the answer: ask again. */
struct sys_udp_route {
    uint16_t kind; /* SYS_UDP_ROUTE */
    uint16_t reserved;
    uint32_t resolver; /* question: zero; answer: DHCP IPv4 DNS server in wire order, or zero */
};
_Static_assert(sizeof(struct sys_udp_route) == 8, "UDP route");

struct sys_slot { /* 64 bytes */
    uint32_t op;
    uint32_t flags;            /* 0 for now */
    uint64_t a, b, c, d, e, f; /* scalar args; pointers are IPAs into RAM */
    int64_t  result;           /* >= 0 ok or handle, < 0 error */
};

struct sys_ring {               /* 64-byte header, then slots */
    uint32_t        magic;      /* SYS_RING_MAGIC, written by Bedrock before boot */
    uint32_t        slot_count; /* SYS_RING_SLOT_COUNT, written by Bedrock before boot */
    uint32_t        head;       /* written by the cell: slots [tail, head) are pending */
    uint32_t        tail;       /* written by Bedrock after processing */
    uint32_t        cq_head;    /* written by Bedrock: events [cq_tail, cq_head) are unread */
    uint32_t        cq_tail;    /* written by the cell after reading an event */
    uint8_t         pad[40];
    struct sys_slot slots[SYS_RING_SLOT_COUNT];
    uint32_t        stack_offer[SYS_DATA_STACKS_MAX]; /* eviction is input at resume */
};

/* Written by the cell's exception handler, handed to Bedrock with SYS_OP_PANIC. */
struct sys_fault {
    uint64_t esr, elr, far, spsr;
    uint64_t x[31];
    uint64_t sp;
};

/* Written by Bedrock at the IPA SYS_OP_MEM_MAP's b names: what the cell runtime
 * needs to install the pages. */
struct sys_mem_info {
    uint64_t size;   /* bytes, a multiple of SYS_PAGE_SIZE */
    uint64_t rights; /* the SYS_RIGHT_* bits the mapping has */
};

/* One interval [first, first + count) for SYS_OP_SPACE_DISCARD. */
struct sys_block_range {
    uint32_t first, count;
};
_Static_assert(sizeof(struct sys_block_range) == 8, "block range ABI");

/* Written by Bedrock at the IPA SYS_OP_SPACE_MAP's d names. */
struct sys_space_info {
    uint64_t id[2];
    uint64_t blocks;     /* the space's size */
    uint64_t rights;     /* the SYS_RIGHT_* bits the mapping has */
    uint64_t generation; /* the transaction that last changed any of its blocks; 0 for none */
    uint64_t flags;      /* SYS_SPACE_* state at the map, including DELETING */
};

/* Written by Bedrock at the IPA SYS_OP_TIME's a names: the time zone of the
 * person at the machine, as the time source last said it (docs/time.md).
 * Local time is the op's result plus utc_offset_s. */
struct sys_zone {
    int32_t  utc_offset_s; /* seconds east of UTC, daylight saving included */
    uint32_t reserved;     /* 0 */
    char     name[40];     /* the IANA name, "Europe/Stockholm", NUL-terminated; */
                           /* "UTC" with offset 0 when no source has said one    */
};

/* Written by Bedrock at the IPA SYS_OP_DISPLAY_INFO's b names. */
struct sys_display_info {
    uint32_t w, h;      /* the mode */
    uint32_t pitch;     /* bytes per row of a buffer, at least w * 4 */
    uint32_t format;    /* SYS_DISPLAY_XRGB8888 */
    uint64_t period_ns; /* the frame period */
    uint64_t frame;     /* the last frame shown, 0 before the first */
    uint64_t frame_ns;  /* when it was shown, CLOCK_MONOTONIC */
};

    /* A capability attached to MSG_SEND or CELL_FORK. The delivered rights must
     * include object access. SAME preserves access; a loan always strips
     * TRANSFER and DUPLICATE. */
    #define SYS_CAP_MOVE 0
    #define SYS_CAP_LEND 1
struct sys_attachment {
    uint64_t handle;
    uint32_t rights;
    uint32_t disposition;
};
_Static_assert(sizeof(struct sys_attachment) == 16, "a handle and two 32-bit fields");

/* A capability's place in a message, where the language lays out an opt
 * of a handle (docs/lang.md 3, "Messages are flat"), so that a program in
 * the language receives the message as a record: the tag, 1 when the
 * message carries the capability for this slot, else 0, and the handle's
 * word, 0 from a sender, where the receiver in the language finds its
 * handle. A message's capabilities go in the order of their slots, and
 * as many as the slots tagged. */
struct sys_asset_page {
    uint64_t offset;
    uint64_t reply; /* place of the attached SEND endpoint */
};
struct sys_cap_slot {
    uint8_t  tag;
    uint8_t  pad[7];
    uint64_t handle;
};

/* The payload of a boot message, which Bedrock sends on init's boot endpoint
 * and init on the boot endpoints of the cells it wires. */
struct sys_boot_message {
    uint32_t kind;        /* SYS_BOOT_* */
    uint32_t cell;        /* CLIENT, GONE, EXITED, OWNER, PEER, BINARY: the cell's index; */
                          /* WORDS with SYS_BOOT_WORDS_ROOT: the slot booted */
    int64_t code;         /* CLIENT to the display owner: dynamic cell incarnation, 0 at boot; */
                          /* EXITED: its exit code, or SYS_EXIT_*; BINARY: its */
                          /* bytes; WORDS: the BINARY messages that follow;   */
                          /* GPU, from init: the CLIENT messages that follow  */
    uint32_t flags;       /* SYS_BOOT_*_* of the kind, or 0 */
    uint32_t incarnation; /* EXITED: the low 32 bits of the ended cell's incarnation, */
                          /* which tells it from a later cell in the same slot */
    char path[SYS_BOOT_PATH_MAX]; /* CLIENT, EXITED, BINARY: its binary; WORDS: */
                                  /* a test run's role words; NUL-terminated */
    /* The capability, in the slot of its kind (sys_boot_slots): the
     * Display's, the Input's, a Memory object's, and for CLIENT two, the
     * compositor's end of the Channel with SEND and the same end with
     * RECV, which a program in the language holds as a wchan and an
     * rchan; GPU_CELL's two likewise, in slots of their own, since a
     * slot's handle has one type in the language and the notes of
     * cell/gpu.h are not a client's messages. From Bedrock to the first
     * cell (std.instance.Boot), the last five slots hold the Instance,
     * boot Space, duplex port (including UDP), program reply writer and
     * Clipboard device, in that order. Init gives
     * the GPU relay its duplex port in gpu_send. From init to the gateway,
     * INSTANCE uses display. A duplex AGENT, INIT or SOURCE uses gpu_send.
     * A halt-only INIT and AP_SETUP use send for their writers. An offline
     * AGENT has no tag. */
    struct sys_cap_slot display; /* DISPLAY */
    struct sys_cap_slot input;   /* INPUT */
    union {
        struct sys_cap_slot memory;  /* TREE, GPU_RING, BINARY */
        struct sys_cap_slot service; /* CLIENT_SERVICE: SEND to open conversations */
    };
    struct sys_cap_slot send;     /* CLIENT */
    struct sys_cap_slot recv;     /* CLIENT reader or OWNER store snapshot */
    struct sys_cap_slot gpu_send; /* GPU_CELL writer, GPU, PEER or OWNER duplex port */
    struct sys_cap_slot gpu_recv; /* GPU_CELL */
    union {
        struct sys_cap_slot clipboard_grant; /* CLIENT clipboard to display: grant inbox */
        struct sys_cap_slot models; /* CLIENT_LLM: SEND to open conversations with the llm cell */
        struct {
            uint64_t reserved;
            uint64_t incarnation; /* EXITED to init: full launch incarnation or zero */
        } exited;
    };
};

/* The slots of the n capabilities that go with a boot message tagged, by
 * its kind: the number tagged, 0 for a kind with no slot, whose
 * capability goes untagged; -1 when n is not what the kind's slots hold. */
static inline int sys_boot_slots(struct sys_boot_message* m, uint32_t n) {
    struct sys_cap_slot* slot =
        m->kind == SYS_BOOT_DISPLAY ? &m->display
        : m->kind == SYS_BOOT_INPUT ? &m->input
        : m->kind == SYS_BOOT_TREE || m->kind == SYS_BOOT_GPU_RING || m->kind == SYS_BOOT_BINARY
                || m->kind == SYS_BOOT_SYSTEM_ASSETS
            ? &m->memory
            : NULL;
    if (n == 0) {
        return 0;
    }
    if (m->kind == SYS_BOOT_CLIENT || m->kind == SYS_BOOT_GPU_CELL) {
        if (m->kind == SYS_BOOT_CLIENT && m->flags == SYS_BOOT_CLIENT_CLIPBOARD && n == 1) {
            m->clipboard_grant.tag = 1;
            return 1;
        }
        if (m->kind == SYS_BOOT_CLIENT && m->flags == SYS_BOOT_CLIENT_LLM && n == 1) {
            m->models.tag = 1;
            return 1;
        }
        if (m->kind == SYS_BOOT_CLIENT && m->flags == SYS_BOOT_CLIENT_SERVICE && n == 1) {
            m->service.tag = 1;
            return 1;
        }
        if (n != 2) {
            return -1;
        }
        /* The clipboard, the peer port and a vault compartment carry bytes. */
        if (m->kind == SYS_BOOT_CLIENT && m->flags != SYS_BOOT_CLIENT_CLIPBOARD
            && m->flags != SYS_BOOT_CLIENT_PEER && m->flags != SYS_BOOT_CLIENT_PAIRS)
        {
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
 * boot space"), little-endian; zero from there to SYS_BOOT_SLOT_BEDROCK. */
struct sys_boot_slot {
    uint64_t magic;            /* SYS_BOOT_SLOT_MAGIC */
    uint32_t version;          /* packaged (2), source list (3) or selection (4, 5) */
    uint32_t state;            /* SYS_BOOT_SLOT_EMPTY or SYS_BOOT_SLOT_ROOT */
    uint32_t attempts;         /* boots as current while good held another root */
    uint32_t line_len;         /* the line's bytes, below SYS_BOOT_LINE_MAX */
    uint64_t bedrock_size;     /* the Bedrock binary's bytes, 1 to SYS_BOOT_SLOT_BEDROCK_MAX */
    uint64_t init_size;        /* init's binary's bytes, 1 to SYS_BOOT_SLOT_INIT_MAX */
    uint8_t  root[32];         /* source hash (v3 to v5) or packaged root hash (v2) */
    uint8_t  bedrock_hash[32]; /* SHA-256 of the Bedrock binary */
    uint8_t  init_hash[32];    /* SHA-256 of init's binary */
    uint32_t program_count;    /* v3 to v5: root followed by its local program closure */
    uint8_t  binding[32];      /* v3 to v5: checksum of source and staged build identities */
    uint16_t direct[SYS_BOOT_LINE_MAX / 64]; /* v4/v5: bit j names pair j */
    uint8_t  has_catalog;  /* v4/v5: final pair is the packed catalog, outside the graph */
    uint8_t  approval[32]; /* v5 only: init's keyed tag, prepared or chosen */
    uint8_t  zero[19];     /* v2/v3: all 84 bytes from offset 172 remain zero */
    union {
        char line[SYS_BOOT_LINE_MAX]; /* v2: NUL-padded role words */
        struct sys_boot_program {
            uint8_t code[32], binary[32];
        } programs[SYS_BOOT_LINE_MAX / 64];
    };
};

    /* What CELL_SPAWN reads at its a (docs/m6.md 5, docs/mailbox.md 6).
     * A field marked R is a root's and one marked C a child's: each is 0
     * for the other kind, slot SYS_CELL_ANY, and a root's field set without
     * the Instance is SYS_E_RIGHTS. boot and sync are attachments as
     * MSG_SEND's: moves of Channel endpoints the caller holds with TRANSFER
     * and every right it gives, SYS_RIGHT_SAME for the handle's own, the
     * two not the same object, checked before anything moves.
     * SYS_CELL_ANY as the slot is the lowest free one, which is what a
     * load at run time asks for; init names the slot of a binary's place
     * on the line, so that a cell's index is the one typed. A slot is free
     * for a root when no cell runs in it and its share holds no live descendant,
     * and of what its cells made that is not freed yet (SYS_MEMORY_SIZE_MAX)
     * no more than one object's entry, which the Cell object of the root
     * that ran there is until its starter drops it.
     * SYS_CELL_ANY also passes over a slot whose share lacks room, at the
     * limit the spawn names, for the cell and the objects that come with
     * it, its Cell object, a heap and a store the caller paid for and a
     * blob table's, which a fresh slot has. */
    #define SYS_CELL_ANY (~SYS_U64(0))
    /* A root's flags. CLIENT: a client of the compositor, for the
     * inspector. REPLICATOR: the replicator, whom the exclusion rule of
     * docs/kvr.md 2 exempts. DISCARD, also the boot info's flag: a
     * development start, whose runtime reads a persistent root whose
     * stored value is of another form as its zero value and says so in the
     * log; damage still ends the cell (docs/lang.md 3, "A type that
     * changed"); Bedrock's discard=<cell> for a cell of the line; a child has
     * its spawner's. GROUP: when this root ends, for whatever reason, every
     * live cell charged to its share is asked to stop in the same step.
     * ENDED and CELL_TAKE wait for all of them to finish local teardown.
     * A child normally lives as long as its Cell capability, which it
     * may hold itself. A bounded run needs all of them to end.
     * 256 is past the bits that init's own requests use. 8 and 16 are init's own
     * (cell/init.h). CHECK: a dry run that checks the root's arguments, the
     * direct-entry image on this CPU, its blobs and its RAM share and
     * returns 0. It moves no handle, claims no slot, reserves no machine
     * memory and writes nothing. Init uses it before retiring a label's
     * current writer; the spawn that follows repeats admission on the
     * bytes that will run. */
    #define SYS_CELL_CLIENT     1
    #define SYS_CELL_REPLICATOR 2
    #define SYS_CELL_DISCARD    4
    #define SYS_CELL_CHECK      64
    #define SYS_CELL_GROUP      256
struct sys_cell_spawn {                /* 480 bytes */
    uint64_t payload, bytes;           /* IPA in cell RAM, or zero for no argument */
    uint64_t caps, ncaps;              /* sys_attachment array IPA and count */
    uint64_t instance;                 /* 0 for a child, under the caller; the Instance handle */
                                       /* with WRITE for a root, under the instance            */
    uint64_t               flags;      /* R: SYS_CELL_* */
    struct sys_program_key key;        /* Program: boot type. Bare child: code and boot type. */
    uint64_t               binary;     /* Program. R: or Memory. C: or 0 for bare P. */
    uint64_t               size;       /* Memory root: its bytes */
    uint64_t               assets;     /* Memory root: 0, the image's blob catalog with READ, */
                                       /* charged to no slot, or the sole capability         */
                                       /* to a frozen blob table, READ and DUPLICATE          */
                                       /* (cell/assets.h), whose allocation, and one object   */
                                       /* for each object bound to it (ASSETS_BIND), are      */
                                       /* charged to the new slot after admission; the cell   */
                                       /* gets READ and the caller keeps the handle           */
    struct sys_attachment boot;        /* R: native peer, mutually exclusive with payload */
    struct sys_attachment sync;        /* R: one that becomes its sync word, or handle 0 */
    uint64_t              heap, store; /* R: distinct Space handles with READ, WRITE and */
                                       /* DELEGATE, moved                                */
    uint64_t spawn_root[2];            /* R: the parent key for descendants' table ids */
    uint64_t names;                    /* C: IPA of names_count zero-padded names of     */
    uint64_t names_count;              /* SYS_NAMESPACE_NAME bytes, main's external reads; */
                                       /* 0 and 0 for none                                 */
    uint64_t slot;                     /* SYS_CELL_ANY. R: or the slot to run in, which must */
                                       /* be free                                            */
    uint64_t ram_share;                /* R: the slot's share of memory in bytes, whole blocks, */
                                       /* for the cell and every cell spawned under it: a       */
                                       /* megabyte a cell, their RAM, their Memory objects,     */
                                       /* stack aliases, capability tables and objects; 0 for   */
    /* the caller's own share's limit: Bedrock holds no default,  */
    /* and init decides what a start that names none gets    */
    /* (SYS_CELL_RAM_SIZE, SYS_MEMORY_SIZE_MAX). A child is  */
    /* on its caller's share                                 */
    uint64_t index;               /* out: 0 on entry; the new cell's slot */
    uint64_t incarnation;         /* out: 0 on entry; the new cell's incarnation, which */
                                  /* its EXITED carries (low 32 bits)                   */
    char name[SYS_BOOT_PATH_MAX]; /* NUL-terminated. R: its whole name, not empty: the */
                                  /* console, inspector and EXITED label. C: its word    */
                                  /* under the caller's name (SYS_SPAWN_WORD_MAX), or    */
                                  /* empty for the program's own word, or none           */
};

    /* What the Input's holder reads in a SYS_EVENT_INPUT event (docs/m5.md 3). */
    #define SYS_KEY_TEXT_MAX 32u       /* one host key's UTF-8 bytes, counted and never split */
    #define SYS_KEY_NAMED    0x110000u /* unidentified, or plus a KEY_* code for a named key */
struct sys_touch {
    uint32_t id;   /* 0 vacant, otherwise tracking ID + 1 */
    int32_t  x, y; /* Display pixels */
};
struct sys_input { /* 240 bytes */
    uint32_t kind;
    uint32_t code;
    int32_t  value;
    int32_t  x, y; /* the pointer, in the display's pixels, with every record */
    union {
        uint32_t paste_ticket;    /* one physical Paste, from the input port only */
        uint32_t wheel_phase;     /* wheel: SYS_WHEEL_* or zero */
        uint32_t button_flags;    /* button: Bedrock's to say, a writer supplies zero */
        uint32_t mark_generation; /* composition: 0 for scripts, otherwise the holder's session */
    };
    uint64_t time_ns; /* CLOCK_MONOTONIC, source time for Mac pointer and wheel events */
    union {
        uint32_t logical; /* layout character, or SYS_KEY_NAMED + code; 0 asks for the system map */
        uint32_t before;  /* composition: whole graphemes before the caret */
        uint32_t
            pointer_source; /* move, button, wheel: zero for mouse, SYS_POINTER_TOUCH + device */
    };
    uint32_t text_size; /* counted UTF-8 for a key down, repeat or composition */
    union {
        uint8_t          text[SYS_KEY_TEXT_MAX]; /* key text retains its 32-byte limit */
        uint8_t          mark[SYS_MARK_TEXT_MAX];
        struct sys_touch touches[SYS_TOUCH_SLOTS];
    };
    union {
        struct {
            uint32_t start, end;
        }; /* composition: selected byte boundaries in the mark */
        /* Other input: fractions of a Display pixel in 1/65536 units, added
         * to x,y. Output only: INPUT_WRITE must supply zero for both. */
        struct {
            uint32_t x_fraction, y_fraction;
        };
    };
};

/* Native candidate placement. The four IEEE 754 values range from 0 to 1,
 * in display coordinates measured from the top left. No surrounding text. */
struct sys_input_caret {
    uint32_t generation, field; /* 0 none, 1 line, 2 multiline, 3 secret */
    float    x, y, w, h;
};

    /* What INSTANCE_INSPECT writes (docs/m6.md 6). */
    #define SYS_E_BUSY (-7)              /* a space the replicator maps with WRITE, or one */
                                         /* another live cell holds when the replicator   */
                                         /* maps it with WRITE (docs/kvr.md 2); a         */
                                         /* CELL_FORK's table a live named cell holds; a  */
                                         /* counted store WRITE in a table or a queued    */
                                         /* message (SYS_BINARY_ONE_WRITER); the          */
                                         /* gateway's SHOT: ask again (cell/agent.h)      */
    #define SYS_CELL_STATE_FREE        0 /* no cell in the slot */
    #define SYS_CELL_STATE_RUNNABLE    1
    #define SYS_CELL_STATE_WAITING     2
    #define SYS_CELL_STATE_DONE        3  /* exited; its EXITED waits for room in init's queue */
    #define SYS_CELL_STATE_PAUSED      4  /* paused, running or in WAIT (SYS_OP_CELL_PAUSE) */
    #define SYS_INSPECT_HOLDS_DISPLAY  1  /* flags of a cell: the Display, with WRITE */
    #define SYS_INSPECT_HOLDS_INPUT    2  /* the Input, as its holder: with READ */
    #define SYS_INSPECT_HOLDS_INSTANCE 4  /* the Instance, with WRITE: init */
    #define SYS_INSPECT_CLIENT         8  /* a client of the compositor, SYS_CELL_CLIENT */
    #define SYS_INSPECT_REPLICATOR     16 /* the replicator, SYS_CELL_REPLICATOR (docs/kvr.md 3) */
    #define SYS_INSPECT_NO_OBJECT 0xffffffffu /* a space's object: none, no capability names it */

/* A cell's record. Its incarnation is the whole of Bedrock's count of the
 * starts in the slot (docs/mailbox.md 6), from 1, which CELL_STOP and
 * CELL_PAUSE by the Instance take back, so that what is asked of a cell
 * from a record reaches no other that started in the slot since. Its name
 * is cut at 191 bytes, the field's but its NUL, which a longer name has
 * no room for. Its share is the slot's share of memory the cell is
 * charged to (SYS_MEMORY_SIZE_MAX): its own slot's for a root, its
 * spawner's for a spawned cell, so that the records of a program's cells
 * all name one share, the program's; for a slot with no live cell, the
 * slot's own, which holds what its cells made that is not freed yet.
 * held is what that share holds, every kind SYS_MEMORY_SIZE_MAX counts
 * (not pages alone), and limit the most it may, both in bytes. */
struct sys_inspect_cell { /* 256 bytes */
    uint32_t index;
    uint32_t state;       /* SYS_CELL_STATE_* */
    int64_t  code;        /* DONE, FREE: the last cell's exit code */
    uint64_t exits;       /* vCPU exits so far */
    uint64_t flags;       /* SYS_INSPECT_* */
    uint64_t incarnation; /* the cell's; DONE, FREE: the last one's */
    char     name[192];   /* its binary or its name, NUL-terminated; empty when free */
    uint32_t share;       /* the slot whose share of memory the cell is charged to */
    uint32_t zero;        /* 0 */
    uint64_t held;        /* bytes that share holds */
    uint64_t limit;       /* bytes it may hold */
};

    /* SYS_INSPECT_LOG: e = cell index, f = exact nonzero incarnation. A snapshot
     * begins with the header followed by the most recent chunks, oldest first.
     * Result = bytes or SYS_E_FULL when the entire snapshot does not fit. */
    #define SYS_LOG_TEXT_MAX                                                \
        256 /* One console line chunk, retained verbatim for the inspector. \
             */
    #define SYS_LOG_CHUNKS 32
    #define SYS_LOG_LIVE   256 /* exit codes are 0..255 or SYS_EXIT_* */
struct sys_log_header {
    uint64_t past;   /* number of chunks written since this incarnation started */
    int64_t  status; /* SYS_LOG_LIVE or exit code */
};
struct sys_log_chunk {
    uint64_t time_ns; /* wall clock when flushed */
    uint32_t size;
    uint8_t  text[SYS_LOG_TEXT_MAX];
    uint32_t diagnostic; /* 1 for a complete Bedrock message, 0 for stdout */
};
_Static_assert(
    sizeof(struct sys_log_header) == 16 && sizeof(struct sys_log_chunk) == 272,
    "log snapshot wire layout");

struct sys_inspect_cap { /* 48 bytes */
    uint32_t slot;
    uint32_t kind;   /* SYS_OBJ_* */
    uint32_t rights; /* SYS_RIGHT_* */
    uint32_t object; /* Bedrock's index of the object: two capabilities to one object share it */
    uint64_t size; /* Memory: bytes; Space: blocks; Channel: messages waiting at this end; Cell: its
                      index */
    uint64_t mapped_ipa; /* Memory: where MEM_MAP put it, 0 if not */
    int64_t  peer;       /* Channel: Bedrock's index of the other endpoint's object, which a */
                         /* capability to the other end has as its object, in whatever */
                         /* table; -1 for a capability that is not a Channel's */
    uint32_t holds;      /* the capabilities naming the object: in every cell's table, in */
                         /* transit inside messages, and Bedrock's own, one of which is the  */
                         /* binary's for every cell that runs from a Memory object      */
    uint32_t loan;       /* SYS_INSPECT_LENT, SYS_INSPECT_BORROWED, or 0 */
};

    #define SYS_INSPECT_LENT     1
    #define SYS_INSPECT_BORROWED 2

struct sys_inspect_display { /* 32 bytes */
    uint32_t w, h;           /* the display's mode, in pixels */
    uint64_t frame;          /* the number of the frame presented last, from 1; 0 for none yet */
    uint64_t reserved[2];
};

struct sys_inspect_space { /* 64 bytes */
    uint64_t id[2];
    uint64_t blocks;
    uint64_t generation; /* the transaction that last changed it; 0 for none */
    uint32_t flags;      /* SYS_SPACE_* state including PRIVATE */
    uint32_t index;      /* the store's number of the space, which Bedrock's lines name it by */
    uint32_t object;     /* Bedrock's index of its object, which a capability to the space has as */
                         /* its object; SYS_INSPECT_NO_OBJECT while no capability names it */
    uint32_t holds;      /* the capabilities naming it: in every cell's table and in transit */
                         /* inside messages; 0 with no object */
    uint64_t owner[2]; /* the owner's id; zero for none: what Bedrock made, and one being deleted */
};

    /* One CQ entry: a message that arrived for the cell, or an event of the
     * cell's own, written by Bedrock at SYS_CQ_IPA + (i % SYS_CQ_ENTRIES) *
     * SYS_PAGE_SIZE for event number i. The cell reads it in place, and writes
     * it only to move an unread entry one place toward the newest ("Protocol").
     * The header is 96 bytes (docs/mailbox.md 7). */
    /* A first message (endpoint zero) reports the actual transferred kinds in
     * attachment order, four bits each, low first. Non-Channels use SYS_OBJ_*.
     * A Channel's kind includes direction. Delegation stays on the handle. */
    #define SYS_ENTRY_WRITER 9
    #define SYS_ENTRY_READER 10
    #define SYS_ENTRY_DUPLEX 11
_Static_assert(SYS_MSG_CAPS == 8 && SYS_OBJ_CLIPBOARD < SYS_ENTRY_WRITER, "entry kind packing");
_Static_assert(SYS_ENTRY_DUPLEX < SYS_OBJ_PROGRAM && SYS_OBJ_PROGRAM < 16, "Program entry kind");

struct sys_event {
    uint64_t endpoint;            /* the handle named by the SYS_EVENT_* kind, or 0 */
    uint32_t size;                /* payload bytes, 0..SYS_MSG_MAX */
    uint32_t kind;                /* SYS_EVENT_*: what the entry is */
    uint64_t seq;                 /* send order across every endpoint of every cell; 0 */
                                  /* for an event that is not a message */
    uint32_t ncaps;               /* the handles the receiver now holds, in the sender's */
    uint32_t entry_kinds;         /* order. Kinds are zero except on first messages.    */
    uint64_t caps[SYS_MSG_CAPS];  /* SYS_E_FULL in the place of a Space capability */
                                  /* the cell's share had no room for, released    */
                                  /* (SYS_MEMORY_SIZE_MAX): no handle, nothing to  */
                                  /* drop                                          */
    uint8_t payload[SYS_MSG_MAX]; /* the sender's bytes */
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
                                  /* seq; for a receiver, no sender is left and */
                                  /* the queue is empty: endpoint its last pull's       */
                                  /* handle, the payload 0, its credits cleared         */
                                  /* (docs/mailbox.md 2)                                */
    #define SYS_EVENT_READY 8     /* a cell whose Cell capability this cell holds rang   */
                                  /* CELL_READY: endpoint that handle, size 0           */
    #define SYS_EVENT_ENDED 9     /* that cell ended: endpoint the handle, size 16, a    */
                                  /* struct sys_ended. CELL_TAKE takes the result. A   */
                                  /* READY not yet on the CQ is folded into it, and     */
                                  /* one not yet on the CQ when the handle moves goes   */
                                  /* with it to its next holder (docs/mailbox.md 6)     */

    #define SYS_EVENT_RETURNED 10 /* endpoint is the lender's original handle, size 0 */
    #define SYS_EVENT_ROOM     11 /* retry a send refused with SYS_E_AGAIN            */
                                  /* (SYS_MSG_ROOM, docs/mailbox.md 3): endpoint the   */
                                  /* handle, or 0 for a retired handle or a cell-wide    */
                                  /* retry at the pending limit. Size 8, payload 0.     */
                                  /* A handle's ROOM comes among the                    */
                                  /* cell's TAKEN and CLOSED, in the order they arose,   */
                                  /* and says to send again, no more: another sender may */
                                  /* have the room by then, and that refusal asks anew   */
    #define SYS_EVENT_SPACES 12   /* rescan visible Spaces, endpoint 0, size 0        */
    #define SYS_EVENT_CELLS  13   /* rescan live cells, endpoint 0, size 0             */

/* SYS_EVENT_ENDED's payload. */
struct sys_ended {
    int64_t  code;  /* its exit code, or SYS_EXIT_STOPPED, SYS_EXIT_FAULTED */
    uint64_t flags; /* SYS_ENDED_READY */
};
    #define SYS_ENDED_READY 1 /* it rang CELL_READY: it ended in its program, not its start */

_Static_assert(
    SYS_CAP_SLOTS <= SYS_U64(1) << SYS_HANDLE_INDEX_BITS, "a slot's index fits a handle's");
_Static_assert(sizeof(struct sys_boot_info) == 128, "boot info is 128 bytes");
_Static_assert(
    SYS_BOOT_INFO_IPA + sizeof(struct sys_boot_info) <= SYS_FAULT_SLOT_IPA
        && SYS_FAULT_SLOT_IPA % SYS_SLOT_SIZE == 0,
    "the fault slot is aligned and separate from boot info");
_Static_assert(offsetof(struct sys_event, payload) == 96, "the event's header is 96 bytes");
_Static_assert(sizeof(struct sys_ended) == 16, "ENDED's payload is 16 bytes");
struct sys_asset_page_reply {
    uint32_t            status;
    uint32_t            pad;
    struct sys_cap_slot space;
};
_Static_assert(
    sizeof(struct sys_asset_page) == 16 && sizeof(struct sys_asset_page_reply) == 24,
    "pager messages match std.fs.Page and PageReply");
_Static_assert(sizeof(struct sys_cap_slot) == 16, "a tag, its padding and a handle's word");
_Static_assert(
    sizeof(struct sys_boot_message) == 256 + 8 * sizeof(struct sys_cap_slot),
    "a boot message is 256 bytes and eight slots");
_Static_assert(
    offsetof(struct sys_boot_message, display) == 256
        && offsetof(struct sys_boot_message, gpu_recv) == 256 + 6 * sizeof(struct sys_cap_slot)
        && offsetof(struct sys_boot_message, clipboard_grant)
               == 256 + 7 * sizeof(struct sys_cap_slot),
    "the slots where the language lays out eight opt handles after the 256 bytes");

/* What an image was approved with: the bytes of its /build-grants (the
 * Makefile). Hashes of whole binaries, but for the three services, which
 * are G code hashes. compiler is there in an image that omits the compiler
 * too, since it is part of the toolchain identity its builds were kept
 * under. */
struct sys_manifest {
    uint8_t  bedrock[32], init[32], source[32];
    uint8_t  gateway[32], vault[32], clipboard[32];
    uint8_t  offline[32]; /* the G first cell */
    uint8_t  compiler[32];
    uint32_t flags; /* SYS_MANIFEST_COMPILER, the other bits zero */
};
_Static_assert(sizeof(struct sys_manifest) == 260, "the boot manifest's bytes");

/* SYS_BOOT_INSTALLATION. key is this installation's own: it authenticates
 * the executables init keeps, and init passes it to no other cell. */
struct sys_boot_installation {
    uint32_t            kind;
    uint32_t            compiler_size; /* 0 for an image that omits the compiler */
    uint8_t             key[32];
    struct sys_manifest manifest;
};
_Static_assert(
    sizeof(struct sys_boot_installation) == 300
        && sizeof(struct sys_boot_installation) != sizeof(struct sys_boot_message),
    "init tells the two by their size");
_Static_assert(sizeof(struct sys_boot_slot) == 1280, "a slot's header and line are 1,280 bytes");
_Static_assert(offsetof(struct sys_boot_slot, root) == 40, "the root's hash at 40");
_Static_assert(offsetof(struct sys_boot_slot, direct) == 172, "v4/v5 dependency masks");
_Static_assert(offsetof(struct sys_boot_slot, approval) == 205, "v5 approval tag");
_Static_assert(offsetof(struct sys_boot_slot, line) == 256, "the line at 256");
_Static_assert(
    sizeof(struct sys_boot_slot) <= SYS_BOOT_SLOT_BEDROCK, "a slot's header before its Bedrock");
_Static_assert(
    SYS_BOOT_SLOT_BEDROCK + SYS_BOOT_SLOT_BEDROCK_MAX == SYS_BOOT_SLOT_INIT
        && SYS_BOOT_SLOT_INIT + SYS_BOOT_SLOT_INIT_MAX == SYS_BLOCK_SIZE,
    "a slot's regions fill its block");
_Static_assert(sizeof(struct sys_cell_spawn) == 480, "a CELL_SPAWN's arguments are 480 bytes");
_Static_assert(sizeof(struct sys_inspect_cell) == 256, "a cell's inspection is 256 bytes");
_Static_assert(
    offsetof(struct sys_inspect_cell, incarnation) == 32
        && offsetof(struct sys_inspect_cell, name) == 40
        && offsetof(struct sys_inspect_cell, share) == 232
        && offsetof(struct sys_inspect_cell, held) == 240
        && offsetof(struct sys_inspect_cell, limit) == 248,
    "a cell's incarnation at 32, its name at 40 and its share at 232, where garden and the "
    "language read them");
_Static_assert(sizeof(struct sys_inspect_cap) == 48, "a capability's inspection is 48 bytes");
_Static_assert(sizeof(struct sys_inspect_space) == 64, "a space's inspection is 64 bytes");
_Static_assert(sizeof(struct sys_inspect_display) == 32, "a display's inspection is 32 bytes");
_Static_assert(SYS_TREE_SIZE % SYS_PAGE_SIZE == 0, "the tree object is whole pages");
_Static_assert(sizeof(struct sys_input) == 240, "an input record fits one cell message");
_Static_assert(sizeof(struct sys_input_caret) == 24, "the input port returns one caret record");
_Static_assert(sizeof(struct sys_slot) == SYS_SLOT_SIZE, "slot is 64 bytes");
_Static_assert(
    __builtin_offsetof(struct sys_ring, slots) == SYS_RING_HEADER_SIZE,
    "the first slot follows the 64-byte header");
_Static_assert(sizeof(struct sys_ring) == SYS_RING_SIZE, "slots and stack offers fill the ring");
_Static_assert(sizeof(struct sys_fault) == SYS_FAULT_SIZE, "fault record is 288 bytes");
_Static_assert(
    SYS_RING_IPA + SYS_RING_SIZE == SYS_BOOT_END, "ring is the last 64 KiB of RAM's first GiB");
_Static_assert(
    SYS_BOOT_INFO_IPA + SYS_U64(0x10000) == SYS_RING_IPA, "boot info is the 64 KiB below the ring");
_Static_assert(
    SYS_CQ_IPA + SYS_CQ_SIZE == SYS_BOOT_INFO_IPA, "the CQ is the 64 KiB below the boot info");
_Static_assert(SYS_CQ_ENTRIES* SYS_PAGE_SIZE == SYS_CQ_SIZE, "the CQ is SYS_CQ_ENTRIES pages");
_Static_assert(
    SYS_CELL_RAM_IPA % SYS_MAP_ALIGN == 0 && SYS_CELL_RAM_SIZE % SYS_MAP_ALIGN == 0,
    "RAM is 64 KiB aligned");
_Static_assert(
    SYS_BOOT_BLOCK_IPA + SYS_BLOCK_SIZE == SYS_BOOT_END && SYS_STACK_BOTTOM >= SYS_BOOT_BLOCK_IPA
        && SYS_STACK_BOTTOM % SYS_MAP_ALIGN == 0,
    "the boot state lies on 64 KiB boundaries inside the last block of RAM's first GiB");
_Static_assert(
    SYS_RAM_BLOCKS_MAX* SYS_BLOCK_SIZE == SYS_BOOT_BLOCK_IPA - SYS_CELL_RAM_IPA,
    "the blocks a start may commit are those of RAM's first GiB but the last");
_Static_assert(
    SYS_LAUNCHER_IPA + SYS_BLOCK_SIZE == SYS_CELL_RAM_IPA && SYS_LAUNCHER_IPA < SYS_RUNTIME_IPA
        && SYS_RUNTIME_IPA % SYS_MAP_ALIGN == 0,
    "the launcher and runtime precede the cell's RAM");
_Static_assert(SYS_BINARY_RAM % 8 == 0, "the binary's word is aligned");
_Static_assert(
    SYS_BINARY_FLAGS % 4 == 0 && SYS_BINARY_FLAGS + 4 == SYS_BINARY_RAM,
    "the binary's flags are aligned, between its branch and its word");
_Static_assert(
    SYS_BINARY_ISA == SYS_BINARY_FAULT + 4, "the binary's ISA word follows its fault branch");
_Static_assert(
    SYS_BINARY_RUNTIME == SYS_BINARY_ISA + 4 && SYS_BINARY_SHARED == SYS_BINARY_RUNTIME + 32
        && SYS_BINARY_SHARED % 8 == 0,
    "the runtime digest lies between the ISA and the aligned shared word");
_Static_assert(sizeof(struct sys_mem_info) == 16, "mem info is 16 bytes");
_Static_assert(sizeof(struct sys_zone) == 48, "a zone is 48 bytes");
_Static_assert(sizeof(struct sys_space_info) == 48, "space info is 48 bytes");
_Static_assert(SYS_SPACE_WINDOWS == SYS_SPACE_BLOCKS_MAX, "a cell can map a whole space");
_Static_assert(SYS_BLOCK_POOL_LEAST % SYS_BLOCK_SIZE == 0, "the block pool is whole blocks");
_Static_assert(SYS_HEAP_VA == (SYS_U64(1) << 47), "the heap starts the persistent half of TTBR0");
_Static_assert(SYS_HEAP_BLOCKS_MAX* SYS_BLOCK_SIZE == SYS_U64(0x40000000), "the heap holds 1 GiB");
_Static_assert(SYS_SPACE_VA == SYS_HEAP_VA + (SYS_U64(1) << 40), "space slots one TiB up");
_Static_assert(SYS_SPACE_SLOTS == SYS_SPACE_WINDOWS, "a slot per window");
_Static_assert(SYS_SPACE_SLOTS* SYS_BLOCK_SIZE == 4 * SYS_U64(0x40000000), "the slots cover 4 GiB");
_Static_assert(
    SYS_EXTENT_VA == SYS_SPACE_VA + (SYS_U64(1) << 40), "extents one TiB above the slots");
_Static_assert(
    SYS_EXTENT_BLOCKS* SYS_BLOCK_SIZE == (SYS_U64(1) << 40)
        && SYS_EXTENT_VA + SYS_EXTENT_BLOCKS * SYS_BLOCK_SIZE <= (SYS_U64(1) << 48),
    "the extent range is a TiB inside TTBR0");
_Static_assert(
    sizeof(struct sys_event) == SYS_PAGE_SIZE, "an event, a CQ entry, is exactly one page");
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
_Static_assert(SYS_WINDOW_IPA >= SYS_CELL_RAM_END, "window is above RAM");
_Static_assert(
    SYS_STACK_BOTTOM > SYS_CELL_RAM_IPA && SYS_STACK_BOTTOM % SYS_PAGE_SIZE == 0,
    "the native stack's bottom is a page boundary in RAM");
_Static_assert(
    SYS_DATA_STACK_STRIDE == 2 * SYS_DATA_STACK_SIZE, "each guard is as large as its stack");
_Static_assert(
    SYS_DATA_STACK_VA >= SYS_WINDOW_IPA + SYS_WINDOW_SIZE,
    "stack aliases start above Memory windows");
_Static_assert(
    SYS_DATA_STACK_VA + SYS_DATA_STACKS_MAX * SYS_DATA_STACK_STRIDE <= SYS_HEAP_VA,
    "stacks and their guards stay in volatile memory");
_Static_assert(
    SYS_POOL_MIN % SYS_PAGE_SIZE == 0 && SYS_POOL_MIN <= SYS_STACK_BOTTOM - SYS_CELL_RAM_IPA,
    "the pool's minimum is whole pages below the native stack");

#endif /* __ASSEMBLER__ */
#endif /* CELL_SYS_H */
