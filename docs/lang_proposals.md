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
