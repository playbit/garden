// Raspberry Pi 5 firmware, EL2, physical addresses. Keep the firmware DTB in x0.
// Linux Documentation/arch/arm64/booting.rst, sections 2 and 4.
.section .text.start,"ax"
.global _start
_start:
    msr daifset, #15
    adr x1, _start
    add x2, x1, #16, lsl #12
    mov sp, x2
    mrs x2, CurrentEL
    cmp x2, #8
    b.ne reset
    mrs x2, sctlr_el2
    tst x2, #1
    b.ne reset
    tbnz x2, #2, reset
    msr cptr_el2, xzr
    isb
    mov x19, x0
    add x1, x1, #8, lsl #12
    bl select_bank
    cbz x0, reset
    mov x4, x0
    mov x0, x19
    mov x1, xzr
    mov x2, xzr
    mov x3, xzr
    dsb sy
    ic iallu
    dsb sy
    isb
    br x4
reset:
    // PSCI SYSTEM_RESET. The firmware has already selected the retained bank.
    mov w0, #9
    movk w0, #0x8400, lsl #16
    smc #0
1:  wfe
    b 1b

// The Pi enters with data caching off. For hashing and unpacking map the
// first GiB, including the constants and stack that SHA-256 uses on every
// block. The payload stays read-only. expand_image cleans the kernel.
// Arm ARM (DDI 0487), AArch64 VMSA, stage 1 translation table descriptors
// and the TCR_EL2, TTBR0_EL2, MAIR_EL2 and SCTLR_EL2 register descriptions.
// See also its TLBI ALLE2, DC CVAC, DC CIVAC and IC IALLU system instructions.
// Linux arch/arm64/include/asm/{kvm_arm,pgtable-hwdef,sysreg}.h.
.global verify_image
verify_image:
    stp x19, x30, [sp, #-16]!
    adr x3, _start
    add x3, x3, #10, lsl #12   // L1, offset 40 KiB
    mov x5, #0x705             // L1 block, AF, inner shareable, Attr1 WB
    str x5, [x3]
    dsb sy
    mov x4, #0xff44
    msr mair_el2, x4
    mov x4, #0x3519            // 39 VA bits, 4 KiB granule, inner shareable WB
    movk x4, #0x8082, lsl #16  // RES1, 40 PA bits
    msr tcr_el2, x4
    msr ttbr0_el2, x3
    isb
    tlbi alle2
    dsb sy
    isb
    mrs x19, sctlr_el2
    mov x4, #0x1005
    orr x4, x19, x4
    msr sctlr_el2, x4
    isb
    bl expand_image
    // The kernel has been cleaned. Our 16 KiB stack can still be dirty.
    // Clean and invalidate it before the first uncached access (A76, 64 B).
    adr x3, _start
    add x4, x3, #16, lsl #12
    add x3, x3, #12, lsl #12
1:  dc civac, x3
    add x3, x3, #64
    cmp x3, x4
    b.lo 1b
    dsb sy
    msr sctlr_el2, x19
    isb
    tlbi alle2
    dsb sy
    isb
    ldp x19, x30, [sp], #16
    ret
