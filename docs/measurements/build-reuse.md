# 2026-12-29, forgetting compiler results at a restart, 4 to 5 s per boot

Study 1 of [making build results disposable](../source_plan.md#making-build-results-disposable).
One edit trace ran with today's persistent cache, with results reused only
inside the boot that made them, and with that plus selections kept by name.

- **Forgetting costs six jobs per boot in this trace**, 8 in place of 2. It
  adds a median 4.1 to 5.0 s of waiting, spread over five program starts.
- **Kept selections save one of the six.** Opening an exact choice takes the
  same time with or without the cache. Only its child needed a job.
- **Forgetting loses no offline behavior that the trace has today.** What
  fails without a compiler already fails with the persistent cache.

## Setup

Apple M4 Pro (14 CPUs, 48 GiB), macOS 27.2, 16 KiB host pages.
Virtualization.framework, four vCPUs, 2 GiB RAM, Linux 7.3.3 with 4 KiB guest
pages, EL0 cells, no nesting. Commit `48f6ced5d`, whose init, Bedrock,
compiler and Home are main's. The network and Linux compiler service were off.

Each trial cloned one installed desktop and ran the
[trace](../../tests/compiler/reuse.py) over three boots. Five rounds took the
three policies in rotating order. All 15 trials completed. The Mac was shared,
with a load of 25 (13 to 58).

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
So it needs the key, rows and compiler that made the choice. A request by
source never uses a kept selection. The trace keeps Sketch and Album.

As a control, two trials with the shipped init built the same programs at
every step as `persistent`. They took 10.7 and 11.7 s, 6.5 and 8.3 s, then 6.5
and 6.7 s after Home in the three boots, at a load of 52 (42 to 67).

## Jobs and time

Steps after Home was on screen. Median (range) of five trials.

| Boot | Policy | Jobs | Waiting, s | CPU of the VM, s |
|---|---|---:|---:|---:|
| 1, nothing built | persistent | 8 | 12.53 (9.94 to 13.78) | 11.59 (9.99 to 12.38) |
| | boot | 8 | 12.85 (9.72 to 14.81) | 11.93 (9.73 to 12.35) |
| | kept | 8 | 11.37 (10.47 to 14.84) | 11.20 (10.46 to 12.14) |
| 2 | persistent | 2 | 6.77 (5.74 to 7.71) | 6.51 (5.70 to 6.94) |
| | boot | 8 | 11.73 (10.33 to 15.96) | 11.17 (10.35 to 13.09) |
| | kept | 7 | 10.02 (9.57 to 11.15) | 9.86 (9.51 to 10.19) |
| 3 | persistent | 2 | 6.88 (5.78 to 7.41) | 6.50 (5.76 to 6.83) |
| | boot | 8 | 11.02 (9.93 to 15.14) | 10.91 (9.92 to 13.25) |
| | kept | 7 | 9.57 (8.72 to 9.80) | 9.55 (8.74 to 9.63) |

Job counts were the same in every trial. Paired by round, `boot` waited 4.96 s
(3.89 to 8.25) longer than `persistent` in boot 2 and 4.12 s (3.69 to 9.35) in
boot 3. `kept` waited 4.11 s (1.98 to 4.38) and 2.81 s (1.99 to 3.56) longer.
`boot` and `kept` differ by less than the load moves them.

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
| Boot to Home's files | 0 · 949 (807 to 1254) · 788 | 0 · 980 (811 to 1107) · 799 | 0 · 928 (814 to 1078) · 754 |
| Open a saved drawing in Home | 0 · 103 (85 to 122) · 82 | 2 · 821 (567 to 1732) · 750 | 2 · 683 (572 to 1266) · 679 |
| **Reopen exact Sketch** | 0 · 94 (78 to 107) · 90 | 0 · 86 (80 to 469) · 82 | 0 · 92 (85 to 98) · 80 |
| **Reopen exact Album, which starts a child** | 0 · 24 (18 to 30) · 9 | 1 · 1513 (1335 to 1827) · 1461 | 0 · 23 (20 to 34) · 9 |
| Request Sketch by source | 0 · 532 (472 to 690) · 499 | 1 · 1631 (1387 to 2643) · 1566 | 1 · 1598 (1394 to 1698) · 1549 |
| Request Album by source | 0 · 458 (386 to 535) · 442 | 1 · 1244 (1122 to 1675) · 1242 | 1 · 1258 (1119 to 1358) · 1244 |
| Request the preview by source | 0 · 440 (391 to 477) · 428 | 1 · 1205 (1112 to 1551) · 1198 | 1 · 1211 (1112 to 1370) · 1211 |
| Run Sketch after an edit | 1 · 2018 (1638 to 2478) · 1955 | 1 · 1947 (1622 to 2476) · 1932 | 1 · 1849 (1629 to 2534) · 1844 |
| Run the preview after an edit | 1 · 1292 (1096 to 1341) · 1250 | 1 · 1254 (1098 to 1565) · 1241 | 1 · 1233 (1124 to 1511) · 1221 |
| Sketch again | 0 · 509 (444 to 836) · 482 | 0 · 524 (447 to 800) · 496 | 0 · 492 (451 to 839) · 479 |
| The preview again | 0 · 447 (386 to 473) · 435 | 0 · 434 (394 to 482) · 431 | 0 · 432 (414 to 451) · 424 |
| Sketch after an unrelated edit | 0 · 867 (703 to 1061) · 839 | 0 · 848 (695 to 1355) · 796 | 0 · 806 (717 to 909) · 809 |

- **A hit by source is not free.** Resolving and checking it takes about 0.45 s
  and a job adds 0.8 to 1.1 s. An exact start skips both.
- An unrelated edit caused no job and the same binary under every policy.
- Home's own programs caused no request to init's cache at any boot. The slot
  names them. Building the 14 of them took 12.2 s (10.7 to 12.4) and 11.1 s of
  CPU (10.6 to 11.5) in three installs.

## Memory and storage

| | persistent | boot | kept |
|---|---:|---:|---:|
| VM peak before the edits of boots 2 and 3, MiB | 560 (544 to 586) | 588 (579 to 599) | 584 (576 to 597) |
| VM peak over boot 3, MiB | 672 (665 to 689) | 681 (679 to 692) | 682 (680 to 689) |

The largest cell to end in a boot had held up to 84 MiB in boots 1 and 2 and
144 MiB in boot 3, under every policy. The edits set the peak.

The fixture stores every result as init does, so the disks are alike: 82 MiB of
blocks after three boots, from 45. The policies differ in what is worth keeping:

| Binaries | Count | Bytes |
|---|---:|---:|
| The installed desktop, named by the slot | 18 | 9,452,810 |
| All results of the trace | 12 | 3,057,808 |
| The last Sketch, Album and its encoder | 3 | 611,628 |
| The two programs of the saved drawing | 2 | 867,112 |
| Left by `garden collect`, besides the desktop | 3 | 587,508 |

A collection keeps a pinned binary and drops its child. After one, today's
cache would also build Album's encoder and the drawing's programs again.

## Without a compiler

The same disks, booted with `buildport=0`. Every policy gave the same answers.

| Attempt | Result |
|---|---|
| Boot the installed desktop | Opens |
| Open the saved drawing in Home | "The saved program is unavailable." |
| Start exact Sketch, on a packaged line | Opens in about 0.1 s |
| Start exact Album, on a packaged line | Starts, but its encoder does not |

The programs are on the disk. Init has no key in such a boot, so it cannot
authenticate the row that leads to them. An installed desktop without a
compiler also starts nothing through its gateway, hence the packaged line.

## Recommendation

Keep the persistent cache until exact selections own their children. Then
confine lookups by source to one boot, if studies 2 and 3 agree.

| Program | Durable? | Why |
|---|---|---|
| The installed desktop | **Yes**, and the slot does it | 14 jobs, about 12 s, and no boot offline without it |
| Children of an exact choice, such as Album's encoder | **Yes**, with the choice | 1.5 s at first use, and lost today without a compiler or after a collection |
| The programs of a saved drawing | **Yes**, with the document | Two jobs at each boot's first open, and unavailable today without a compiler |
| Sketch, Album or a preview asked for by source | No | One job of 0.8 to 1.1 s, once per boot |
| Superseded edits and previews | No | Nothing asked for one after its next edit. They are 1.5 MB of the 3.1 MB |

The first three are choices somebody made, so they belong in a retained
selection and not in a cache. With all three kept, this trace would leave
three extra jobs per boot, about 2.7 s. That is an estimate from the table
above. The `kept` policy did not retain the drawing.

## Limits

- The programs are small. A large one asked for by source would wait longer.
- One Mac. A Raspberry Pi 5 was not measured and would wait longer per job.
- Source always held each program's source. By reading init, a child whose
  source was dropped starts from today's cache and would not under `boot`.
- A new compiler misses every row today as well. The
  [replacement test](../running.md#replacing-the-installed-compiler) covers it.
- Times include the `garden` command on the Mac.

To repeat, see [the recipe](../running.md#measuring-what-a-restart-forgets).
