# 2026-12-31, preparing a program from the files it consults, milliseconds and MiB

**Preparing Hello took 2.7 ms where reading the whole tree took 377 ms, with
the same records. Home took 336 ms against 780 ms. A batch of all 381
programs takes about as long as before and gives the same binaries.** A prototype
did this, on a branch of its own. Main still reads the whole tree.

## Setup

| | Commit | What it does |
|---|---|---|
| Before | `c53e96d40` | Parses and declares every file, then binds what a root reaches |
| Prototype | `3981338c2` | Indexes every path, and parses a file when a lookup consults it |

The prototype is on
[`claude/garden-pr-1073-experiment-a-61f272`](https://github.com/playbit/garden/compare/main...claude/garden-pr-1073-experiment-a-61f272),
with [the scripts and raw results](https://github.com/playbit/garden/tree/9a2719f732f33e9b6cd573ba0feacfa43bfb0576/tools/namespace-loading).
The native compiler of `c53e96d40` built both. Both read the `src/` of
`c53e96d40`, framed once and sent to the VM: 7.76 MB. They share the
compiler cell, page and objects.

An Apple M5 Max (18 logical CPUs, macOS 27.2, 16 KiB pages). EL0, Linux
7.3.3 with 4 KiB pages, no nesting or network, and an empty disk for each
VM. Preparation ran in 2 vCPUs and 4,096 MiB, a whole command in one vCPU and
2,048 MiB, and the full batch in 6 vCPUs and 12,288 MiB. Runs alternate
between the two. Other builds ran on the Mac, so each time has its load
average.

## What is read

| Program | Directories listed | Files | Source bytes | Tokens | Definitions |
|---|---:|---:|---:|---:|---:|
| Hello | 2 | 2 | 14,051 | 1,399 | 74 |
| Sketch | 8 | 29 | 529,311 | 103,736 | 1,347 |
| The compiler | 8 | 52 | 1,909,298 | 452,788 | 2,308 |
| Home | 31 | 205 | 2,820,852 | 603,949 | 7,218 |
| All 381 | 61 | 718 | 7,729,520 | 1,724,931 | 15,327 |
| Any of them, before | | 721 | 7,742,826 | 1.7 million | 15,327 or more |

Every token stays until the unit ends, so these are peaks too. A directory is
listed from the index of the frames. That costs less than a real listing,
which these times do not include.

## Time to prepare

In the guest, from the framed tree to the finished records. Five requests
of each kind in one VM, each from the start, at a load average of 20 to 39.
Medians and ranges in ms.

| Program | Before | Prototype | First request, before | First, prototype |
|---|---:|---:|---:|---:|
| Hello | 377 (359–389) | 2.7 (2.5–3.5) | 382 | 4.4 |
| Sketch | 405 (384–415) | 36 (36–39) | 384 | 39 |
| The compiler | 664 (653–714) | 264 (253–274) | 668 | 257 |
| Home | 780 (773–792) | 336 (318–338) | 750 | 330 |

Nothing is kept between requests, so an unchanged tree costs the same.
So does an edit in the program's own file: 381, 399, 675 and 785 ms before,
2.8, 37, 266 and 327 ms with the prototype.

These leave out the capture of the folder on the Mac, 26 to 39 ms once the
files are cached and 187 ms the first time, and its
trip to the VM, about 33 ms.

## Whole command

`python3 tools/native-build.py --jobs 1`, from start to finished binary,
five pairs at a load of 17 to 31, and three at 15 to 26 for the full batch.
Medians and ranges in ms. Each pair gave the same bytes.

| Program | Before | Prototype | Pairs won |
|---|---:|---:|---:|
| Hello | 812 (744–882) | 405 (326–603) | 5 of 5 |
| Sketch | 1,011 (914–1,119) | 604 (549–630) | 5 of 5 |
| The compiler | 2,414 (2,275–2,467) | 1,970 (1,920–2,264) | 5 of 5 |
| Home | 3,028 (3,005–3,165) | 2,536 (2,481–2,720) | 5 of 5 |
| All 381, six jobs, three pairs | 15,980 (15,650–16,400) | 15,350 (15,290–15,400) | 3 of 3 |

The compiler cell dominates all but the small programs. The full batch reads
all but three files either way. Its 4% came out within the noise of an earlier, busier
run, so do not count on it.

## Memory

The least VM in which the test cell prepares the program, in steps of 8 MiB,
measured on January 1 at a load of 60 to 90. Two runs gave the same.

| Tree and program | Before | Prototype |
|---|---:|---:|
| A prelude and an empty `main` | 104 | 184 |
| Hello | 328 | 216 |
| Sketch | 336 | 224 |
| The compiler | 352 | 272 |
| Home | 360 | 296 |
| These four at once | 368 | 344 |
| The compiler, in a tree of its own files alone | 184 | 240 |

**The small trees need 56 and 80 MiB more.** The prototype sizes its tables for
the limits of a unit, and the whole-tree reader for the project. The raw
results on the branch say 144 and 192 MiB for the first row. That script never
tried less than 144 MiB.

## With files that the program does not use

The added files are copies of `src/sys` under names that nothing uses. Three
rounds at a load of 15 to 35. Medians in ms, in the guest and then from
sending the tree to receiving the records.

| Tree | Hello, before | Home, before | Hello, prototype | Home, prototype |
|---|---:|---:|---:|---:|
| `src/`, 7.8 MB | 399 · 432 | 808 · 841 | 4.2 · 35 | 357 · 393 |
| 2 MB more | 510 · 546 | 910 · 951 | 4.4 · 42 | 348 · 393 |
| 4 MB more | 628 · 672 | 1,119 · 1,172 | 5.4 · 54 | 363 · 414 |
| 6 MB more | Refused | Refused | 5.5 · 60 | 358 · 419 |
| 12 MB more | Refused | Refused | 8.8 · 86 | 357 · 436 |

The whole-tree reader refuses more than 12 MiB of source or 3,145,728 tokens,
whatever the program. In the prototype the trip of the frames and the index of
their paths still grow. The fastest of each is in the raw results.

## One unit, or syntax of each file

The prototype adds each file's tokens and nodes to one unit, so a number
never changes once it is given. The other design keeps each file's own
numbers. Its risk is that a node field could mean a token in one place and a
node in another, so that a file's syntax could not be moved.

It can. `tests/compiler/local.py` parses each file of the prototype's own
`src/` alone, moves it into a unit and compares that with the unit parsed
whole: 724 files, 1,734,063 tokens and 1,216,907 nodes, 0 wrong. Each field of
each node kind has one meaning. Moving took 43 to 44 ms, and lexing and parsing
273 to 275 ms.

So one unit now does not rule out kept syntax later. Separate numbers would
touch about 490 places that index tokens or nodes, by a text search. It would
save time only in a cell that outlives a request.

## Walking again

A definition is walked again when it led to unread files. Made for the worst
case, one of each. Medians of five in ms from sending the tree to receiving
the records, at a load of 18 to 35.

| `main` | Before | One file at a time | Prototype |
|---|---:|---:|---:|
| Names 1,000 files | 31 | 16,360 | 24 |
| 8,000 calls, whose type is an alias through 200 files | 18 | 5,785 | 47 |
| 4,000 calls, whose type leads to 1,000 types and ten files | 13 | 31,200 | 33 |

**The last two are about 2.5 times slower than before**, since each step of a
chain walks the types again. The middle column is single runs of earlier
commits of the prototype. A stress run found the first and a review the others.

## What a person sees differently

- A file that the program does not consult can be broken. Nothing says so.
- Of several broken files, the program reports the first that it consults.
- A `.g` path that is no namespace, such as `my-game.g`, is passed over.
  The whole-tree reader refused every program.
- A directory whose `.g` files are all empty is a namespace, as in C. The
  whole-tree reader missed it.
- In `type Q A B = cap Memory B`, B is the type's own parameter, as in C. The
  whole-tree reader took an outer type `B` for it. No program in `src/` does
  this.

## Ceilings left

- The capture: 20 MiB of framed source, and a copy of all of it.
- A one-field literal such as `{ size = 1 }` may be an assignment until its
  type is known, so `size` is looked up. A broken file around it then refuses
  the program.
- One unit, for what a batch reads: 3,145,728 tokens, 12 MiB of source and
  65,535 definitions with variants, and as many nodes as tokens. `/batch`
  starts a new one for a program that does not fit in the rest. If that fills
  too, it tries once more and reads no file on a guess. Then it refuses.
- The compiler cell takes 16,384 source objects, 1,024 namespaces and 8 MiB of
  records for one program, as before.
