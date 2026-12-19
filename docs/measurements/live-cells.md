# 2026-12-18, live Cell inspection, scans and frames per 1,024 workers

[Usual M5 Max Garden VM](README.md#the-usual-machine), macOS 27.2,
16 KiB host pages, Linux 7.3.3, 4 KiB guest pages, four vCPUs, 2 GiB,
EL0 without nesting. Compare `6798b5232` with armed CELLS at `a23c0c8b`.
Each VM used a fresh 512 MiB disk, the same launcher, assets and shared
binaries, with the corresponding Bedrock, gateway and Home. The operator
exit stream was still on in both managed builds.

## Desktop work

Three rounds, old then new per configuration, in run order below.
A renderer started via the gateway timed this loop with `monotime`.
It checked every result. Each run logged 1,025 exits including its own.

```g
fn work code int = exit code

fn main = {
  for i in 0..1024 {
    let child = try spawn cell work (i % 256)
    assert try await child == i % 256
  }
}
```

Use gateway alone for no Home. For the desktop, use Home, gateway,
Source and GPU in slots 0–3, 1280×800 at 60 Hz. Verify “This instance”
in the tree. For closed runs, close Home's window before START and check
that the list is absent. Give no input during the run. In private builds
print once at entry to a Home CELLS listing and once at its completion in
Home. Both counts agreed. Take the difference of TREE frame numbers from
before START to 600 ms after timing ended. Check the renderer is gone
from the final tree. These are desktop frames, including any other work.

| Configuration | Completed scans | Frames advanced | Worker loop, seconds |
|---|---|---|---|
| No Home, old | 0, 0, 0 | — | 0.919, 3.199, 6.344 |
| No Home, armed | 0, 0, 0 | — | 2.423, 8.203, 13.659 |
| Visible, old | 589, 369, 528 | 77, 59, 84 | 3.450, 2.201, 13.107 |
| Visible, armed | 67, 60, 77 | 67, 60, 77 | 2.628, 3.846, 10.417 |
| Closed, old | 576, 512, 506 | 74, 98, 81 | 6.931, 12.389, 6.882 |
| Closed, armed | 0, 0, 0 | 0, 0, 0 | 2.730, 2.789, 7.676 |
| Stalled, armed | 0, 0, 0 during churn | — | 4.285, 2.032, 5.843 |

For the stalled case a test Home behind a separate compositor requested
the list, consumed DONE and left its inbox unread for eight seconds. All
workers finished during that interval in all three runs. Each time it
received one empty CELLS_CHANGED, found no second message and made one
fresh scan. Both scans returned five live rows and no free or done rows.

The visible list took a median 67 scans, down from 528. Closing it left
only display clients armed. None of these workers were display clients.

## No observer

The managed runs without Home took longer in all three pairs. To isolate
the unarmed path, boot the same renderer directly with `cellshare=2`,
without init, gateway or desktop. Two old/new/new/old blocks took
5.966 / 4.632 / 7.017 / 6.868 and 7.159 / 7.267 / 7.575 / 4.930 seconds.
The empty reader list costs a head check at admission and completion,
with no scan or CQ write. Concurrent builds put the host under heavy
load. These timings do not resolve the cost of that check. The scan
counts are the useful comparison.

All recorded rounds finished. Two earlier desktop pilots ended with a
harness timeout after HALT while the parent waited to reap the VM.
A setup pilot with a file service still showed the list. The series
above reaped the VM concurrently and checked the window state directly.

### Additional unarmed controls

After the build, six more gateway-only pairs alternated which build
went first. Old took 4.154, 0.567, 0.670, 0.351, 0.407, 0.445 seconds.
New took 2.378, 0.640, 0.721, 0.515, 0.464, 0.518 seconds. The new pair
of binaries was slower in five of six runs. Three more direct-boot
old/new/new/old blocks ranged from 1.012 to 10.678 seconds old and
2.735 to 5.915 seconds new.

Cross the same two Bedrock images and gateways to check which part
the difference follows. Four rounds in table order, reversed on even
rounds. With no Home, neither gateway ever arms the reader, so both
combinations with the older Bedrock are valid.

| Bedrock | Gateway | Worker loop, seconds |
|---|---|---|
| Old | Old | 0.844, 10.181, 10.710, 1.472 |
| New | Old | 4.480, 8.075, 6.918, 4.312 |
| New | New | 0.703, 9.020, 7.800, 4.274 |
| Old | New | 1.062, 0.870, 8.092, 2.135 |

At lower load (one-minute averages 12–16 at pair start), six more
alternating gateway-only pairs took 293, 259, 269, 406, 444, 951 ms
old and 282, 285, 259, 501, 319, 604 ms new. The medians were 350 and
302 ms. The direction reversed from the first series.

Every additional boot completed. All four combinations had zero scans.
Neither changing only Bedrock nor changing only the gateway gave a
consistent direction. The managed timing difference remains unresolved.

## Hello control

Three pairs in the same rounds, nanoseconds per operation.
Synchronous NOPs measured 1,657 / 1,745 / 1,865 before and
1,929 / 1,710 / 1,646 after. Batched NOPs measured 9 / 8 / 9 before
and 8 / 10 / 9 after.
