# 2026-12-17, draft Run on a confirmed G desktop

Apple M5 Max, macOS 27.2, 16 KiB host pages, Linux 7.3.3, 4 KiB
pages, EL0 cells in a 2 GiB, 4-vCPU Mac VM without nesting. Other
Garden tests ran on the same Mac. The [walkthrough](../running.md#running-a-draft-in-home)
uses a fresh 1 GiB disk, 1280 × 800 offscreen, `network=0 service=0`.

The local G desktop took six compiler jobs to stage. After confirmation,
editing only `sys.home.frame.BAR` from 24 to 36 took one more job on
Run. From looking up the Run button to observing the inner desktop in
the scene, two cold runs took 21.939 and 16.492 seconds. This includes
input, the test's 120 ms click delay and scene queries. The first run
logged an extra scene snapshot before clicking.

The first preview's executable was 1,146,500 bytes. With the demo still
open, `garden cells` reported 64.4 MiB held against the usual 868 MiB
client share. After rebooting from the same disk, reopening the saved
draft twice cost zero compiler jobs. Both clients held 64.4 MiB each
with a share of 860 MiB each on that boot. The six Space objects in
one client's capability table were disjoint from the six in the other.
These single samples include shared memory and exclude compositor costs.
