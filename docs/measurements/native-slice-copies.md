# 2026-12-27, copies of buffers whose elements keep slices, ms

**The service that native G builds opens a project with 500 saves in
321 ms, where it took 553 ms.** The C path's service went from 282 to
186 ms. Almost all of it comes from a resolver that no longer copies the
heads of a project for every save. In native G assigning such a buffer now
takes 43 to 66 % of the time and a push 76 %. A copy generated for each type
gave the open nothing more.

## The open

`tests/record-lookup.py`'s project of 500 saves on 32 files, opened once a
boot. Medians and ranges of nine boots of each service, turn and turn about.

| Service | Before | After | After, with a copy written for `Head` |
|---|---:|---:|---:|
| Native G | 553 (542–556) | 321 (310–331) | 321 (310–328) |
| The C path | 282 (277–295) | 186 (184–193) | |

An earlier round of nine boots had 562 ms before, 338 ms with the
resolver's change alone and 339 ms with all changes. In a round of five the
runtime's change alone went from 557 to 500 ms.

**The resolver.** Each save superseded one head of its file. `candidate` in
[resolver.g](../../src/sys/fs/resolver.g) dropped it by pushing every other
head of the project into a new buffer and assigning that back. The new head
now takes the old one's place. Only a save that supersedes several heads
still rebuilds the buffer. Counted in one open of the native service:

| | Before | After |
|---|---:|---:|
| Slices of 64 bytes copied | 19,750,000 | 2,190,000 |
| Records assigned | 13,000,000 | 2,260,000 |
| Elements in assigned buffers | 6,800,000 | 33,514 |

A replaced head's 64 bytes stay behind the buffer's slices until the
snapshot is built. The snapshot's own facts hold as much for each save.

## The copy

ns an element, the least of twelve runs in four boots, on buffers of 64
elements. A `Head` is 64 bytes with one slice, here of 64 bytes.

| Copy | C path | Native before | Native after | Written for `Head` |
|---|---:|---:|---:|---:|
| `Head`, buffer assigned | 3.5 | 8.6 | 4.7 | 2.8 |
| `Head`, pushed | 4.5 | 14.0 | 10.6 | 8.0 |
| `Head`, buffer copied and each element assigned | 7.7 | 20.2 | 13.9 | 8.1 |
| `Head` with a slice of 8 bytes, buffer assigned | 1.1 | 4.9 | 2.1 | 1.2 |
| Record with four slices, buffer assigned | 9.2 | 25.8 | 14.5 | |
| Record with an array of three, buffer assigned | 9.7 | 34.7 | 22.9 | |

The runtime still reads a table of each type's layout. It now reads it once
for a buffer, then places each element's slices in a loop. A short slice
needs nothing, since its bytes came with the element. When the compiler
builds from source, a push no longer clears an element that the pushed value
then overwrites.

## Not worth its size: a copy for each type

The last column is a copy written by hand for `Head` in the runtime, which is
the best that generated code could do. It saves 2 to 6 ns an element. The
open still copies about 2.3 million elements, so that is at most some 14 ms
of 321, and the open shows no difference. The C path generates such a copy
for each type.

Assigning a local buffer at its last use could take over its stack.
`heads` is a `ref` there, which is the address of the caller's buffer, so its
elements have to end up on the caller's stack. The C path copies there too.

## Code size

Flat native programs in bytes.

| Program | Before | After | |
|---|---:|---:|---:|
| `sys.fs` | 1,040,280 | 1,041,624 | +1,344 |
| Home | 2,414,556 | 2,415,660 | +1,104 |
| Home drawings | 2,603,132 | 2,604,220 | +1,088 |
| `sys.ap` | 454,916 | 455,668 | +752 |

## What is left

In samples of the native service after these changes about half of the time is
in the kernel, as on the C path, and the copy functions have 8 %. The open
calls `app_unpack`, which turns a kept slice into a pointer and a length,
19.6 million times.

## Setup and limits

Mac mini, M4 Pro, macOS 27.0.1, 16 KiB host pages. Headless VMs with
2,048 MiB and 4 CPUs, Linux 7.3.3, 4 KiB guest pages, no nesting. All
services ran under one kernel, Bedrock, init and client. Other work ran on
the Mac, so times under a few ns vary between runs by up to a half. The
counts come from a runtime with counters, just before the last two fixes to
these changes, neither of which changes what this project copies.

The ring, the doorbell, scheduling, faults and mapping are untouched, so
there is no pair of `tests/hello` to measure.

## Run it again

As for [the previous round](native-project-open.md#run-it-again).
