# 2026-12-29, forgetting compiler results at a restart, 4.4 s per boot

Study 1 of [making build results disposable](../source_plan.md#making-build-results-disposable).
One edit trace ran with today's persistent cache, with results reused only
inside the boot that made them, and with that plus selections kept by name.

- **Forgetting costs six jobs per boot in this trace**, 8 in place of 2. That
  is a median 4.4 s of waiting, spread over five program starts.
- **Forgetting also loses a program.** An Album made in a draft and kept
  starts its encoder today after the draft is gone. With reuse confined to
  the boot it does not, since nothing holds the source to build it from.
- **Keeping the selection with its child fixes that** and saves one of the six
  jobs. Two more belong to the saved drawing, which also deserves keeping.

## Setup

Apple M4 Pro (14 CPUs, 48 GiB), macOS 27.0.1, 16 KiB host pages.
Virtualization.framework, four vCPUs, 2 GiB RAM, Linux 7.3.3 with 4 KiB guest
pages, EL0 cells, no nesting. Main at `025d20d3a` with this change's test
tools. The network and the Linux compiler service were off.

Each trial cloned one installed desktop and ran the
[trace](../../tests/compiler/reuse.py). Five rounds took the three policies in
rotating order. All 15 trials completed. The Mac was shared, with a load of 8
(4 to 13).

[A test-only copy of init](../../tests/fixtures/build-reuse.h) holds the policy.
It can only turn a cache hit into a miss, at the three places where a request
can lead to a compiler job. The installation key, authentication of rows,
service approval and collection were init's own.

| Policy | A result may be used if |
|---|---|
| `persistent` | Its row authenticates, as today |
| `boot` | This boot made it |
| `kept` | This boot made it, or a running program asks for its child and the child belongs to a kept selection |

**Assumptions about retention.** No table of a named selection exists yet.
The fixture takes the closure of each binary that a `keep/` pin or the booted
slot names, and finds the edges in the compiler rows of the running toolchain.
So it needs the key, rows and compiler that made the choice, and a collection
would take its children from it. A request by source never uses a kept selection. The trace keeps Sketch and both Albums.

As a control, two trials with the shipped init built the same programs at
every step as `persistent`. They took 10.3 and 10.6 s, then 6.0 and 6.1 s in
each later boot of the table below.

## Jobs and time

Steps after Home was on screen. Median (range) of five trials.

| Boot | Policy | Jobs | Waiting, s | CPU of the VM, s |
|---|---|---:|---:|---:|
| 1, nothing built | persistent | 8 | 10.22 (9.76 to 10.80) | 10.31 (9.74 to 10.94) |
| | boot | 8 | 10.34 (10.08 to 11.97) | 10.47 (10.13 to 11.87) |
| | kept | 8 | 10.33 (9.73 to 10.81) | 10.37 (9.65 to 10.99) |
| 2 | persistent | 2 | 5.92 (5.76 to 6.07) | 5.87 (5.69 to 5.98) |
| | boot | 8 | 10.37 (10.27 to 10.62) | 10.45 (10.30 to 10.78) |
| | kept | 7 | 9.12 (8.60 to 9.84) | 9.17 (8.61 to 9.87) |
| 3 | persistent | 2 | 6.00 (5.69 to 6.21) | 5.96 (5.56 to 6.19) |
| | boot | 8 | 10.39 (10.25 to 10.76) | 10.42 (10.23 to 10.83) |
| | kept | 7 | 9.15 (8.72 to 9.79) | 9.20 (8.68 to 9.81) |

Job counts were the same in every trial. Extra waiting, paired by round:

| | Boot 2, s | Boot 3, s |
|---|---:|---:|
| `boot` over `persistent` | 4.35 (4.28 to 4.73) | 4.39 (4.04 to 4.88) |
| `kept` over `persistent` | 3.07 (2.69 to 3.77) | 3.15 (2.73 to 3.79) |
| `boot` over `kept` | 1.22 (0.54 to 2.02) | 1.24 (0.54 to 2.04) |

Programs answered without a job, per boot after the first:

| Policy | Repeated in this boot | From a kept selection | From an earlier boot |
|---|---:|---:|---:|
| persistent | 3 | 0 | 7 |
| boot | 4 | 0 | 0 |
| kept | 3 | 2 | 0 |

## Each step after a restart

Boots 2 and 3 together, ten samples. Jobs · median ms (range) · CPU ms. Time
runs from the command or key press to the first text or drawing of that
program, or its first printed line.

| Step | persistent | boot | kept |
|---|---|---|---|
| Boot to Home's files | 0 · 831 (793 to 948) · 659 | 0 · 847 (831 to 899) · 658 | 0 · 846 (786 to 938) · 675 |
| Open a saved drawing in Home | 0 · 95 (86 to 123) · 87 | 2 · 605 (590 to 670) · 639 | 2 · 621 (573 to 676) · 660 |
| **Reopen exact Sketch** | 0 · 101 (68 to 112) · 108 | 0 · 97 (79 to 111) · 103 | 0 · 99 (85 to 116) · 103 |
| **Reopen exact Album, which starts a child** | 0 · 27 (21 to 28) · 10 | 1 · 1399 (1361 to 1447) · 1403 | 0 · 27 (17 to 30) · 9 |
| Request Sketch by source | 0 · 476 (466 to 513) · 456 | 1 · 1460 (1448 to 1521) · 1451 | 1 · 1445 (1380 to 1601) · 1432 |
| Request Album by source | 0 · 408 (394 to 433) · 399 | 1 · 1169 (1148 to 1222) · 1172 | 1 · 1211 (1123 to 1300) · 1212 |
| Request the preview by source | 0 · 412 (394 to 433) · 403 | 1 · 1164 (1156 to 1207) · 1165 | 1 · 1212 (1107 to 1277) · 1210 |
| Run Sketch after an edit | 1 · 1699 (1600 to 1768) · 1726 | 1 · 1703 (1670 to 1776) · 1726 | 1 · 1735 (1601 to 1892) · 1768 |
| Run the preview after an edit | 1 · 1132 (1088 to 1184) · 1131 | 1 · 1148 (1126 to 1196) · 1146 | 1 · 1161 (1100 to 1264) · 1160 |
| Sketch again | 0 · 461 (441 to 500) · 450 | 0 · 468 (457 to 481) · 466 | 0 · 481 (434 to 508) · 467 |
| The preview again | 0 · 410 (394 to 440) · 401 | 0 · 421 (410 to 432) · 408 | 0 · 425 (394 to 456) · 416 |
| Sketch after an unrelated edit | 0 · 730 (690 to 755) · 730 | 0 · 749 (721 to 794) · 763 | 0 · 751 (694 to 799) · 765 |

- **A hit by source is not free.** Resolving and checking it takes about 0.4 s
  and a job adds 0.75 to 1.0 s. An exact start skips both.
- An unrelated edit caused no job and the same binary under every policy.
- Home's own programs caused no request to init's cache at any boot. The slot
  names them. Building its 14 programs took 9.7 s (9.1 to 10.0) and 9.8 s of
  CPU (9.2 to 10.2) in three installs.

## What still opens

After the trace, each trial changed Album's encoder in a draft, ran that
Album, kept its exact binary, aborted the draft and restarted. The compiler,
Source and key were present. Five trials of each policy agreed.

| Policy | Start the kept Album |
|---|---|
| persistent | Opens, 27 ms (19 to 28) |
| kept | Opens, 23 ms (20 to 27) |
| boot | **Fails** after 16.0 s (15.7 to 18.7). "no checked local program has the requested code hash" |

Source holds the code of a program that some tree reaches. Once the draft is
gone only the compiled encoder is left. The wait is [Source](../../apps/source.c)
looking for a bare code hash in main, then in every open session, then in every
commit. It gives up after 29 s. The first run of the draft Album also took 12 s
that way under every policy, with two jobs, since other sessions came first by
name. So with more history, a child whose source still exists in an old commit
could fail too. I did not run that.

Then the disks booted with `buildport=0`, which takes away the compiler and the
key. Init answers before it looks in the cache, so these boots show what today's
cache gives there and cannot tell the policies apart.

| Attempt with no compiler | Result |
|---|---|
| Boot the installed desktop | Opens |
| Open the saved drawing in Home | "The saved program is unavailable." |
| Start exact Sketch, on a packaged line | Opens in about 0.1 s |
| Start exact Album, on a packaged line | Starts, but its encoder does not |

The missing programs are on the disk. Without the key init cannot authenticate
the row that leads to them. An installed desktop without a compiler also starts
nothing through its gateway, hence the packaged line.

## Memory and storage

| | persistent | boot | kept |
|---|---:|---:|---:|
| VM peak before the edits of boots 2 and 3, MiB | 547 (544 to 581) | 583 (577 to 590) | 580 (569 to 589) |
| VM peak over boot 3, MiB | 699 (698 to 701) | 709 (707 to 714) | 708 (703 to 712) |
| Largest cell to end in boot 2, MiB | 79 (79 to 80) | 84 (84 to 84) | 84 (84 to 84) |
| Largest cell to end in boot 3, MiB | 140 (140 to 140) | 144 (144 to 144) | 144 (144 to 144) |

Forgetting raises the peak by about 35 MiB until the first edit, which needs a
compiler anyway.

The fixture stores every result as init does, so the disks are alike: 112 MiB of
blocks after three boots, from 45. The policies differ in what is worth keeping:

| Binaries | Count | Bytes |
|---|---:|---:|
| The installed desktop, named by the slot | 18 | 9,452,810 |
| All results of the trace and the draft | 14 | 3,226,040 |
| The last Sketch, and both Albums with their encoders | 5 | 779,860 |
| The two programs of the saved drawing | 2 | 867,112 |

`garden collect` left four results besides the desktop, 669,400 bytes: the last
Sketch, both Albums and the last preview, which `garden run` pins by its label.
It dropped both encoders and the drawing's programs. By the code, the next use
of those needs a job under any policy. No trial opened them after a collection.

## Recommendation

Keep the persistent cache until an exact selection owns its children and a
document owns its programs. Then confine lookups by source to one boot, if
studies 2 and 3 agree.

| Program | Durable? | Why |
|---|---|---|
| The installed desktop | **Yes**, and the slot does it | 14 jobs, about 10 s, before Home could show |
| Children of an exact choice, such as Album's encoder | **Yes**, with the choice | It may be impossible to build again, or take many seconds to find. With its source in main, 1.4 s at first use |
| The programs of a saved drawing | **Yes**, with the document | Two jobs and 0.5 s at each boot's first open, and unavailable today without a compiler |
| Sketch, Album or a preview asked for by source | No | One job of 0.75 to 1.0 s, once per boot. The request needs its source anyway |
| Superseded edits and previews | No | The trace never returns to one, so this is a judgement: whoever wants one can keep it. 1.5 of the 3.2 MB here |

The first three are choices somebody made, so they belong in a retained
selection and not in a cache. With all three kept, this trace would leave
three extra jobs per boot, about 2.5 s. That is an estimate from the step
table, since the `kept` policy did not retain the drawing.

For [study 2](../source_plan.md#making-build-results-disposable) the kept draft
is a ready case: exact bytes whose child has no source left. Today only an
authenticated row leads to that child, and a collection drops both.

## Limits

- The trace only moves forward. Undoing an edit or switching branches asks for
  an earlier program again, which costs a job if that was before the restart.
- The programs are small. A large one asked for by source would wait longer.
- The history is short, a few sessions and commits. Finding a child by its code
  hash takes longer as they grow.
- One Mac. A Raspberry Pi 5 was not measured and would wait longer per job.
- A rebuilt program's bytes were still on the disk, so init did not write them
  again. Really forgotten results would add that write.
- A new compiler misses every row today as well. The
  [replacement test](../running.md#replacing-the-installed-compiler) covers it.
- Times include the `garden` command on the Mac.

To repeat, see [the recipe](../running.md#measuring-what-a-restart-forgets).
