# 2026-12-31, preparing a program from the files it consults, milliseconds and MiB

**Preparing Hello took 3.3 ms where reading the whole tree took 375 ms, with
the same records. Home took 346 ms against 762 ms. A batch of all 381
programs takes as long as before and gives the same results.** A prototype
did this, on a branch of its own. Main still reads the whole tree.

## Setup

| | Commit | What it does |
|---|---|---|
| Before | `c53e96d40` | Parses and declares every file, then binds what a root reaches |
| Prototype | `f46b594a0` | Lists a directory or parses a file when a lookup consults it |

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
of each kind in one VM, each from the start, at a load average of 23 to 29.
Medians and ranges in ms.

| Program | Before | Prototype | First request, before | First, prototype |
|---|---:|---:|---:|---:|
| Hello | 375 (363–385) | 3.3 (2.9–4.2) | 376 | 3.8 |
| Sketch | 397 (385–409) | 39 (38–40) | 391 | 40 |
| The compiler | 684 (661–717) | 270 (263–293) | 678 | 315 |
| Home | 762 (759–779) | 346 (338–368) | 777 | 351 |

Nothing is kept between requests, so an unchanged tree costs the same.
So does an edit in the program's own file: 373, 404, 678 and 794 ms before,
3.4, 45, 272 and 349 ms with the prototype. An earlier run at a load of 61
to 68 had the same ratios with wider ranges.

These leave out the capture of the folder on the Mac, 39 to 168 ms, and its
trip to the VM, about 33 ms.

## Whole command

`python3 tools/native-build.py --jobs 1`, from start to finished binary,
five pairs at a load of 49 to 69. Medians and ranges in ms. Each pair gave
the same bytes.

| Program | Before | Prototype | Pairs won |
|---|---:|---:|---:|
| Hello | 946 (894–1,036) | 474 (459–486) | 5 of 5 |
| Sketch | 1,292 (1,237–3,266) | 821 (814–997) | 5 of 5 |
| The compiler | 3,214 (3,176–4,213) | 2,798 (2,678–8,372) | 3 of 5 |
| Home | 4,098 (4,054–4,410) | 3,533 (3,492–3,790) | 5 of 5 |
| All 381, six jobs, three pairs | 19,650 (19,590–26,530) | 18,170 (17,570–34,260) | 2 of 3 |

The compiler cell dominates all but the small programs. The full batch is
within the noise, since it reads every file either way.

## Memory

The least VM in which the test cell prepares the program, in steps of 16 MiB.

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

Three rounds at a load of 29 to 39. Medians in ms, in the guest and then
from sending the tree to receiving the records.

| Tree | Before | Hello, prototype | Home, prototype |
|---|---|---:|---:|
| `src/`, 7.8 MB | Hello 365 · 391, Home 765 · 795 | 3.5 · 32 | 351 · 385 |
| 1.9 MB more | `more than 3145728 tokens` | 4.3 · 37 | 350 · 389 |
| 6.1 MB more | The same | 4.9 · 54 | 351 · 402 |
| 12.2 MB more | The same | 6.2 · 74 | 363 · 438 |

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

## Ceilings left

- The capture: 20 MiB of framed source, and a copy of all of it.
- One unit, for what a batch reads: 3,145,728 tokens, 12 MiB of source and
  65,535 definitions with variants. `/batch` starts a new one for a program
  that does not fit in the rest. One program past it is refused.
- The compiler cell takes 16,384 source objects and 8 MiB of records for one
  program, as before.
