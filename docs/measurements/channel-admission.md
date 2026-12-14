# 2026-12-14, Channel admission and same-cell round trips

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages, Linux 7.3.3
with 4 KiB pages, EL0 cells, no nesting. Headless incognito VMs on
a shared machine. The counter ran at 24 MHz.

Compare the runtime on `2c0267d5` with the completion and admission
changes on top. The control compiler came from `548a9f3c`, which has
the same `lang/` sources as `2c0267d5`. Both sets of binaries used the
same image, backend and cell objects. The C hello binaries compared
byte for byte equal. Hello measures host variation across boots.

Four rounds, each running hello, direct ping-pong and forced
ping-pong in that order. Each workload ran before then after on odd
rounds, after then before on even rounds. All 24 boots completed.
Times are median (minimum–maximum) in ns over four boots per column.
Each boot measured a million operations or round trips.

| Workload | Before | With admission |
|---|---:|---:|
| `tests/hello`, synchronous NOP | 1,150.5 (1,113–1,378) | 1,167.5 (1,110–1,412) |
| Batched NOP | 5 (5–7) | 6 (5–9) |
| `tests.ping_pong`, direct | 20.42 (18.62–27.89) | 19.43 (18.74–25.07) |
| Same cell, forced Bedrock | 5,439.21 (4,943.08–6,495.21) | 5,622.87 (5,172.70–6,136.44) |

[The original same-cell measurement](channel-placement.md) was
19.40 ns direct and 4,721 ns forced. Both versions here still took
seven cell exits for the direct boot and 4,000,015 when forced.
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
