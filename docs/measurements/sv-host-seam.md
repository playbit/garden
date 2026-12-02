# 2026-11-29, A0 supervisor host seam, hello and the capability table

Main at ad29d046 and the seam built on it.
[EL0 on the M5 Max](README.md#november-2026-mac-setups). The
Mac's page size is 16 KiB. Other work shared the machine.

Ten paired rounds. Each round booted both initramfs images for
`tests/hello`, then both for `tests/captable`, using the same kernel
and cell binaries. The first build in each pair alternated by round.
Each boot used a private clone of the same disk (`incognito=1`).
After round six, three additional control rounds used the baseline
image in both positions. The table covers all ten before/after rounds.
The last column uses the within-round differences, after minus before.

| Per operation | Before, median (range) | After, median (range) | Paired median (range) |
|---|---:|---:|---:|
| Hello sync, µs | 33.11 (24.56–68.40) | 30.95 (24.03–41.02) | −4.67 (−27.38 to +9.66) |
| Hello batch, ns | 38.5 (29–204) | 31.5 (28–45) | −8 (−167 to 0) |
| Clone and drop, few slots held, ns | 88.86 (79.19–246.19) | 90.73 (78.11–142.71) | −1.09 (−138.44 to +5.75) |
| Clone and drop, all but one slot held, ns | 89.92 (78.11–163.34) | 91.61 (80.98–210.63) | +0.16 (−11.92 to +47.29) |

The same-image controls differed by as much as 9.80 µs for sync and
16 ns for batch. Both paired median changes in hello were smaller than
this variation. Batch was lower or equal with the seam in all ten
pairs. Hello reported 1,001,037 exits on every boot.

In the first six rounds the baseline clone/drop with few slots ranged
from 80.80 to 246.19 ns. In the last four, the before/after medians
were 81.86/84.08 ns with few held and 83.32/85.07 ns with all but one
held, close to the 83 ns in [cap-table-growth](cap-table-growth.md).
The paired median changes in those four rounds were +0.12 and −1.07 ns.
The supervisor's writable sections measured 256 bytes of data and
119,702,728 bytes of BSS on both builds.

## Reachability baseline

At `ad29d046`, **13,154 of 24,533 lines** are reachable from the cell
roots. The host roots reach **5,223 of 24,533** lines. The columns
overlap. Each counts physical lines from the start of a reachable
function's definition through its closing brace, including comments
and blank lines. For assembly the span is the entry label through
`.size`. An inline function in a header counts once across all callers.

| Part | Files (a stem includes its `.c` and `.h`) | Total lines | Cell roots | Host roots |
|---|---|---:|---:|---:|
| Capabilities, objects, endpoints, queues | `cap` | 1,913 | 1,092 | 463 |
| The ring's ops, delivery, RAM and stacks, a cell's thread | `cell` | 5,008 | 3,494 | 819 |
| Spaces in memory | `space` | 3,381 | 2,260 | 130 |
| The store | `store`, `lib/ostore.c` | 5,064 | 2,965 | 1,459 |
| Starts, spawns, exits, the flush, the lock, PID 1's work | `main.c`, `sv.h`, `start.S` | 3,152 | 1,166 | 619 |
| The machine's memory | `room` | 460 | 201 | 176 |
| The task, confinement and grants | `task.c`, `task_mem.c`, `vm.h` | 590 | 374 | 58 |
| The boot space and the restart | `boot` | 772 | 233 | 111 |
| Devices | `port`, `udp`, `clipboard`, `time`, `display`, `input`, `input_abi.h`, `input_script.c`, `gpu`, `png` | 3,151 | 847 | 1,103 |
| The inspector | `inspect` | 286 | 208 | 0 |
| Linux calls, memory primitives, printing | `linux.h`, `mem`, `print` | 579 | 227 | 198 |
| Hashing | `sha256`, `lib/sha256.c` | 177 | 87 | 87 |
| **Sum** | | **24,533** | **13,154** | **5,223** |

The cell roots are `serve`, `cell_access` and `cell_fault_call`.
On a doorbell, `cell_run` calls `cell_drain` to check for an empty ring
before `serve`. A parked WAIT resumes directly at `serve` in `cell_turn`.
The host roots are the calls in `sv_main`'s loop over ready descriptors
and the flush thread's entry. The count follows possible source calls
from each group, including each clone site's own child entry.
