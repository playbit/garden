/* cell/sys.h: the ABI between sv and cells. The single source of truth: sv and
 * the cell runtime both include it and neither redefines anything in it.
 *
 * Usable from C11 and from assembly. Assembly sees the constants and the
 * offsets; the structs and the static assertions that pair the offsets with
 * the structs are C only.
 *
 * Pointers that cross the cell boundary are IPAs carried as uint64_t, never
 * as C pointers. sv bounds-checks every one against the RAM memslot before
 * use and treats every byte it reads from a cell as untrusted input.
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

/* 64 MiB: an M0 cell holds code, data and a stack, nothing else. A multiple
 * of 64 KiB so the memslot works unchanged on 4 KiB, 16 KiB and 64 KiB host
 * kernels (Raspberry Pi OS uses 16 KiB pages). */
#define SYS_CELL_RAM_SIZE SYS_U64(0x4000000)
#define SYS_CELL_RAM_END  (SYS_CELL_RAM_IPA + SYS_CELL_RAM_SIZE) /* 0x44000000 */

/* The image is loaded at RAM base and _start is its first byte. */
#define SYS_CELL_ENTRY_IPA SYS_CELL_RAM_IPA

/* Doorbell: one 4 KiB page inside the device GiB with no memslot behind it,
 * so every access leaves the cell as KVM_EXIT_MMIO. The cell maps exactly
 * this page as Device-nGnRnE at stage 1 and nothing else below RAM, so a wild
 * access anywhere else faults inside the cell instead. 0x09000000 is the
 * first MMIO window of the arm64 "virt" layout, recognisable in dumps. */
#define SYS_DOORBELL_IPA  SYS_U64(0x09000000)
#define SYS_DOORBELL_SIZE SYS_U64(0x1000)

/* Ring: the last 64 KiB of RAM. 64 KiB is one host page on 64 KiB kernels and
 * a whole number of pages on 4 KiB and 16 KiB kernels. */
#define SYS_RING_IPA  (SYS_CELL_RAM_END - SYS_U64(0x10000)) /* 0x43FF0000 */
#define SYS_RING_SIZE SYS_U64(0x10000)

/* Boot info: the 64 KiB below the ring, written by sv before boot. Only the
 * first 64 bytes carry data; a whole 64 KiB keeps it on host pages distinct
 * from the ring on any host page size. */
#define SYS_BOOT_INFO_IPA (SYS_CELL_RAM_END - SYS_U64(0x20000)) /* 0x43FE0000 */

/* Stack: grows down from the boot info page; set by the cell's _start.
 * 16-byte aligned, as AAPCS64 and SCTLR_EL1.SA require. */
#define SYS_STACK_TOP SYS_BOOT_INFO_IPA

/* sv aligns the host address of every memslot to this, so one binary works on
 * 4 KiB, 16 KiB and 64 KiB host kernels. */
#define SYS_MEMSLOT_ALIGN SYS_U64(0x10000)

/* ---- Cells and scheduling (docs/m1.md 2.4) ---------------------------- */

/* How many cells sv runs at once; its tables are sized for this at startup. */
#define SYS_CELLS_MAX 4

/* How long a cell runs before the next runnable one gets its turn: a
 * periodic timer signal makes KVM_RUN return, nothing else preempts. */
#define SYS_TIMESLICE_NS 10000000 /* 10 ms */

/* ---- Capabilities (docs/m1.md 2.1) ------------------------------------ */

/* Slots per cell, and objects in all of sv; both tables are allocated at
 * startup and nothing is freed in M1. */
#define SYS_CAP_SLOTS   64
#define SYS_OBJECTS_MAX 64

/* A handle names a slot of the cell's table: the index in bits 0..31, the
 * slot's generation in bits 32..62, bit 63 zero so that a handle is a
 * positive int64_t result. Index 0 and generation 0 are invalid. A slot's
 * generation changes every time it is allocated and is never reused, so a
 * handle to a retired slot stays invalid forever. */
