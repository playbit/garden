/* probe_abi supplies the saved-register sentinels. Pass a second copy
 * of the mixed arguments with dirty upper stack bits on i32 and byte. */
.section .text.invoke_mixed, "ax"
.globl invoke_mixed
.type invoke_mixed, %function
invoke_mixed:
  sub sp, sp, #48
  ldp x9, x10, [x0, #64]
  ldr x11, [x0, #80]
  stp x9, x10, [sp]
  mov x12, #0x5555555555555555
  stp x11, x12, [sp, #16]
  stp x12, x30, [sp, #32]
  ldp x6, x7, [x0, #48]
  ldp x4, x5, [x0, #32]
  ldp x2, x3, [x0, #16]
  ldp x0, x1, [x0]
  bl abi_mixed
  ldr x9, [sp, #24]
  ldp x10, x30, [sp, #32]
  mov x11, #0x5555555555555555
  cmp x9, x11
  ccmp x10, x11, #0, eq
  b.ne 1f
  add sp, sp, #48
  ret
1:
  brk #0
.size invoke_mixed, . - invoke_mixed

/* Erase every other caller-saved GPR on the way out of abi_foreign.
 * x18 is the platform register. */
.section .text.clobber, "ax"
.globl clobber
.type clobber, %function
clobber:
  mov x1, xzr
  mov x2, xzr
  mov x3, xzr
  mov x4, xzr
  mov x5, xzr
  mov x6, xzr
  mov x7, xzr
  mov x8, xzr
  mov x9, xzr
  mov x10, xzr
  mov x11, xzr
  mov x12, xzr
  mov x13, xzr
  mov x14, xzr
  mov x15, xzr
  mov x16, xzr
  mov x17, xzr
  ret
.size clobber, . - clobber
