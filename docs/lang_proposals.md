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
| 6 | The wall clock and the time zone | runtime | the trial's desktop, not B0 |
| 7 | A `clone` that can be refused | runtime | the trial's desktop, not B0 |
| 8 | Bytes copied from one view to another | runtime | A2's `wgpu`, which goes around it |
| 9 | A coroutine called from several places, emitted once | semantics | B2's `wgpu` and renderer, which go around it |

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

## 9) A coroutine called from several places, emitted once

**Today.** A function that may suspend is a coroutine, and one that is
called directly runs inside its caller, its state machine inlined there
(docs/lang.md 4): at every call site, and so does everything it calls
that may suspend. A library whose every call may suspend is then
inlined whole wherever it is used. `wgpu` was that: each call that
appended a command first sent the batch when it was full, which waits
for room in the queue and for the `gpu` cell to take a note. A call
that made or encoded something cost a program about 100 KB of emitted
C; `tests.wgputest`, about a hundred such calls, was 10 MB of C, and the
compositor with its renderer on the GPU did not fit the 16 MB the
compiler emits at most.

**What B2 did.** The library's appending calls no longer send
(docs/m7.md 5), so they are plain functions, emitted once; and the
renderer's walk stops where its buffer is full and is called again,
where a walk that drew its part itself would have made every function
on the way down a coroutine (`apps.compositor.gpu.fill`). The same
test is 2.5 MB of C. What is left is the calls that do wait: a program
pays their whole state machine at each place it writes one, 17 of them
in `tests.wgputest`.

**Needed.** A coroutine that is called from more than one place
emitted once, as a state machine of its own that the caller's steps
into and comes back from, so that what a program costs follows what it
says and not how often it says it. The frames enum has a variant for
every `go` root already; a called coroutine would be one more variant,
or a nested state in its caller's frame. Until then a library keeps
its suspension points few, and says which calls they are.

**Layer.** Semantics: the emitter (`lang/emit.c`, `lang/cco.c`) and the
stack report, which sizes a frame by what it inlines.
