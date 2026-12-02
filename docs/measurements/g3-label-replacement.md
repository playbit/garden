# 2026-12-02, G3, replacing a running app from the graph

Apple M5 Max (Mac17,7), macOS 27.2 build 26B123, Darwin 27.2.0, 16 KiB
host pages. Garden used Linux 7.3.3 with 4 KiB pages, four vCPUs, 2 GiB RAM
and EL0 cells without nesting. The Mac was shared. The G2 base was
`dc2b964` and the measured G3 code was `b481996`. The 100-edit run
overlapped guest Hello and the executable-resource suite.

## A one-line edit through MCP

Run `gmake` and `python3 tests/label-replacement.py`. The test imports a
small graph containing Clicker, its scene protocol, an unlisted program
and a C binary leaf. Each iteration puts a one-line change to a function,
commits to main, reads the app index and starts Clicker by the new hash
under the same label. The clock runs from just before PUT through the MCP
start reply with a frame. Each new incarnation committed an increment to
the same persistent counter.

| Operation | Elapsed |
|---|---:|
| Import the test graph, one run | 94.42 ms |
| One-line edit through client start and frame, 100 distinct builds | 734.1 ms median (631.9–1,049.6 ms) |
| START of the already built Clicker, replacing the live writer | 12.143 ms |
| START by byte hash of C Counter, warm label and cache | 3.662 ms |
| Collect after the 100 edits | 4.535 ms |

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
checkout graph in 2.864 s. Its staged root contained the supervisor, init,
gateway, source cell, GPU cell and compositor. After activating that root,
the test edited `sys.compositor.main` to print a marker before calling
`desktop.run ()`, committed the edit, then ran
`garden src build sys.compositor.main`. The build command took 13.525 s
and returned 892,340 bytes.

| Operation | Elapsed, one run |
|---|---:|
| Stage the root with the rebuilt compositor | 18.808 ms |
| Try it on a clone, CLI command through return | 524.04 ms |
| Activate it, restart through gateway readiness | 87 ms |
| Restage the previous root from its original parts | 9.987 ms |
| Activate the previous root again | 127 ms |

The trial and activated consoles both printed the marker. The booted slot
matched the selected hash at each step. Restaging the original parts
reproduced the original root hash.

## Guest Hello

One bare `./run.sh incognito=1 _build/tests/hello.bin` boot on each side.
Over one million operations the synchronous means were 37.437 µs before
and 78.997 µs after. The batched means were 43 ns before and 231 ns
after. A previous G3 boot before the image check measured 40.484 µs
and 43 ns. All three cells exited zero. The runs had different host
loads and do not isolate the cost of the change.
