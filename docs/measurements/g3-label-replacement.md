# 2026-12-02, G3, replacing a running app from the graph

Apple M5 Max (Mac17,7), macOS 27.2 build 26B123, Darwin 27.2.0, 16 KiB
host pages. Garden used Linux 7.3.3 with 4 KiB pages, four vCPUs, 2 GiB RAM
and EL0 cells without nesting. The Mac was shared. The G2 base was
`dc2b964` and the measured G3 code was `c42a42e`. The 100-edit run
overlapped the compositor boot-slot trial and G2 cache tests.

## A one-line edit through MCP

Run `gmake` and `python3 tests/label-replacement.py`. The test imports a
small graph containing Clicker, its scene protocol, an unlisted program
and a C binary leaf. Each iteration puts a one-line change to a function,
commits to main, reads the app index and starts Clicker by the new hash
under the same label. The clock runs from just before PUT through the MCP
start reply with a frame carrying the new incarnation. Each edit also checked
the rendered revision. Each writer committed an increment to the same counter
and left a second increment uncommitted. The successor read the committed value.

| Operation | Elapsed |
|---|---:|
| Import the test graph, one run | 78.48 ms |
| One-line edit through client start and frame, 100 distinct builds | 549.3 ms median (481.1–997.7 ms) |
| START of the already built Clicker, replacing the live writer | 2.724 ms |
| START by byte hash of C Counter, warm label and cache | 0.773 ms |
| Collect after the 100 edits | 2.697 ms |

The two START timings cover the gateway request through init’s reply.
The earlier in-guest C Counter probe timed `cell_start` and measured
0.951 ms warm across three boots. It excludes the host round trip, label
replacement and pin. [Counter probe](sv-b1-start-grants.md#november-30-after-executable-resources-merged)

Collection removed exactly 100 superseded builds. The last Clicker, the
unlisted program and C Counter were the only cached programs. Their three
label pins survived a halt and reboot. Separate measurements cover
[build transfer sizes and times](g2-init-cache.md#build-paths) and
[commit costs with and without the app index](l5-app-index.md).

## Trial, activation and return

A second disposable instance imported a fresh copy of the complete
checkout graph in 2.888 s. Its staged root contained the supervisor, init,
gateway, source cell, GPU cell and compositor. After activating that root,
the test edited `sys.compositor.main` to print a marker before calling
`desktop.run ()`, committed the edit, then ran
`garden src build sys.compositor.main`. The build command took 13.341 s
and returned 896,484 bytes.

| Operation | Elapsed, one run |
|---|---:|
| Stage the root with the rebuilt compositor | 106.20 ms |
| Try it on a clone, CLI command through return | 446.23 ms |
| Activate it, restart through gateway readiness | 73 ms |
| Restage the previous root from its original parts | 102.16 ms |
| Activate the previous root again | 74 ms |

The trial and activated consoles both printed the marker. The booted slot
matched the selected hash at each step. Restaging the original parts
reproduced the original root hash.

## Guest Hello

Each sample used `./run.sh incognito=1 _build/tests/hello.bin` and one
million operations. On the G2 base, the means were 37.437 µs synchronous
and 43 ns batched. On G3 before the handoff fixes (`4b683ee`), the means
were 24.087 µs and 30 ns. With the fixes (`c42a42e`) they were 71.361 µs
and 69 ns, overlapping the 100-edit run and reviewer reproductions.
All three cells exited zero. Host load differed across the runs.
