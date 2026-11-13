# Proposals for the app language

Status: a list kept while the items in it are open. Each says what a
program needs that it cannot write today, who needs it, what is there
now and the ways to give it. An item leaves this file when it is built,
into docs/lang.md, or when it turns out to belong to the system, into
the plan of the milestone that changes it. The trial that met most of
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
| 1 | Capabilities that come with some kinds of message | types and system | B0 |
| 2 | The Display's ops and its frame event | runtime, a capability kind | B0, and B2's capture |
| 3 | The Input's records as events | runtime, a capability kind | B0 |
| 4 | Handles in a collection | semantics; syntax for a `select` over one | B0; A3's `wgpu` events, which go around it |
| 5 | Bit operators | syntax and semantics | B0, to read `cell/scene.h` |
| 6 | The wall clock and the time zone | runtime | the trial's desktop, not B0 |
| 7 | A `clone` that can be refused | runtime | the trial's desktop, not B0 |
| 8 | Bytes copied from one view to another | runtime | A2's `wgpu`, which goes around it |

## 1) Capabilities that come with some kinds of message

**Today.** A channel carries one message type (`endpoint T`, `channel
T`), and a type's handles are fields at fixed offsets, never inside a
variant (docs/lang.md 3). The compiler emits a descriptor per message
type, where each handle lies and of which kind (`lang/cmsg.c`). A handle
may be `opt`, laid out as a tag byte and the handle's 8 bytes: on the
way in the runtime skips a handle whose tag in the payload is 0, counts
the message's capabilities against the rest, and drops and counts a
message whose size or count does not match (`lang/crtsv.c`,
`g_msg_in`). So a message's handles have slots in its payload, and the
payload says which are there. A program uses a handle that arrived in
such a slot in place, in the branch of a condition that tests it (`if
n.mine then map n.mine`, docs/lang.md 2), and the record goes on holding
it: neither `if let` nor `match` can take it out of the record.

The C protocols say it another way: the capabilities travel beside a
payload that has no slot for them, and the message's kind says how many
there are. `struct gpu_note` (`cell/gpu.h`) was one and is laid out as
the language reads it now, a slot for each of its two capabilities, so
that a client of the `gpu` cell in the language receives its queues
(docs/m7.md 4). The one left:

- **`struct sys_boot_message`** (`cell/sys.h`), with at most one
  capability, whose kind changes with the message's: the Display
  (`DISPLAY`), the Input (`INPUT`), a Channel with SEND and RECV
  (`CLIENT`), Memory (`GPU_RING`). The compositor reads these from init
  (B0). The language has no capability kind for the Display or the
  Input: a handle in a message is a `wchan`, an `rchan`, a `cap Memory`
  or a `cell`, and `cap Any` and `cap Channel` stay in their cell. A
  `CLIENT`'s Channel is one capability with both directions, where a
  handle of the language has one (`endpoint T` makes the two from the
  boot Channel, which arrives with no message).

No syntax is missing. The ways to give it:

- **System: the C message laid out as the language reads it**, as
  `struct gpu_note` is: an `opt` slot for the capability, its tag set
  when the message has one. For the boot message that needs the kinds
  of item 2 and 3 first, and a two-way Channel stays unsaid; the trial
  sent its compositor a boot message of its own, in a layout the
  language reads, and a second endpoint for the `gpu` cell's queues.
- **Types: `cap Display` and `cap Input`**, as `cap Memory` is, and a
  way to take a two-way Channel out of a message as a `wchan` and an
  `rchan`. The `cap Name` form exists; these are kinds in
  `lang/types.c` and the descriptor, and an import of one capability as
  two records in the runtime.
- **Semantics: handles inside a variant.** A message type that is an
  enum, with a descriptor per variant chosen by the tag, so that each
  kind of message has its own handles. Larger than the system's way and
  not needed while the C side can be laid out to match.

## 2) The Display's ops and its frame event

**Today.** `SYS_OP_DISPLAY_INFO`, `SYS_OP_DISPLAY_MAP` and
`SYS_OP_DISPLAY_PRESENT` (`cell/sys.h`) are not in the sys surface, and
there is no `cap Display` (item 1). `SYS_EVENT_FRAME`, a frame shown,
with when and the screen's period, is dropped by the runtime, which
takes a message, a `TAKEN` and a `CLOSED` and counts every other event
as dropped (`lang/crtsv.c`). The software compositor's clock is that
event.

**Needed.** The kind, the three ops as builtins returning `opt` where
`sv` can refuse, and the frame event as something a coroutine waits on.
The shape that needs no syntax is an `rchan` of a `rec` the runtime
feeds, which `recv` and `select` already take.

**Layer.** Runtime and one capability kind. Not only for the twin: the
Display stays after B2 for the capture without a surface
(docs/m7.md 7).

## 3) The Input's records as events

**Today.** `SYS_EVENT_INPUT`, a `struct sys_input` of 32 bytes, is
dropped as the frame event is, and the Input arrives in a boot message
the language cannot receive (item 1).

**Needed.** `cap Input`, and the records as an `rchan` of a `rec` that
mirrors `struct sys_input`, which the compositor's `select` waits on
beside its clients' channels.

**Layer.** Runtime and one capability kind.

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

## 5) Bit operators

**Today.** The operators are C's without the bit operators, on purpose
(docs/lang.md 2, "Expressions and statements"). The records of
`cell/scene.h` pack fields and flags into words and a colour is
`0xAARRGGBB`, so the twin takes them apart with `/` and `%`; a flag is
tested as `f / FLAG % 2 == 1`, which is wrong when `FLAG` is not a
power of two.

**Needed.** `&`, `|`, `^`, `<<` and `>>` on the integer types, and
what C gets wrong settled: their precedence against `==` (C's
`a & b == c`), a shift by the width or more, which would end the cell
as checked arithmetic does, and `>>` of a signed value. The trial
recommended them on unsigned integers only.

**Layer.** Syntax and semantics.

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

