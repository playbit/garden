# 2026-12-17, trying Home's window manager inside Home

M5 Max, Darwin 27.2, 16 KiB host pages, Linux 7.3.3 with 4 KiB pages,
EL0 Cells in one 4-vCPU, 2 GiB instance. Offscreen 1280×800, network
and Mac service off. [Edit and Run](../home.md#trying-home-in-a-window)
changed only `sys.home.frame.BAR` from 24 to 36.

With Home owning Display, Source, gateway, GPU, filesystem and ui_demo
running, the guest built a 1,157,892-byte preview. After shrinking and
growing the outer window and dragging Notes, two `garden cells` samples
five seconds apart both showed 133 exits and 64.5 MiB held by the
preview. The slot reported zero held after stopping. A second draft
that trapped on opening Notes also returned to zero. Running the
first draft again reused its build. Home and ui_demo kept their
incarnations throughout. These per-Cell figures exclude
the compositor's cost and may include shared pages.

Calling the UI loop directly from both boot paths produced a
1,999,764-byte packaged Home. Keeping one shared UI coroutine and
folding the first boot message into main produced 1,867,340 bytes.
Both measurements use `gmake` and the length of
`_build/apps/home.g.bin`. The separate coroutine keeps both calls
from expanding the UI loop into the boot coroutine.