#define SYS_HANDLE(generation, index) (((generation) << 32) | (index))
#define SYS_HANDLE_INDEX(h)           ((h) & SYS_U64(0xffffffff))
#define SYS_HANDLE_GENERATION(h)      ((h) >> 32)

#define SYS_OBJ_MEMORY  1 /* host pages a cell maps (docs/m1.md 2.2)            */
#define SYS_OBJ_CHANNEL 2 /* one endpoint of a Channel: messages queue here for */
                          /* the holder, and go to the peer endpoint when sent  */

#define SYS_RIGHT_READ  0x1 /* Memory: the cell may read the pages        */
#define SYS_RIGHT_WRITE 0x2 /* Memory: the cell may write them            */
#define SYS_RIGHT_SEND  0x4 /* Channel endpoint: the cell may MSG_SEND on it */
#define SYS_RIGHT_RECV  0x8 /* Channel endpoint: the cell may WAIT on it     */

/* ---- Messages (docs/m1.md 2.2, 2.3) ----------------------------------- */

/* Payload bytes per message, and the room a struct sys_event has for them:
 * SYS_PAGE_SIZE minus the event's 16-byte header, so that an event is
 * exactly one page and never straddles two. */
#define SYS_MSG_MAX 4080

/* Messages an endpoint holds for its owner before MSG_SEND to it returns
 * SYS_E_FULL. Nothing in sv ever waits for room. */
#define SYS_CHANNEL_DEPTH 16

/* ---- Memory objects and the window region ----------------------------- */

/* Object sizes are multiples of the smallest page any host has. */
#define SYS_PAGE_SIZE SYS_U64(0x1000)

/* The pool sv maps at startup and carves Memory objects from, never freed in
 * M1. Each object takes a whole number of SYS_MEMSLOT_ALIGN units so that it
 * can be a memslot on any host page size, like RAM above. */
#define SYS_MEMORY_POOL_SIZE SYS_U64(0x4000000) /* 64 MiB */

/* Where mapped objects appear inside a cell: 64 MiB at 2 GiB, above RAM and
 * below the 40-bit IPA limit, one whole level-1 entry of the cell's stage-1
 * map. sv picks each object's IPA inside it, SYS_MEMSLOT_ALIGN aligned; the
 * cell runtime installs the pages from a static pool of one level-3 table
 * per 2 MiB (docs/m1.md 2.5). */
#define SYS_WINDOW_IPA    SYS_U64(0x80000000)
#define SYS_WINDOW_SIZE   SYS_U64(0x4000000)
#define SYS_WINDOW_TABLES 32

/* ---- Ring layout ------------------------------------------------------ */

/* 64-byte header, then 64-byte slots: (64 KiB - 64) / 64 = 1023 slots. */
#define SYS_RING_HEADER_SIZE 64
#define SYS_SLOT_SIZE        64
#define SYS_RING_SLOT_COUNT  1023

/* Offsets used by assembly. The C side pairs each with a static assertion. */
#define SYS_RING_HEAD_OFFSET  8
#define SYS_RING_TAIL_OFFSET  12
#define SYS_FAULT_ESR_OFFSET  0
#define SYS_FAULT_ELR_OFFSET  8
#define SYS_FAULT_FAR_OFFSET  16
#define SYS_FAULT_SPSR_OFFSET 24
#define SYS_FAULT_X_OFFSET    32
#define SYS_FAULT_SP_OFFSET   280
#define SYS_FAULT_SIZE        288

/* "CELLBOOT" and "RING" read as little-endian integers. */
#define SYS_BOOT_MAGIC SYS_U64(0x544F4F424C4C4543)
#define SYS_RING_MAGIC 0x474E4952

/* Protocol.
 *
 * head and tail are slot positions in [0, SYS_RING_SLOT_COUNT). The pending
 * slots are [tail, head) modulo the slot count, so at most 1022 can be
 * pending at once. head is written only by the cell, tail only by sv.
 *
 * The cell writes its slots, advances head, executes "dmb ish", then stores
 * to the doorbell. sv drains every pending slot before it resumes the vCPU,
 * so after every doorbell tail == head and the cell reads its results from
 * the slots it wrote. Nothing is asynchronous in M0.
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

#define SYS_OP_NOP   0          /* no args. result 0. The round-trip benchmark.       */
#define SYS_OP_WRITE 1          /* a = IPA of bytes, b = length. result = bytes       */
                                /* written to sv's stdout, or a negative error.       */
