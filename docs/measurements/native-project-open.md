# 2026-12-27, where the native filesystem service's time went, ms

**The service that native G builds opens a project with 500 saves in
515 ms, where it took 2,029 ms.** The C path's service takes 251 ms, from
288 ms. Native G took seven times as long as the C path and now takes twice
as long.

## Each change

`tests/record-lookup.py`'s project of 500 saves on 32 files, in ms. Each boot
opens it once. Medians and ranges of nine boots of each service, turn and
turn about. Each row has the changes above it too.

| Service | Open |
|---|---:|
| Native G, before | 2,029 (1,750–2,675) |
| An assigned buffer reuses its slice space | 1,396 (1,252–1,459) |
| Small copies without a call | 983 (922–1,026) |
| A dependency is looked for beside the last one | 628 (578–660) |
| Layouts lead straight to their slices | 515 (476–551) |
| The C path, before | 288 (251–302) |
| The C path, with the third change | 251 (229–260) |

## Where the time was

The stated guess was a large private copy of values that grow with the saves.
It was wrong. A service with counters in its runtime made 3,037 calls of
`app_fill` in the whole open and moved 4 MB with them. The profile is of
samples of the program counter and its callers, 3,341 of them in one open
after the first change.

**Assigned buffers.** Replaying a save drops a superseded revision with
`heads = keep`, where `heads` is a buffer of records that keep slices. Native
G copied the elements and put what their slices hold behind what the old
elements had held. The C path starts that half of the
[data stack](../stacks.md) again. So 469,992 assignments took 0.79 of the
service's 4.3 s with counters, mostly on fresh pages. A long run of them also
ran a cell out of memory: `live_lifetimes` puts 1.1 GiB of slices in each of
two buffers in 100 turns and faulted.

**Small copies.** Native G passed each record argument through `memmove`,
which finds out whether the ranges overlap and then calls `memcpy`. Those two
took 43 % of the samples, most of them for two 32-byte stamps that were then
compared. The compiler now emits the loads and stores for a constant
size of 8 or 16 to 64 bytes. That costs [code size](#code-size).

**Looking for dependencies.** The open compared 125,374,249 stamps to find
the groups of 374,749 dependencies, from the first group each time. A branch
adds a group for its entry after each save, so dependency *i* was near group
2*i* and the check of slot *i* missed. This cost both compilers. The search
now starts at the last match.

**Copied elements.** The runtime copies the slices of each element of such a
buffer by walking a table of its type's layout. The table named every field,
and a revision's one slice is inside a nested record. The compiler now leaves
out fields without slices and names a nested record's only slice in its place.

## Code size

Flat native programs in bytes, before and with all four changes. In `sys.fs`
the inline copies are 20,784 of the 21,152 bytes.

| Program | Before | After | |
|---|---:|---:|---:|
| `sys.fs` | 1,018,824 | 1,039,976 | +2.1 % |
| Home | 2,390,108 | 2,414,556 | +1.0 % |
| Home drawings | 2,573,852 | 2,603,132 | +1.1 % |
| `sys.ap` | 451,268 | 454,916 | +0.8 % |

## What is left

The samples of the 0.6 s before the last change were 29 % in that walk, 18 %
in `memcpy`, 15 % in calls to Bedrock and 7 % in placing a slice. The C path
generates a copy for each type instead. That would be the next step for
native G, and it costs code for each type. Keeping the walk's state in
locals instead of its stack made the open 4 % slower, so it was dropped.

`heads = keep` could also take over the stack of `keep`, which dies there.
That was not tried.

## Setup and limits

Mac mini, M4 Pro, macOS 27.0.1, 16 KiB host pages. Headless VMs with
2,048 MiB and 4 CPUs, Linux 7.3.3, 4 KiB guest pages, no nesting. *Before*
is the head of [warm pages in both halves](held-stack-reuse.md), whose
1,858 ms is the same service under less load. All services ran under one
kernel, Bedrock, init and client. Other work ran on the Mac, so the ranges
are wide. The counters and samples come from a second Mac mini of the same
model.

`tests/hello` and the C runtime are the same bytes before and after, and so
is the native `hello`. There is no pair to measure.

## Run it again

```sh
python3 -B tests/record-lookup.py
python3 -B tests/compiler/build.py sys.fs.main
```

The first times the C path's service. For the native one, boot
`_build/native/programs/sys.fs.main.bin` in the place of `/apps/fs.g.bin`
with the words and the client that the script's `project` uses.
