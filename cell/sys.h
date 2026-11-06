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

#define SYS_OP_NOP   0 /* no args. result 0. The round-trip benchmark.       */
#define SYS_OP_WRITE 1 /* a = IPA of bytes, b = length. result = bytes       */
                       /* written to sv's stdout, or a negative error.       */
#define SYS_OP_EXIT  2 /* a = exit code. Does not return.                    */
#define SYS_OP_CLOCK 3 /* no args. result = host CLOCK_MONOTONIC in ns.      */
#define SYS_OP_PANIC 4 /* a = IPA of a struct sys_fault. sv prints the       */
                       /* record and terminates the cell. Does not return.   */

/* ---- Errors (negative results) ---------------------------------------- */

#define SYS_E_INVALID     (-1) /* nonzero flags, or a nonzero undefined arg */
#define SYS_E_UNSUPPORTED (-2) /* unknown op                                */
#define SYS_E_BOUNDS      (-3) /* an IPA range is not inside the cell's RAM */
#define SYS_E_IO          (-4) /* the host write failed                     */

#ifndef __ASSEMBLER__

    #include <stddef.h>
    #include <stdint.h>

/* Written by sv at SYS_BOOT_INFO_IPA before the cell boots; x0 at entry. */
struct sys_boot_info {
    uint64_t magic; /* SYS_BOOT_MAGIC */
    uint64_t ram_ipa, ram_size;
    uint64_t ring_ipa, ring_size;
    uint64_t doorbell_ipa;
    uint64_t reserved[2];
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

#endif /* __ASSEMBLER__ */
#endif /* CELL_SYS_H */
