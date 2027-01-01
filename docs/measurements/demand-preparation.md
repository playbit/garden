# 2026-12-31, preparing a program from the files it consults, milliseconds and MiB

**Preparing Hello took 2.7 ms where reading the whole tree took 377 ms, with
the same records. Home took 336 ms against 780 ms. A batch of all 381
programs takes about as long as before and gives the same results.** A prototype
did this, on a branch of its own. Main still reads the whole tree.

## Setup

| | Commit | What it does |
|---|---|---|
| Before | `c53e96d40` | Parses and declares every file, then binds what a root reaches |
| Prototype | `3981338c2` | Lists a directory or parses a file when a lookup consults it |

The prototype is on
[`claude/garden-pr-1073-experiment-a-61f272`](https://github.com/playbit/garden/compare/c53e96d40...claude/garden-pr-1073-experiment-a-61f272),
with [the scripts and raw results](https://github.com/playbit/garden/tree/claude/garden-pr-1073-experiment-a-61f272/tools/namespace-loading).
The native compiler of `c53e96d40` built both. Both read the `src/` of
`c53e96d40`, framed once and sent to the VM: 7.76 MB. They share the
compiler cell, page and objects.

An Apple M5 Max (18 logical CPUs, macOS 27.2, 16 KiB pages). EL0, Linux
7.3.3 with 4 KiB pages, no nesting or network, and an empty disk for each
VM. Runs alternate between the two. Other builds ran on the Mac, so each
table gives its load average.

## What is read

| Program | Directories listed | Files | Source bytes | Tokens | Definitions |
|---|---:|---:|---:|---:|---:|
| Hello | 2 | 2 | 14,051 | 1,399 | 74 |
| Sketch | 8 | 29 | 529,311 | 103,736 | 1,347 |
| The compiler | 8 | 52 | 1,909,298 | 452,788 | 2,308 |
| Home | 31 | 205 | 2,820,852 | 603,949 | 7,218 |
| All 381 | 61 | 718 | 7,729,520 | 1,724,931 | 15,327 |
| Any of them, before | | 718 or more | 7.7 MB | 1.7 million | 15,327 or more |

Every token that is read stays until the batch ends, so these are peaks too.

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

These leave out the capture of the folder on the Mac, 39 to 168 ms, and its
trip to the VM, about 33 ms.

## Whole command

`python3 tools/native-build.py --jobs 1`, from start to finished binary,
five pairs at a load of 17 to 31. Medians and ranges in ms. Each pair gave
the same bytes.

| Program | Before | Prototype | Pairs won |
|---|---:|---:|---:|
| Hello | 812 (744–882) | 405 (326–603) | 5 of 5 |
| Sketch | 1,011 (914–1,119) | 604 (549–630) | 5 of 5 |
| The compiler | 2,414 (2,275–2,467) | 1,970 (1,920–2,264) | 5 of 5 |
| Home | 3,028 (3,005–3,165) | 2,536 (2,481–2,720) | 5 of 5 |
| All 381, six jobs, three pairs | 15,980 (15,650–16,400) | 15,350 (15,290–15,400) | 3 of 3 |

The compiler cell dominates all but the small programs. The full batch reads
every file either way. Its 4% came out within the noise of an earlier, busier
run, so do not count on it.

## Memory

The least VM in which the test cell prepares the program, in steps of 16 MiB.
Two runs gave the same.

| Tree and program | Before | Prototype |
|---|---:|---:|
| A prelude and an empty `main` | 144 | 192 |
| Hello | 336 | 224 |
| Sketch | 336 | 224 |
| The compiler | 352 | 272 |
| Home | 368 | 304 |
| These four at once | 368 | 352 |

The empty program needs more. The prototype sizes its tables for the limits
of a unit, and the whole-tree reader for the project.

## With files that the program does not use

Three rounds at a load of 18 to 35. Medians in ms, in the guest and then
from sending the tree to receiving the records.

| Tree | Before | Hello, prototype | Home, prototype |
|---|---|---:|---:|
| `src/`, 7.8 MB | Hello 384 · 412, Home 800 · 838 | 3.7 · 43 | 355 · 395 |
| 1.9 MB more | `more than 3145728 tokens` | 5.3 · 61 | 353 · 407 |
| 6.1 MB more | The same | 6.1 · 75 | 367 · 439 |
| 12.2 MB more | The same | 7.9 · 99 | 364 · 473 |

What still grows is the trip of the frames and the index of their paths.

## One unit, or syntax of each file

The prototype adds each file's tokens and nodes to one unit, so a number
never changes once it is given. The other design keeps each file's own
numbers. Its risk is that a node field could mean a token in one place and a
node in another, so that a file's syntax could not be moved.

It can. `tests/compiler/local.py` parses 723 files of `src/` alone, moves
each into a unit and compares it with the unit parsed whole: 1,732,202
tokens and 1,215,562 nodes, 0 wrong. Each field of each node kind has one
meaning. Moving took 55 to 59 ms and lexing and parsing 344 to 377 ms.

So one unit now does not rule out kept syntax later. Separate numbers would
touch about 490 places that index tokens or nodes, and would save time only
in a cell that outlives a request.

## Walking again

A definition is walked again when it led to unread files. Made for the worst
case, one of each. Medians of five in ms from sending the tree
to receiving the records.

| `main` | Before | One file at a time | Prototype |
|---|---:|---:|---:|
| Names 1,000 files | 31 | 16,360 | 24 |
| 8,000 calls, whose type is an alias through 200 files | 18 | 5,785 | 47 |
| 4,000 calls, whose type leads to 1,000 types and ten files | 13 | 31,200 | 33 |

The middle column is single runs of earlier commits of the prototype. A
stress run found the first and a review the others.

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
  65,535 definitions with variants. `/batch` starts a new one for a program
  that does not fit in the rest. One program past it is refused.
- The compiler cell takes 16,384 source objects and 8 MiB of records for one
  program, as before.
