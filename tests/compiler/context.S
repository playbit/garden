/* AAPCS64 6.1. Preserve x19..x29, LR, the low half of v8..v15 and
 * the stack pointer across an ordinary call. Keep each coroutine's
 * floating-point control register with its stack (struct context). */
.section .text.app_switch,"ax",%progbits
.p2align 2
.globl app_switch
.type app_switch,%function
app_switch:
    stp x19, x20, [x0, #0]
    stp x21, x22, [x0, #16]
    stp x23, x24, [x0, #32]
    stp x25, x26, [x0, #48]
    stp x27, x28, [x0, #64]
    stp x29, x30, [x0, #80]
    stp d8,  d9,  [x0, #96]
    stp d10, d11, [x0, #112]
    stp d12, d13, [x0, #128]
    stp d14, d15, [x0, #144]
    mov x2, sp
    mrs x3, fpcr
    stp x2, x3, [x0, #160]
    ldp x19, x20, [x1, #0]
    ldp x21, x22, [x1, #16]
    ldp x23, x24, [x1, #32]
    ldp x25, x26, [x1, #48]
    ldp x27, x28, [x1, #64]
    ldp x29, x30, [x1, #80]
    ldp d8,  d9,  [x1, #96]
    ldp d10, d11, [x1, #112]
    ldp d12, d13, [x1, #128]
    ldp d14, d15, [x1, #144]
    ldp x2, x3, [x1, #160]
    msr fpcr, x3
    mov sp, x2
    ret
.size app_switch, .-app_switch

/* A new context returns here once, on an aligned empty stack. The
 * entry uses the compiler's integer argument slots and result in x0. */
.section .text.app_coro_begin,"ax",%progbits
.p2align 2
.globl app_coro_begin
.type app_coro_begin,%function
app_coro_begin:
    mov x0, x20
    mov x1, x21
    mov x2, x22
    mov x3, x23
    mov x4, x24
    mov x5, x25
    mov x6, x26
    mov x7, x27
    blr x19
    b app_coro_done
.size app_coro_begin, .-app_coro_begin

/* Tail-call a checked child with up to eight register arguments. */
.section .text.app_call_child,"ax",%progbits
.p2align 2
.globl app_call_child
.type app_call_child,%function
app_call_child:
    mov x16, x0
    ldp x6, x7, [x1, #48]
    ldp x4, x5, [x1, #32]
    ldp x2, x3, [x1, #16]
    ldp x0, x1, [x1]
    br x16
.size app_call_child, .-app_call_child
