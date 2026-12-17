# 2026-12-17, Home Run from a saved draft

[Walkthrough](../running.md#running-a-draft-in-home) on 23b82c8a plus this
change, Apple M5 Max, macOS 27.2, 16 KiB host pages. Virtualization.framework
without nesting, four vCPUs, 2 GiB, Linux 7.3.3, 4 KiB guest pages, EL0
cells. Both boots used `service=0 network=0`, a 1280×800 offscreen desktop
and the same disposable 1 GiB profile disk outside the guest share.

One walkthrough. Measure on the host from sending the Run click through
observing the fresh client's first visit and its text in the scene, or
the diagnostic in the scene. Count `cc-service: build` lines in the guest
console. Each job ran one compiler and one linker process. The measurements
include input, CLI startup and polling. They exclude saving and booting.
The first preview also includes waiting for the competing commit. The
repaired run includes a CLI scene query during guest compilation.

| Action | Elapsed | Jobs |
|---|---:|---:|
| Run Sunset with a concurrent update to main | 3.868 s | 1 |
| Run with an integer where ui.text takes a string | 203 ms | 0 |
| Fix the argument and run Afterglow | 3.805 s | 1 |
| Run Afterglow again in the same instance | 181 ms | 0 |
| Reopen the draft and run Afterglow after restart | 186 ms | 0 |
| Change the session outside Home and run the stale selection | 116 ms | 0 |

The original, Morning sky, had already compiled in its own job. During
Sunset's compilation the test queued a commit changing the same function
to Other branch. The gateway finished START before processing the commit.
Show Source still showed Sunset after both the branch move and the save
of the ill-typed draft. Both refusals left the set of cells unchanged.

The session digest checks the branch's recorded base and working tree.
Source reads the checked root directly and computes the entry's code hash
on every Run, including a cache hit. It does not search retained closures
for a matching code hash. A warm launch still reads the graph. The
[persistent build key](retained-launch.md) allowed the second boot to
authenticate the cached build. A volatile key cannot provide that reuse
across restarts. Collection may evict an unused preview build.

Each preview committed a visit count of one to its anonymous heap.
The first preview's exact label, reused in an ordinary start after
restart, opened empty and recorded visit one. The original kept its
pin and data. The repeated launch ran with all 64 pins occupied.
The preview used no pin. After restart
MCP and the program page reopened the original label with counts two
and three. The fixture removes the whole profile at the end.

On the same host, one incognito Hello boot before adding temporary
roots (37ff6687) measured 1,126 ns synchronous and 5 ns batched.
The revised image measured 1,043 ns and 5 ns for the same million
operations each. These single samples check the launch path. They
do not establish a performance change.
