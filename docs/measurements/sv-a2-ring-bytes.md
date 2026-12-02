# 2026-12-01, A2 the ring as bytes, hello, reachable lines and the host tests

[EL0 on the M5 Max Garden VM](README.md#november-2026-mac-setups), 16 KiB
Mac pages and 4 KiB Linux pages. The Mac was shared with other sessions'
builds and VMs, and its load average rose from 2.6 to 9.5 and fell again
during the sitting.

A2 moves the Linux calls out of `sv/cell.c` and makes the body of a slot's
thread a function, `cell_step`, which the thread's loop in `sv/host.c`
calls. A doorbell's turn passes through one call more.

## tests/hello

The two `sv` were main at `e6983b2` and the same tree with A2. Each boot
ran one `tests/hello` cell with no init, on a clone of the store, from the
same `hello.bin`. The builds alternated, 14 boots each. The first four
rounds ran main first, the next four A2 first, and the last six swapped
the order every round.

| `sv` | Synchronous NOP, µs: lowest / median / highest | Batched NOP, ns: lowest / median / highest |
|---|---|---|
| Main, `e6983b2` | 22.117 / 23.013 / 32.762 | 26 / 27.5 / 48 |
| With A2 | 22.144 / 23.956 / 32.984 | 26 / 27 / 41 |

Every boot, in the order run, main then A2 in each pair:

| Round | Main, µs / ns | A2, µs / ns | Load average at A2's boot |
|---|---|---|---:|
| 1 | 22.233 / 27 | 22.520 / 27 | 2.76 |
| 2 | 22.224 / 26 | 22.430 / 26 | 3.96 |
| 3 | 22.255 / 26 | 23.691 / 27 | 4.59 |
| 4 | 29.685 / 35 | 25.031 / 27 | 4.71 |
| 5, A2 first | 32.762 / 48 | 24.221 / 29 | 4.26 |
| 6, A2 first | 26.690 / 35 | 32.984 / 41 | 9.48 |
| 7, A2 first | 23.311 / 28 | 23.481 / 28 | 7.40 |
| 8, A2 first | 23.490 / 28 | 30.589 / 30 | 8.27 |
| 9 | 22.117 / 26 | 22.144 / 26 | 4.06 |
| 10, A2 first | 22.715 / 27 | 22.249 / 26 | 3.55 |
| 11 | 26.099 / 34 | 28.167 / 27 | 6.58 |
| 12, A2 first | 22.519 / 26 | 22.530 / 27 | 5.15 |
| 13 | 22.665 / 26 | 25.091 / 30 | 3.52 |
| 14, A2 first | 24.300 / 29 | 24.728 / 31 | 3.45 |

The lowest round trips differ by 27 ns and the medians by 0.9 µs, inside
a spread of 10 µs on each side. In the first three rounds, the quietest,
A2 was 0.2 to 1.4 µs slower. In rounds 9 to 12 it was 0.03 µs slower,
0.47 faster, noisy, and 0.01 slower. The batched op is the same.

The machine code says why no cost is expected. `serve`, `cell_turn`,
`vm_run`, `sv_lock` and `sv_unlock` have the same sizes in both `sv`
(924, 1,556, 376, 136 and 248 bytes). `cell_thread`, 664 bytes, became
`cell_step`, 528, and the loop in `thread_entry`, 88.

Not measured: a quiet Mac, which would say whether the 0.2 µs of the
first rounds is placement or noise.

## Reachable lines

`gmake sv-reachable` with A2: **13,549 of 25,779 lines** are reachable
from the cell roots and **5,297** from the host roots, counted as the
[baseline](sv-host-seam.md#reachability-baseline) was. On main at
`e6983b2`, before A2, they were 13,547 and 5,294 of 25,728. A2 moved 30
reachable lines from `cell.c` to `host.c`: the thread's loop and its
sleep, the wake and the call for random bytes.

| Part | Files (a stem includes its `.c` and `.h`) | Total lines | Cell roots | Host roots |
|---|---|---:|---:|---:|
| Capabilities, objects, endpoints, queues | `cap` | 1,936 | 1,114 | 464 |
| The ring's ops, delivery, RAM and stacks, a step of a cell's thread | `cell` | 5,082 | 3,573 | 817 |
| Spaces in memory | `space` | 3,494 | 2,376 | 130 |
| The store | `store`, `lib/ostore.c` | 5,367 | 3,046 | 1,478 |
| Starts, spawns, exits, the flush, the lock, PID 1's work | `main.c`, `sv.h`, `start.S` | 3,135 | 1,157 | 619 |
| The machine's memory | `room` | 444 | 202 | 177 |
| The task, confinement and grants | `task.c`, `task_mem.c`, `vm.h` | 592 | 374 | 58 |
| The boot space and the restart | `boot` | 779 | 235 | 111 |
| Devices | `port`, `udp`, `clipboard`, `time`, `display`, `input`, `input_abi.h`, `input_script.c`, `gpu`, `png`, `linux/dhcp.c` | 3,710 | 911 | 1,147 |
| The inspector | `inspect` | 286 | 208 | 0 |
| Linux calls, a slot's thread, memory primitives, printing | `linux.h`, `host`, `mem`, `print` | 777 | 266 | 209 |
| Hashing | `sha256`, `lib/sha256.c` | 177 | 87 | 87 |
| **Sum** | | **25,779** | **13,549** | **5,297** |

The core's two files, `cap` and `cell`, hold 4,687 of the cell-reachable
lines. The host tests compile both files whole, and their streams reach
the share of lines given below.

## The host tests

`_build/ringtest` runs its 32 streams of 16,384 bytes twice each in
0.33 to 0.39 s under ASan and UBSan, by the Mac's load, and `_build/captest` its four seeds as
before, with the same four answers as on main.

Line coverage of the core by the 32 streams, measured with a build of the
same four files under `-fprofile-instr-generate -fcoverage-mapping`:
`sv/cell.c` 72.7% of lines and 67.7% of branches, `sv/cap.c` 67.8% and
60.6%. Of `cell.c`'s 188 functions 22 are not entered: the boot's own
loaders and reports, the program catalog's, a device's completion and
offer, a recount of RAM, a delivery queued behind another, a spawn's
bound namespace, a development start's mark, a start's frozen
resources, and a table too full for a message's capabilities. The figure moves by a
point or two with any change to how the streams are read, 71.6% to
74.7% over this change's revisions. The eviction of stack aliases in `cell_share_fits` is not
reached either. Nor are four of the places a wake is made, found by an
independent review with a trap planted at each: the second cell a
doorbell that ends in a WAIT makes runnable (`wake_if_waiting`), a
deferred wake given up before its doorbell ends (`cell_handoff_off`),
the hand-off refused for a large mapping (`serve`), and a lend ended
with its cell stopped and then parked (`lend_end`). A wake lost at one
of those passes the build.

Sixteen bugs planted in a copy of `sv/cell.c`, one at a time, each built
with the test: every one fails in the streams. The first version of the
test let four of the first ten through, and two independent reviews'
mutants three more; the checks and the generator's values that catch
them came from those.

| Planted | What failed |
|---|---|
| `CHANNEL_CREATE` writes without its bounds check | UBSan, a pointer past the RAM |
| A narrowed move takes no hold for the new rights | the count of an object's holders |
| `read_handles` admits one handle twice | `sv/cap.c`'s own check, an object named that is not one |
| `serve_slots` does not check the ring head | a cell alive after it rang with a head out of range |
| `cell_in_ram` admits uncommitted blocks | a bus error in the copy |
| `CAP_CLONE` gives WRITE | two capabilities with WRITE |
| A loan is not counted | `sv_die`, a return without a reserved notice |
| `MSG_RECV` admits any credit | a record's credit past the CQ |
| `INPUT_WRITE` does not bound its count | ASan, a stack overflow |
| `deliver_one` does not check `cq_tail` | a cell alive after it rang with more unread events than the CQ holds |
| `cell_wake` does not move the wake word | a cell that can run whose thread is asleep |
| A paused cell's thread sleeps without `sv_cell_park` | a thread asleep for a pause and not counted |
| A parked drain resumes without its check of the head | a cell that ran before its WAIT was served |
| A doorbell with nothing pending is served | a cell alive after it rang with nothing pending |
| A thread the host refused is taken as made | a thread `sv` counts that the host did not make |
| `op_wait` parks without its note of the parked drain | a cell that ran before its WAIT was served |

Fuzzing found no failure in the core. On the test as it is, three
minutes of `gmake fuzz` from the streams, with inputs to 4 KiB, ran
41,222 inputs at 228 a second. On earlier versions of it, with fewer
checks or a looser model of which tasks run: 65,162, 35,364, 27,403 and
19,558 inputs in sessions of five minutes and less at the same length;
two sessions of ten minutes with inputs to 16 KiB, 18,576 and 43,675
inputs at 49 to 72 a second, the first ending in a fault of the model's
own, a write to the ring of a cell not yet made, since fixed; and two
minutes from an empty corpus, 480,806 short inputs at 3,973 a second.
