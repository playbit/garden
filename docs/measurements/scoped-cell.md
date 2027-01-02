# 2027-01-01, scoped Cell completion, time and retained resources

Five alternating pairs on a shared Mac17,7 (18 logical CPUs, macOS
27.3.1, 16 KiB host pages). Virtualization.framework, four vCPUs,
2,048 MiB, Garden Linux 7.3.3 with 4 KiB pages, EL0 without nesting,
private incognito disks. The same image inputs and binaries ran with
Bedrock from `24fdfb2ca` and with the scoped completion change. Each
pair booted Hello and a separate supervisor once per build. All pairs
completed. The timing ranges overlap. No speed claim or budget change.

## Hello

One million NOPs per mode. Median nanoseconds and range.

| Mode | Before | After |
|---|---:|---:|
| Synchronous | 1,457 (1,448–1,524) | 1,478 (1,441–1,576) |
| Batched, 1,000 per doorbell | 8 (8–9) | 8 (8–11) |

## Through teardown

The measurement supervisor closed its boot receiver, opened private
Spaces and gave each root a 256 MiB share. Times run from issuing
`CELL_SPAWN` until reading the matching `ENDED`. Ordinary and scoped
starts used the same program for each workload. Each short root did
nothing. A churn root started and awaited 300 empty children in turn.
The wide root gave each of eight children its own Cell, waited for each
to touch every page of a 2 MiB mapping and exited 37. Only the scoped
launch stops self-owning children. On the old build its notice could
precede their release.

| Workload | Before, median µs (range) | After, median µs (range) |
|---|---:|---:|
| Ordinary short | 1,212 (674–12,239) | 1,280 (791–3,110) |
| Scoped short | 2,226 (720–3,812) | 1,256 (602–4,295) |
| Ordinary churn | 327,423 (229,070–468,853) | 280,239 (203,529–376,067) |
| Scoped churn | 254,813 (237,037–508,403) | 229,685 (131,878–367,544) |
| Scoped wide | 16,594 (12,936–20,344) | 14,055 (13,740–14,869) |

The first CELLS inspection after the wide notice found **eight occupied
slots on the share in all five baseline runs and zero in all five changed
runs**. The other notices had zero in both builds. Waiting 20 ms before
taking the result left zero occupied slots and 441 bytes charged to
each share in both builds. Taking and dropping the Cell left zero bytes.

For the absent owner, the wide root slept instead of exiting. The
supervisor waited for nine occupied slots and another 3 ms, dropped
the root Cell, then sampled CELLS until all nine slots were free.
Drop to first empty sample took 3,609 µs (2,364–7,662) before and
3,208 µs (1,964–11,241) after. At 20 ms after that sample the share
held zero bytes in every run. These are share charges, not a measure
of resident memory. The harness exported no grants.
