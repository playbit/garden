# Open proposals for G

The numbers identify proposals cited elsewhere. Shipped features are in the [language specification](lang.md).

## 6) The wall clock and the time zone

G's `walltime ()` reads UTC nanoseconds since 1970. A desktop clock
also needs the zone offset and name for that instant. C can read both
in one `cell_time_zone` call. The open proposal is a typed G binding
for that read. [Time protocol](time.md) · [G builtins](../lang/sys.c)

## 7) A `clone` that can be refused

Cloning a Memory capability ends the cell if the supervisor refuses it.
A server can hold resources sent by many clients. Determine whether a
client can exhaust the server's capability slots this way. If so, give
the server an optional result it can handle, as it can for `map`.
[Clone emission](../lang/cco.c)

## 8) Bytes copied from one view to another

The GPU library's `blit` copies whole pages using `decode` and `store`,
then copies the remaining bytes individually. A bulk-copy builtin could
check both ranges once. The buffer benchmarks time the complete transfer
and do not isolate the cost of the copy. [GPU library](../src/std/wgpu.g) ·
[Buffer transfer measurements](measurements/m7-a2-wgpu.md)

## 9) A coroutine called from several places, emitted once

Each direct call to a suspending function inlines its state machine.
Libraries limit suspension points to keep the generated C within the
compiler's output limit. Emit a shared state machine for a multiply
called coroutine and account for its frame in the stack report.
[Coroutine emission](../lang/cco.c) · [Stack report](lang.md#the-stack-report)

## 10) Explicit modular multiplication for hash functions

The C0 replay multiplies by the FNV-1a prime modulo 2^64. Checked
`u64` multiplication traps on ordinary hash inputs. The cell splits
the prime and accumulator into limbs, discards high bits with shifts
and recombines them. Consider an explicitly wrapping multiplication
for unsigned operands. Checked `*` remains appropriate for slot and
generation arithmetic. [C0 replay](https://github.com/rsms/garden/blob/4e7221f04e270b92002503a09aba0cb4f3e68591/src/tests/captrial.g#L354-L364)

## 11) A verifier target for bounded, non-suspending G functions

Even the fixed-array C0 table emits a translation unit containing
cell startup, fixed-address stacks and AArch64 traps. Checking a table
function needs an addressable host object for a borrowed input and a
trap hook the checker can observe. Consider emitting a reachable
function with its type declarations and explicit runtime requirements.
A Lean emitter also needs the updated root of a mutable view as a
result, including when source and destination indices coincide.
[C0 translation and proof](https://github.com/rsms/garden/blob/4e7221f04e270b92002503a09aba0cb4f3e68591/docs/sv-c0.md#hand-translation-and-c1)
