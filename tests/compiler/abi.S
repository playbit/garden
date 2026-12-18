/* Test AAPCS64 callee saves across an indirect call. Pass on the first
 * three arguments and return x0 unchanged. Runtime pages use only GPRs
 * but the caller can have data in the low 64 bits of v8 through v15. */
.section .text.probe_abi, "ax"
.globl probe_abi
.type probe_abi, %function
probe_abi:
  stp x29, x30, [sp, #-160]!
  stp x19, x20, [sp, #16]
  stp x21, x22, [sp, #32]
  stp x23, x24, [sp, #48]
  stp x25, x26, [sp, #64]
  stp x27, x28, [sp, #80]
  stp d8, d9, [sp, #96]
  stp d10, d11, [sp, #112]
  stp d12, d13, [sp, #128]
  stp d14, d15, [sp, #144]
  mov x29, sp
  mov x19, #19
  mov x20, #20
  mov x21, #21
  mov x22, #22
  mov x23, #23
  mov x24, #24
  mov x25, #25
  mov x26, #26
  mov x27, #27
  mov x28, #28
  fmov d8, x19
  fmov d9, x20
  fmov d10, x21
  fmov d11, x22
  fmov d12, x23
  fmov d13, x24
  fmov d14, x25
  fmov d15, x26
  blr x3
  cmp sp, x29
  ccmp x19, #19, #0, eq
  ccmp x20, #20, #0, eq
  ccmp x21, #21, #0, eq
  ccmp x22, #22, #0, eq
  ccmp x23, #23, #0, eq
  ccmp x24, #24, #0, eq
  ccmp x25, #25, #0, eq
  ccmp x26, #26, #0, eq
  ccmp x27, #27, #0, eq
  ccmp x28, #28, #0, eq
  fmov x9, d8
  ccmp x9, #19, #0, eq
  fmov x9, d9
  ccmp x9, #20, #0, eq
  fmov x9, d10
  ccmp x9, #21, #0, eq
  fmov x9, d11
  ccmp x9, #22, #0, eq
  fmov x9, d12
  ccmp x9, #23, #0, eq
  fmov x9, d13
  ccmp x9, #24, #0, eq
  fmov x9, d14
  ccmp x9, #25, #0, eq
  fmov x9, d15
  ccmp x9, #26, #0, eq
  b.ne 1f
  ldp d14, d15, [sp, #144]
  ldp d12, d13, [sp, #128]
  ldp d10, d11, [sp, #112]
  ldp d8, d9, [sp, #96]
  ldp x27, x28, [sp, #80]
  ldp x25, x26, [sp, #64]
  ldp x23, x24, [sp, #48]
  ldp x21, x22, [sp, #32]
  ldp x19, x20, [sp, #16]
  ldp x29, x30, [sp], #160
  ret
1:
  brk #0
.size probe_abi, . - probe_abi
