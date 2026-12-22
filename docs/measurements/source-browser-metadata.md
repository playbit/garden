# 2026-12-21, Source reads after metadata queries, elapsed milliseconds

On the [usual M5 Max Garden VM](README.md#november-2026-mac-setups)
(macOS 27.2, 16 KiB host pages, Linux 7.3.3, 4 KiB pages, no nesting),
four offscreen boots alternated the original Source cell and the changed
cell. Home and the other cells stayed the same. The two Source binary
IDs from `sys.platform.SOURCE` were
`f18605630395525989bbfd7fbbcb3792f6e2cc8c1faf61b5028e4cda5d0e2760` and
`9e4964b0878d4f9e9bacfbdbfca438c20a2f72120168489cd153f6129cbc4808`.
Each used the same local 8 GiB test disk, with networking off. Another
VM was installing a Garden during the runs.

Resolve main once, then list `std.fs` at that commit to warm the graph.
For each row, read `std.fs.write` eight times per boot. Run the indicated
metadata query before **each** timed read. Measure from starting the Mac
CLI process to receiving its output for `garden src show <commit> std.fs.write`.
Check that each reply contains the definition. The time includes CLI
startup and the gateway round trip. It excludes the metadata query, boot,
initial list and rendering. Each cell gives the median and range of
16 samples in milliseconds. All 96 reads completed.

| Previous operation | Before | After |
|---|---:|---:|
| Same tree, no metadata query | 8.1 (4.7–11.4) | 7.8 (6.3–10.8) |
| `log main` | 231.1 (191.9–278.0) | 7.6 (6.4–9.6) |
| `sessions` | 223.6 (193.0–268.4) | 7.6 (5.2–20.2) |

The test commit on the local disk was
`cb880f4bab98ec2b10a24afd41835a113a319a637fdc0acbf7a6eb5309e39c51`.
Source used to discard the resolved tree when reading metadata. The
graph model test checks that listing the same root after these queries
now reads zero whole trees. Moving to a different root still loads it.

## Reading while preparing a program

A separate cold launch with the Phase 16 Home browser and the changed
Source cell illustrates the remaining wait. Two reads of the same
definition took 5.7 and 6.2 ms. Choose
**Run Snapshot** on Tide clock, wait for the first compiler job in the
guest console, then issue three consecutive reads. They took 5,106 ms,
2,353 ms and 7.7 ms. The console recorded two compiler jobs during
launch. This is one observation with the LLVM backend. Source's
`wait_compiler` leaves unrelated events queued while it waits. Retaining
the tree across metadata reads does not remove that wait.
