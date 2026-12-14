# 2026-12-14, Channel admission and same-cell round trips

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages, Linux 7.3.3
with 4 KiB pages, EL0 cells, no nesting. Headless incognito VMs on
a shared machine. The counter ran at 24 MHz.

Compare main at `06a77d60` with the completion and admission changes
on top. Both sets of binaries used the same image, backend and cell
objects. The C hello binaries were byte-for-byte identical.
Hello measures host variation across boots.

Four rounds, each running hello, direct ping-pong and forced
ping-pong in that order. Each workload ran before then after on odd
rounds, after then before on even rounds. All 24 boots completed.
Times are median (minimum–maximum) in ns over four boots per column.
Each boot measured a million operations or round trips.

| Workload | Before | With admission |
|---|---:|---:|
| `tests/hello`, synchronous NOP | 1,332.5 (1,120–1,342) | 1,333.5 (1,163–1,428) |
| Batched NOP | 7 (5–8) | 7.5 (5–8) |
| `tests.ping_pong`, direct | 25.71 (20.16–28.73) | 25.775 (19.36–32.71) |
| Same cell, forced Bedrock | 6,238.725 (4,969.78–7,099.6) | 5,993.26 (4,991.69–6,246.33) |

[The original same-cell measurement](channel-placement.md) was
19.40 ns direct and 4,721 ns forced. Both versions here still took
seven cell exits for the direct boot and 4,000,015 when forced.
The direct medians were within 0.07 ns of each other in this run,
with substantial variation across boots on the shared host.
The direct and forced measurements use the same two coroutines in
one cell. These timings do not measure cross-cell transport.

## Reproduce the placement control

Run `gmake` and `./run.sh incognito=1 _build/tests/hello.bin`.
The following creates two binaries per program. The second creates
Bedrock endpoints for every eligible pair before either end can be
used. It leaves local-only types and depths alone. It skips pairs
already created in Bedrock because their full slots did not fit in
the local arena. The ordinary binary uses the unmodified compiler.

```sh
python3 - <<'PY'
from pathlib import Path
import subprocess as sp

for name in ("ping_pong", "channel_admission", "channel_cancel", "lend", "queued_wait"):
    c = sp.check_output(["_build/lang", "build", "src", "tests."+name+".main"], text=True)
    start = c.index("G_RT int64_t g_chan_new(")
    at = c.index("    return i;", start)
    force = r'''    if (!ch->bedrock && g_transferable(ch) && !g_promote(ch)) G_FAIL("empty creation failed\n");
'''
    for mode, body in (("ordinary", c), ("forced", c[:at] + force + c[at:])):
        out = Path("_build/admission") / name / mode
        out.mkdir(parents=True, exist_ok=True)
        src = out / "test.g.c"
        src.write_text(body)
        sp.run(["_build/app-backend", "--direct", "_build/app.env", src, out], check=True)
PY
for mode in ordinary forced; do
  ./run.sh incognito=1 "_build/admission/ping_pong/$mode/app.bin"
done
```

For the earlier ping-pong control, both pairs are integer rendezvous.
In that revision declare `static int g_promote(struct g_chan* ch);`
before `g_chan_new` and use `if (!g_promote(ch))` as the guard.
Check the sum, the printed round-trip time and the parent’s exit on
the console. Substitute the other programs to check
[admission](../lang.md#channels-across-cells) in the same two modes.

## Slot storage

Keep the existing 64 KiB arena for fixed-size queues, local-only
representations and stashed deliveries. The first direct, buffered,
transferable variable-size pair takes a separate 64 KiB run from
the cell’s RAM pool. The cell keeps it and reuses its free ranges.
The run costs 16 guest pages. Programs without such a pair take none.
This is a deliberate increase of at most 64 KiB in the local queue
storage budget. Input event and prefetch reservations are unchanged.

In the ordinary `tests.channel_admission` control, record
`cell_pool_free()` on entry to `g_chan_new` and subtract the value
just before return. The first depth-two array took 16 pages. Both
depth-one queues, the later depth-16, depth-17 and second depth-16
queues each took zero more pages from the cell pool.

A full variable byte-array slot takes 4,016 bytes with its count and
entry header. At depth 16 that is 64,256 bytes. A subsequent local-only
depth-17 array needs 17,408 bytes, so both cannot fit in a shared
64 KiB arena. The separate run lets both stay direct. A second live
depth-16 array starts in Bedrock. Its cost belongs to the
[Bedrock mailbox pool](pooled-io.md).
