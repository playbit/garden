# 2026-11-30, C0 capability table, nanoseconds per clone/drop pair

Apple M5 Max, Mac17,7, 18 logical CPUs, macOS 27.2 (26B123), 16 KiB Mac
pages. Garden Linux 7.3.3, 4 KiB Linux pages, 2,048 MiB, four vCPUs,
Virtualization.framework and EL0 cells with nesting off. Both programs
booted the same local image from 84ccce56 with the C0 tests added.

Each sample is the best of five passes of 2,000,000 pairs in one boot.
Each pair clones a one-page Memory capability with READ, then drops the
clone. Both programs time the few-handle case first, then keep another
250 READ clones live through the second case. Table growth, initial
allocation and printing fall outside the two counter reads. The counter
reported 24 MHz. Divide elapsed ticks by 24,000,000, multiply by 10⁹,
then divide by 2,000,000 for ns per **pair**.

- **C** starts with the cell's boot capabilities and the Memory source.
  It pushes 500 pairs per doorbell. It predicts the freed slot's next
  generation to issue each drop in the same batch. The timer includes
  1,000 ring writes and one doorbell round trip per batch, validation,
  supervisor dispatch, C table and object operations, and ring results.
  The probe and checks of the last pair and following generation are
  outside the timer.
- **G** starts the modeled table with the Memory source. The timer
  includes the loop, source handle lookup, rights checks, slot
  installation, child handle lookup, removal and object accounting,
  with G's checked arithmetic, indices and assertions. It issues zero
  ring operations or doorbells per pair. This measures two execution
  paths. It cannot separate a compiler cost from the cost of crossing
  into the production supervisor.

## Alternating boots

Run these commands from the root of the [reviewed trial at `4e7221f0`](https://github.com/rsms/garden/commit/4e7221f04e270b92002503a09aba0cb4f3e68591).
The [C0 results](../sv_plan.md#c0-a-trial-of-the-capability-table-in-g) give the checkout command.

```sh
gmake
tools/build-app.sh tests/captrial.c
tools/build-app.sh tests.captrial.pairs.main
./run.sh incognito=1 _build/tests/captrial.bin
./run.sh incognito=1 _build/tests/captrial/pairs.g.bin
```

Six rounds, C first in odd rounds and G first in even rounds. Each boot
printed its elapsed ticks for every pass and exited zero. The individual
boot minima and their spread follow, in ns per pair. These twelve boots
all completed. Earlier setup runs, an interrupted sampling command and
a six-round development run before the receiver audit was final are
excluded.

| Round | C, few | C, +250 | G, few | G, +250 |
|---|---:|---:|---:|---:|
| 1 | 120.94 | 141.46 | 11.08 | 10.81 |
| 2 | 155.46 | 137.17 | 15.40 | 13.14 |
| 3 | 139.84 | 122.12 | 11.37 | 11.93 |
| 4 | 115.50 | 114.86 | 11.63 | 11.52 |
| 5 | 177.70 | 148.94 | 11.47 | 11.55 |
| 6 | 131.24 | 127.25 | 10.69 | 10.93 |
| **Median** | **135.54** | **132.21** | **11.42** | **11.53** |
| Range | 115.50–177.70 | 114.86–148.94 | 10.69–15.40 | 10.81–13.14 |

The [historical measurement](cap-table-growth.md) reported 83.19 ns
for the C pair with few handles in one nested-KVM boot. Its 250-extra
comparisons also used nested KVM. The contemporary C column is the
control for this EL0 run.
