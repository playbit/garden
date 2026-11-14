# 2026-11-13, lang A8c, the read of a persistent root's entry with its schema

A persistent root's entry holds the root's schema since A8c (docs/lang.md
3, "A type that changed"; docs/store.md, "A persistent root's entry" and
"A persistent root's schema"). A start reads an entry whose schema hash
is the program's as A8a did, and walks any other with `lib/schema.c`:
the entry's schema parsed and compared with the program's, the value
checked by it, converted into the root and checked by the program's own
check; an entry with fields the program lacks has them kept in a Memory
object while the cell runs. The usual machine (README.md): the Garden
image under Virtualization.framework with nested virtualization, our
kernel with 4 KiB pages; `CNTFRQ_EL0` is 24 MHz, so one tick is 41.7 ns.

## Method

`tests.userold`, a root `User` of `name bound 32 byte, age int`, and
`tests.user`, its later form, `age int deprecated` and `born int, email
bound 32 byte` after it. The C `lang build` emits for each was changed
for the measurement alone, not committed: the call of `g_root_read` for
the root `user` in `g_roots_load` timed with `CNTVCT_EL0`, the first call
by itself and then the same call repeated, 1,000 times, or 100 where each
call makes a Memory object, and the mean printed before `main`. The
images were linked with the runtime's objects as `make` links an app and
run under one path, `_build/user.bin`, so that they share the table.
A8a's runtime is `tests.userold` built by `lang` at 82a4623, main before
A8c, whose entry is version 1. A8a's and A8c's read of an entry of the
program's own schema were booted turn and turn about, each on a store
image of its own, in one sitting; the walks after, in the same sitting,
each sample on a store made fresh for it.

## The read of one root's entry at a start

| Entry | first read | each after, warm | boots |
|---|---|---|---|
| the program's own schema, A8a's runtime (82a4623) | 2.21 to 2.38 µs | 31.9 to 33.7 ns | 5 |
| the program's own schema, A8c | 2.13 to 2.50 µs | 31.2 to 43.2 ns, 32.8 the median | 5 |
| an earlier form, walked (`tests.user` on `tests.userold`'s) | 15.4 to 15.8 µs | 308 to 326 ns | 3 |
| a later form, walked, its fields kept (`tests.userold` on `tests.user`'s) | 136 to 141 µs | 128 to 129 µs | 3 |

What to take from it:

- An entry of the program's own schema costs what it did: one
  comparison of 32 bytes, the check and the copy. The schema in the
  entry is not read on that path. The one warm sample of 43.2 ns was a
  single boot of five; the other four are within A8a's range.
- The first read is mostly first touches of pages: of the store's
  mapping on both paths, and on the walk of the runtime's three parsed
  schemas, its `.bss`, which a start that walks touches for the first
  time. The walk itself, warm, is a tenth of a microsecond per field or
  so: SHA-256 of the entry's schema, two parses, the comparison, the
  check by schema, the conversion and the program's check, for a record
  of four fields.
- A later form's entry costs 0.13 ms, nearly all of it the `MEM_CREATE`
  and `MEM_MAP` of the Memory object its unknown fields are kept in, two
  exits to `sv` at about 32 µs each under nested virtualization and the
  mapping of its page (docs/measurements/README.md, the round trip). It
  is paid once per such root per start.

The whole run of each image, its start, a commit with `SYNC` and its
lines, stayed 13 to 16 ms of `sv`'s wall time, as `tests.counter`'s was
(docs/lang_plan.md A8a).

## What changed elsewhere

Nothing on the cell-to-`sv` path, which the change does not touch:
`tests/hello` printed 31,824 ns a synchronous round trip and 33 ns a
batched op on this build. Every image
links the runtime's objects whole, `lib/schema.c`'s among them, as it
links `lib/kvts.c` whether it syncs or not: `tests/hello.bin` is 124,512
bytes, 12,608 more than without it.

Not measured: the commit of a root whose entry keeps fields, which
converts the root over them and checks the whole by its schema before it
writes; a root of more fields than four.
