# 2026-11-09, the branch rebased on main: K3's link through the split garden

The M6 step 5 branch, twelve commits, rebased on main at 3f04f7b, which
had K3 to K5 and the formatter first in the build. Main's `garden link`,
`peer=` and the per-instance store moved into the branch's split of the
tool (port.swift, main.swift); `vzrun`'s port bridge keeps main's
`holds` for the peer port and the branch's record framing for the agent
port only. Found on the way: the branch's `connectPath` makes a socket
non-blocking for `sendRecord`'s polled writes, which main's `link` never
had, so the relay threads took EAGAIN for the end of the stream and the
link moved 16 bytes each way; the link's peer sockets now block. The
usual machine; offscreen.

| Measure | Result |
|---|---|
| `garden link -w 2 a b`, two `apps/kvsync` on stores of their own | 1,088 bytes one way, 875 the other; `one root hash 9b9228c0fbef1f23 over 12 entries` on both |
| `garden link a b`, until a cell of each has exited | both kvsync cells' `EXITED` through the held agent sockets, 1,514 and 1,301 bytes, 30 ms; one root hash on both |
| `garden link -w 4 a b`, two replicators with a journal each | 732 and 866 bytes; each journal's two entries in the other's store, `4 entries` on both |
| a Python relay in place of `garden link`, before the fix | the whole sync in 5 ms: the fault was the link's, not the port's |
| the branch's own paths after the rebase | `garden_apps`, `garden_build` of `apps/tally.c` in 151 ms, an incognito boot on a named instance's store, the load with its first frame 9.9 ms after, the halt; the server's exit; a background window with the application in front unchanged; `apps/hello` 30,657 ns per sync round trip, 33 ns per batched op, `apps/clicker` `dc8f576116b3719d`, `apps/rects` `a595d1d4f6dd2afa`, typer, fault, `garden test` |
