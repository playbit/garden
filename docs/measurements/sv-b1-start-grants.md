# 2026-11-29, B1 starter-supplied spaces, init starts and hello

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB Mac pages. Garden ran on
Linux 7.3.3 with 4 KiB pages under Virtualization.framework, four CPUs,
2,048 MiB and nesting disabled. The Mac was shared.

In each of three rounds the images ran in order before B1 (`c5786796`),
with the object writer check (#350), with starter-supplied grants before
the review fixes (`75711cb0`), and with those fixes. Each boot used a
fresh 256 MiB disk. The start probe read the
cell counter around init's production `cell_start`, including both opens
on B1. Init started the C counter twice under the same label in consecutive
unused slots. The second start found both records already born. A separate
set of alternating bare boots ran `tests/hello`.

| Measurement, in boot order | Before B1 | Writer check | Grants before fixes | Grants after fixes |
|---|---|---|---|---|
| Hello synchronous, µs/round trip | 26.958, 22.973, 23.287 | 26.960, 22.925, 24.079 | 23.929, 22.353, 22.845 | 27.504, 22.546, 26.132 |
| Hello batched, ns/op | 36, 28, 31 | 31, 27, 27 | 29, 28, 30 | 32, 27, 29 |
| First-use init start, ms | 0.303, 0.315, 0.297 | 0.291, 0.326, 0.309 | 0.346, 0.364, 0.392 | 0.351, 0.349, 0.344 |
| Warm init start, ms | 0.354, 0.339, 0.292 | 0.318, 0.376, 0.274 | 0.635, 0.320, 0.649 | 0.381, 0.582, 0.403 |

The median first-use start went from 0.309 ms with the writer check
to 0.349 ms with the starter supplying its spaces. The warm medians
were 0.318 and 0.403 ms. Init issues two opens and a start, with
three doorbells. A starter already holding both grants issues one start.
Each spawn remains one op.

## November 30, after executable resources merged

On the same Mac, each of three rounds booted main with executable resources
(`a96a04c7`) and then B1 with both changes (`592d7ba0`). Each boot used a
fresh 256 MiB disk. Both timed inits included the normal resource check.
The C counter has no resources. Its second start used the first start's
label and found both records born. The table includes the three complete
pairs of bare hello boots. Two other B1 boots reached the runner's
120-second limit after the greeting and before either timing. The main
boots paired with them measured 96.956 and 102.907 µs synchronous, and
112 and 50 ns batched. For the final pair, both runners opened an idle
agent socket with the build port disabled. This kept the same bare guest
command line and let both runs finish without the runner's 120-second
cutoff. No client connected to the socket. During this pair, the Mac
reported one-, five- and fifteen-minute load averages of 100.19, 68.20
and 49.31.

| Measurement | Main with resources | B1 with resources |
|---|---|---|
| First-use init start, ms | 0.677, 0.343, 0.663 | 0.497, 0.388, 0.365 |
| Warm init start, ms | 0.656, 0.352, 0.396 | 3.188, 0.951, 0.713 |
| Hello synchronous, µs/round trip | 83.853, 61.079, 197.471 | 85.756, 50.567, 110.894 |
| Hello batched, ns/op | 204, 33, 126 | 36, 47, 539 |

The first-use medians were 0.663 and 0.388 ms. Warm medians
were 0.396 and 0.951 ms. The B1 warm start took longer in
all three pairs. The first-use difference changed direction. These runs
measure the whole start on the shared Mac, including
the resource check, the two additional B1 opens and slot preparation.
