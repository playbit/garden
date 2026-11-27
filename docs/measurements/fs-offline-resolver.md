# 2026-11-27, offline file namespace, retained history and projection work

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB macOS pages. Garden ran
Linux 7.3.3 with 4 KiB pages, four virtual CPUs and 2,048 MiB under
Virtualization.framework. Its EL0 cells ran with nesting disabled.

Run `./run.sh _build/tests/fsresolver.g.bin` after `gmake`. A grouped birth
creates the item and twelve possible parents under the root. Twelve
successive moves either alternate between two parents or visit each parent
once. Each group observes all its predecessors. The test counts retained
input at that point and measures the complete projection of the last merge
with the guest counter. Both scenarios ran in the same boot.

| Destinations used | Groups | Observed stamps | Retained facts | Distinct placement edges | Edge comparisons | Projection time |
|---|---:|---:|---:|---:|---:|---:|
| Two, alternating | 13 | 78 | 25 | 15 | 4,807 | 71.833 µs |
| Twelve, once each | 13 | 78 | 25 | 25 | 5,772 | 73.666 µs |

The first thirteen edges are the original birth placements. Repeated moves
to the same parent reuse its candidate in the projection. Each original
publication remains in history. Admission projects each group's causal base
to check its field witnesses. The thirteen bases and final merge visit 247
facts in each scenario. The comparison counter includes all fourteen
projections and counts scans for existing edges, selection of the initial
placements, and searches for rooted fallback edges. Timing includes admission,
deletion, field selection, body heads and visible names. Each duration is a single sample.