#define SYS_OP_EXIT  2          /* a = exit code. Does not return.                    */
#define SYS_OP_CLOCK 3          /* no args. result = host CLOCK_MONOTONIC in ns.      */
#define SYS_OP_PANIC 4          /* a = IPA of a struct sys_fault. sv prints the       */
                                /* record and terminates the cell. Does not return.   */
#define SYS_OP_MEM_CREATE 5     /* a = size, a multiple of SYS_PAGE_SIZE.        */
                                /* result = a Memory handle with READ and WRITE. */
#define SYS_OP_MEM_MAP 6        /* a = Memory handle, b = IPA of a struct        */
                                /* sys_mem_info that sv fills. result = IPA of   */
                                /* the window the object is now visible at, with */
                                /* the handle's rights. Mapping a handle again   */
                                /* returns the same IPA.                         */
#define SYS_OP_CHANNEL_CREATE 7 /* a = IPA of a uint64_t. result = handle of */
                                /* endpoint 0 with SEND and RECV; endpoint   */
                                /* 1's handle, same rights, is written at a. */
#define SYS_OP_MSG_SEND 8       /* a = endpoint handle (SEND), b = payload   */
                                /* IPA, c = payload size (0..SYS_MSG_MAX),   */
                                /* d = a capability handle to send or 0,     */
                                /* e = the rights it arrives with (a subset  */
                                /* of the sender's, nonzero) or 0 with d.    */
                                /* The payload is copied at once; the       */
                                /* message queues at the peer endpoint for   */
                                /* its holder. result = 0, SYS_E_FULL,       */
                                /* SYS_E_RIGHTS or SYS_E_BOUNDS.             */
#define SYS_OP_WAIT 9           /* a = endpoint handle (RECV), or 0 for any  */
                                /* endpoint the cell holds RECV on; b = IPA  */
                                /* of a struct sys_event. The one op that    */
                                /* does not complete inside the doorbell: if */
                                /* no message is queued the cell stops with  */
                                /* its tail at this slot, and when one       */
                                /* arrives sv writes the event, sets result  */
                                /* = payload size, serves the slots after it */
                                /* and resumes the cell. With "any", the     */
                                /* oldest queued message wins. Arguments are */
                                /* checked first; a bad one completes at     */
                                /* once with the error.                      */
#define SYS_OP_CAP_DROP 10      /* a = handle. result = 0; the slot's        */
                                /* generation is retired and the handle is   */
                                /* invalid from now on. A Memory mapping     */
                                /* made from it stays until M2 unmaps.       */

/* ---- Errors (negative results) ---------------------------------------- */

#define SYS_E_INVALID (-1)     /* nonzero flags, a nonzero undefined arg, a bad */
                               /* size, or a handle that is not valid, current */
                               /* and of the kind the op wants                 */
#define SYS_E_UNSUPPORTED (-2) /* unknown op                                   */
#define SYS_E_BOUNDS      (-3) /* an IPA range is not inside the cell's RAM    */
#define SYS_E_IO          (-4) /* the host write failed                        */
#define SYS_E_FULL        (-5) /* no free slot, object, pool space, window or  */
                               /* queue room; nothing in sv ever waits for one */
#define SYS_E_RIGHTS (-6)      /* the handle lacks the right the op needs, or  */
                               /* a sent capability is given rights its sender */
                               /* does not hold                                */

#ifndef __ASSEMBLER__

    #include <stddef.h>
    #include <stdint.h>

