# Proposals for the app language

Status: a list kept while the items in it are open. Each says what a
program needs that it cannot write today, who needs it, what is there
now and the ways to give it. An item leaves this file when it is built,
into docs/lang.md, or when it turns out to belong to the system, into
the plan of the milestone that changes it, and the others keep their
numbers, which other documents cite. The trial that met most of
them, a desktop in the language (rsms/garden#89), reported other
costs as well; those are in docs/glang-feedback-1.md 3 and 7.

Only some of these are the language. Each item names its layer:

- **syntax**: the lexer, the parser and the formatter (`lang/lex.c`,
  `lang/parse.c`, `lang/fmt.c`);
- **semantics**: what the checker allows and what it means
  (`lang/check.c`, `lang/roots.c`, `lang/types.c`);
- **runtime**: a builtin of the sys surface (`lang/sys.c`), its C
  (`lang/ccall.c`, `lang/cco.c`) and the generated runtime
  (`lang/crt.c`, `lang/crtsv.c`): no new syntax, the shape of a call or
  a type;
- **system**: a protocol of `cell/*.h` and the C cells that speak it,
  with no change to the language.

| | what | layer | needed by (docs/m7.md 9) |
|---|---|---|---|
| 4 | Handles in a collection | semantics; syntax for a `select` over one | B0; A3's `wgpu` events, which go around it |
| 6 | The wall clock and the time zone | runtime | the trial's desktop, not B0 |
| 7 | A `clone` that can be refused | runtime | the trial's desktop, not B0 |
| 8 | Bytes copied from one view to another | runtime | A2's `wgpu`, which goes around it |

## 4) Handles in a collection

**Today.** A value that holds a handle is a handle: a field or element
of it, a global, a `copy` of it and a `for` over elements holding one
are refused (docs/lang.md 4, `lang/roots.c`). A compositor holds a
channel for each client, finds it by the client's cell index when init
says `GONE`, and waits on all of them. The trial held eight, as `t1` to
`t8`, `r1` to `r8` and `k1` to `k8`, and started them with one line
that says the same thing eight times (docs/glang-feedback-1.md 3).

**Needed.** One of:

- **Handles as elements** of a `fix` or a `vec`, as `opt` elements that
  a move out leaves `None`, with a collection's drop dropping what it
  holds. A coroutine per client that forwards into one channel then
  makes the main loop one `select`.
- **A `select` over a collection** of channels that yields the index of
  the one that is ready, which the trial recommended. It needs the
  first as well, since the collection holds handles.

`wgpu` is the second user (docs/m7.md 5). Its calls run in the
program's coroutine and read the `gpu` cell's queue there, inside the
calls that wait, so the device's errors and its loss, which the server
sends unasked, reach the program's channel for them, `g.events`, only
while some call of the library's waits. A coroutine of the library's
own that read the queue all the time would let a program `recv` on
that channel and wait; but each call that waits would then have to be
woken by that coroutine when its answer comes, which takes a channel a
waiting call, found by the answer's future: handles in a table. So a
program reads `g.events` with a `select` that has a `default`, after a
call that waits, and waits for a loss with `wgpu.device.lost`, which
takes the queue's frames until it has come.

**Layer.** Semantics; the second is syntax too.

## 6) The wall clock and the time zone

**Today.** `clock` is `SYS_OP_CLOCK`, the monotonic clock in
nanoseconds. `SYS_OP_TIME`, the wall clock in nanoseconds since 1970
UTC and, given an address, the zone in force (`struct sys_zone`,
docs/time.md), is not in the sys surface; C has `cell_time` and
`cell_time_zone` (`cell/cell.h`).

**Needed.** A builtin for the time, and one for the time with the zone
as a `rec` that mirrors `struct sys_zone`. `apps/compositor.c` does not
read the wall clock, so the twin does not need it; the trial's desktop
did.

**Layer.** Runtime.

## 7) A `clone` that can be refused

**Today.** `memcreate` and `map` return `None` when `sv` refuses
(`lang/sys.c`). `clone` of a `cap Memory`, `CAP_CLONE` with READ, ends
the cell with `clone failed` (`lang/cco.c`, `xclone`), by a decision
that its one cause is the cell's own capability table being full, which
no other cell brings about.

**Needed.** An answer to whether a cell can be made to fill its own
table by the cells it serves: each resource a client sends the
compositor is a capability the compositor holds. If it can, `clone`
returns `opt` as `map` does. `apps/compositor.c` clones nothing, so the
twin does not need it; the trial's review found the refusal reachable
(docs/glang-feedback-1.md 3, item 2).

**Layer.** Runtime.

## 8) Bytes copied from one view to another

**Today.** A view's elements are written one at a time, `dst[i] =
src[i]`, each index checked, and a fixed-size value is written whole
with `store`. There is no form for n bytes from one view into another.
`wgpu` moves every byte a program writes to the GPU or reads back
through the queues, so it copies a page at a time, a `store` of a
4 KiB record that `decode` made of the source, and byte by byte for the
rest (src/wgpu.g, `blit`). That is two copies of each page; how much of
a 16 MiB write's or read's time they take, at 2.1 to 3.9 GB/s for the
whole, was not measured apart (docs/measurements/m7-a2-wgpu.md).

**Needed.** A builtin that copies n bytes of one view into another at
an offset, both ranges checked once, as the runtime's `memcpy` does it.

**Layer.** Runtime.

