# 2026-12-26, changing a program's constants with controls, ms and bytes

**A changed draft has its checked values in 7 ms and a new draft is on screen in
0.27 s.** Nothing grows over 41 edits and drafts. The controls add 17,592
bytes to an editor.

| From | To | Median | p95 | Longest |
|---|---|--:|--:|--:|
| A frame in which **+** changed the draft | the compiler's answer is taken | 6.6 ms | 10.8 ms | 14.1 ms |
| **Try** | the draft runs | 205 ms | 232 ms | 237 ms |
| **Try**, sent from the Mac | its larger text is in the scene | 272 ms | 294 ms | 310 ms |

Three runs of 40 on the [example reader](../../src/tests/source_controls.g),
37 lines of G with three controls. Median and p95 are the middle run's,
the longest is of all 120. The last row includes the agent port and a poll
of the scene tree.

Of a draft's start the compiler takes 100 ms: 11 to parse, 47 to check,
41 to generate code and 1 to link, for 366,032 bytes. The rest is the
gateway, Source and init. About 1.4 ms of a press is the
[compiler's program](constant-check.md). The editor draws its own frame
first.

## What it takes

| | |
|---|--:|
| Editor and host without the controls | 450,940 bytes |
| With them | 468,532 bytes, 28 stacks of 64 |
| The compiler's check, its own binary | 1,062,812 bytes, 63 stacks |
| Editor's memory after 1, 10, 20, 30 and 40 edits | 49.2 MiB each |
| Source's memory, the same edits | 230.0 MiB each |
| Source's memory after its first review of an update | 792.0 MiB |
| G in [the controls](../../src/sys/text_editor/controls.g) | 224 lines |
| G in [the check](../../src/sys/compiler/constants.g) | 121 lines |

Memory is what `garden cells` charges a cell's share. Lines leave out
comments and blank ones.

These runs had a VM of 4 GiB. After a review 100 MiB of Source's share
was left in one of 2 GiB, too little to compile the next draft. Reviews
have [given that memory back](project-review-memory.md) since, and the
test has passed in 2 GiB.

## In Home

An M5 Max, installed Garden in 2 GiB, `app.g` of a new project, from the
press on **Open** to the controls or text in the scene. Seven openings of
each after the first.

| | |
|---|--:|
| The first G file, which builds the check | 0.92 s |
| Later ones, median | 83 ms, longest 89 |
| Another file, without the check, median | 43 ms, longest 49 |
| Later ones when Home asks Source each time | 206 ms, longest 218 |

| Bytes | Before | With the controls |
|---|--:|--:|
| Text editor, 24 stacks of 64 | 377,132 | 403,228 |
| Home's starter | 89,244 | 92,172 |
| Home | 2,741,644 | 2,749,812 |

**The check is not one of the desktop's own programs.** The native compiler
checks a root and all programs it names as one unit, then of at most 4,096
functions. The desktop had 4,002. With the check it had 4,682 and was
refused, and with that limit doubled the installed root was refused for more
than 16 entries. So Home has the check prepared by its source hash.

## What else could change a preference

| | One place to change | A person's expression and comments | Effect seen | Cost |
|---|---|---|--:|---|
| **Constants, checked, then a new draft** | the source | kept | 0.27 s | 17 KB, and the check's binary |
| [Text document that the program reads](home-constants.md) | a document beside the source | no expressions | 0.06 to 0.07 s, from a save | a parser and domain checks in each program |
| [Constants that the program reads while running](home-constants.md) | a file of constants only | kept | 0.08 s, from a save | 168,608 bytes in Home, and a check's binary of 1,174,624 |
| Replace text with no check | the source | lost when a guess is wrong | 0.27 s | no compiler, and no value for an expression |
| Source folds the constants in a review | the source | kept | not built | a request to Source for each key |

The second and third rows are the linked trials, on an M5 Max, with the
program already running. They time a save to the scene. The others are
this example on an M4 Pro, where **Try** builds and starts a program.

A document is still right for what changes while a program runs, such as
the Clock's offset. Constants fit what a person sets now and then and
wants beside the code that uses it.

## Setup

Garden at `cd617556f`, Apple M4 Pro Mac mini with 48 GiB, macOS 27.2,
16 KiB host pages, no nesting. Garden Linux 7.3.3 with 4 KiB pages, four vCPUs, 4,096 MiB, an
incognito store and no window. The one-minute load was 13 at the start on
a shared Mac. The memory and compiler rows are from an M5 Max at a load
of about 25. Sizes and lines are of `5aa3a5b46`, which changed who may edit
the draft. Turn about at a load near 45, three runs of 30 each, the change
made no difference: 11.9 to 12.4 ms before and 10.4 to 12.6 ms after for
the first row. Run `tests/source-controls.py --time 40`
([recipe](../running.md#changing-a-programs-constants)).