/* Written by sv at SYS_BOOT_INFO_IPA before the cell boots; x0 at entry. */
struct sys_boot_info {
    uint64_t magic; /* SYS_BOOT_MAGIC */
    uint64_t ram_ipa, ram_size;
    uint64_t ring_ipa, ring_size;
    uint64_t doorbell_ipa;
    uint64_t boot_cap; /* the Channel endpoint sv gave this cell at boot, 0 if none */
    uint64_t reserved;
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
    uint8_t         pad[48];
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

/* Written by sv at the IPA SYS_OP_WAIT's b names when a message arrives;
 * the slot's result is the number of payload bytes. */
struct sys_event {
    uint64_t endpoint;             /* the cell's handle of the endpoint it arrived on */
    uint64_t cap;                  /* the handle of the capability that came with it, or 0 */
    uint8_t  payload[SYS_MSG_MAX]; /* the sender's bytes */
};

_Static_assert(sizeof(struct sys_boot_info) == 64, "boot info is 64 bytes");
_Static_assert(sizeof(struct sys_slot) == SYS_SLOT_SIZE, "slot is 64 bytes");
_Static_assert(sizeof(struct sys_ring) == SYS_RING_HEADER_SIZE, "ring header is 64 bytes");
_Static_assert(offsetof(struct sys_ring, head) == SYS_RING_HEAD_OFFSET, "head offset");
_Static_assert(offsetof(struct sys_ring, tail) == SYS_RING_TAIL_OFFSET, "tail offset");
_Static_assert(SYS_RING_HEADER_SIZE + SYS_RING_SLOT_COUNT * SYS_SLOT_SIZE == SYS_RING_SIZE,
               "header plus slots fill the ring exactly");
_Static_assert(sizeof(struct sys_fault) == SYS_FAULT_SIZE, "fault record is 288 bytes");
_Static_assert(offsetof(struct sys_fault, esr) == SYS_FAULT_ESR_OFFSET, "esr offset");
_Static_assert(offsetof(struct sys_fault, elr) == SYS_FAULT_ELR_OFFSET, "elr offset");
_Static_assert(offsetof(struct sys_fault, far) == SYS_FAULT_FAR_OFFSET, "far offset");
_Static_assert(offsetof(struct sys_fault, spsr) == SYS_FAULT_SPSR_OFFSET, "spsr offset");
_Static_assert(offsetof(struct sys_fault, x) == SYS_FAULT_X_OFFSET, "x offset");
_Static_assert(offsetof(struct sys_fault, sp) == SYS_FAULT_SP_OFFSET, "sp offset");
_Static_assert(SYS_RING_IPA + SYS_RING_SIZE == SYS_CELL_RAM_END, "ring is the last 64 KiB of RAM");
_Static_assert(
    SYS_BOOT_INFO_IPA + SYS_U64(0x10000) == SYS_RING_IPA, "boot info is the 64 KiB below the ring");
_Static_assert(
    SYS_CELL_RAM_IPA % SYS_MEMSLOT_ALIGN == 0 && SYS_CELL_RAM_SIZE % SYS_MEMSLOT_ALIGN == 0,
    "RAM memslot is 64 KiB aligned");
_Static_assert(SYS_DOORBELL_IPA + SYS_DOORBELL_SIZE <= SYS_CELL_RAM_IPA, "doorbell is below RAM");
_Static_assert(sizeof(struct sys_mem_info) == 16, "mem info is 16 bytes");
_Static_assert(sizeof(struct sys_event) == SYS_PAGE_SIZE, "an event is exactly one page");
_Static_assert(SYS_MEMORY_POOL_SIZE % SYS_MEMSLOT_ALIGN == 0, "pool is whole memslot units");
_Static_assert(SYS_WINDOW_IPA >= SYS_CELL_RAM_END, "window is above RAM");
_Static_assert(SYS_WINDOW_IPA % SYS_U64(0x40000000) == 0 && SYS_WINDOW_SIZE <= SYS_U64(0x40000000),
               "window is inside one level-1 entry of the cell's map");
_Static_assert(SYS_WINDOW_SIZE == SYS_WINDOW_TABLES * SYS_U64(0x200000),
               "one level-3 table per 2 MiB of window");
_Static_assert(
    SYS_WINDOW_IPA + SYS_WINDOW_SIZE <= SYS_U64(1) << 40, "window is inside the 40-bit IPA space");

#endif /* __ASSEMBLER__ */
#endif /* CELL_SYS_H */
