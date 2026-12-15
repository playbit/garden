# 2026-12-14, fixed Channel placement, compiler and same-cell cost

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB host pages, Linux 7.3.3,
4 KiB guest pages, EL0, no nesting. Headless incognito VMs on a
shared machine, 24 MHz counter. Compare `850d5158` with fixed
placement on the same sources, backend, cell objects and image.

## Placement

Run `_build/lang mains src` and for each root, count lines containing
` = g_chan_new(` from `_build/lang build src ROOT`. The last argument
is the compiler's Bedrock request, subject to layout and depth.
These are generated calls, including repeated library code. The
[earlier experiment](channel-escape.md) also counted unique syntax
sites and included a generated desktop root and fixture trees.

| Roots | Prefer direct | Request Bedrock |
|---|---:|---:|
| 18 system programs | 98 | 198 |
| 213 tests | 555 | 762 |
| Of these, sys.home | 10 | 3 |
| sys.fs | 2 | 69 |
| tests.channel_boot | 0 | 5 |
| tests.channel_private | 5 | 0 |
| tests.ping_pong | 2 | 0 |
| tests.ping | 0 | 2 |

[Placement](../cells_plan.md#3-channel-placement) shares each callee's
parameters across callers. A private call to the same helper as a
cross-cell call can therefore pay for a Bedrock pair. The filesystem
also repeats provider calls with nested reply or body endpoints.
Keep both the ownership check and the storage reservation possible at
creation. The private cancellation test uses a separate root so the
compiler can see that none of its ends escape.

## Compiler and binaries

Build both host compilers with `gmake _build/lang`. Warm each once
per root. Run `/usr/bin/time -lp COMPILER build src ROOT >/dev/null`
eight times per version, alternating which goes first. These costs
include loading the same full source tree, checking and emitting C.
Values are medians with min–max for instructions. At the tool's 10 ms
precision, both compilers took 40, 50, 170 and 100 ms of user CPU time
at the median, in row order.

| Root | Million instructions before | After | Peak RSS bytes before → after |
|---|---:|---:|---:|
| tests.ping_pong | 947.1 (946.1–1,013.2) | 947.4 (946.8–948.4) | 54,329,344 → 54,607,872 |
| tests.channel_boot | 981.9 (981.1–982.3) | 981.9 (981.3–983.1) | 54,378,496 → 54,673,408 |
| sys.home | 2,720.9 (2,720.3–2,732.0) | 2,746.0 (2,743.6–2,748.5) | 66,912,256 → 67,272,704 |
| sys.fs | 1,816.2 (1,780.8–1,851.1) | 1,796.2 (1,793.7–1,807.6) | 61,341,696 → 61,652,992 |

The compiler’s [build pass reservation](../../lang/run.c) grows from
78,004,168 to 78,332,880 bytes. Measure `sizeof(struct stacks)` with
the two [headers](../../lang/stacks.h). It grew by 328,712 bytes,
including 294,920 for placement. The host compiler file grew from
1,307,464 to 1,308,952 bytes.

Feed the emitted C to `_build/app-backend --direct _build/app.env FILE.g.c DIR`
in a fresh directory per build. Count the bytes of `app.bin` and use
`llvm-size DIR/app.elf` for zero-initialized storage. These are direct
backend builds, which can differ from the packaged binaries.

| Root | Binary bytes before | After | BSS bytes before → after |
|---|---:|---:|---:|
| tests.ping_pong | 74,556 | 72,700 | 1,865,616 → 1,865,632 |
| tests.channel_boot | 88,108 | 82,620 | 1,861,600 → 1,861,600 |
| sys.home | 2,039,580 | 1,988,908 | 105,738,224 → 105,738,224 |
| sys.fs | 1,223,204 | 1,171,948 | 23,129,344 → 23,129,344 |

## Storage at construction

In separate builds record `cell_pool_free()` on entry to `g_chan_new`
and record its change, `ch->bedrock` and `ch->room` at each return.
The prefilled Home test previously reserved 784 and 6,272 bytes in
the fixed local arena before transferring the five pairs. Now all
five allocate their two Bedrock entries and one [mailbox reservation](../mailbox.md#pooled-records-and-progress)
each up front, about 345 KiB total. They reserve zero local FIFO bytes.
The fixed arena still exists. Both versions of tests.channel_admission
took 16 pages on the first depth-two byte array, then used 64,256 bytes
of that arena for a depth-16 pair and started the simultaneous second
depth-16 pair in Bedrock. Both kept the depth-17 pair local.

## Same-cell control

Four rounds each ran the same C hello, direct ping-pong and forced
Bedrock ping-pong, with the earlier version first on odd rounds and
the fixed version first on even rounds for each workload. The first
series overlapped the full image build. Repeat with our other
builds stopped. Both series completed all 24 boots. The host was
shared throughout. Each row gives the median and range in ns per
round trip or per NOP.

| Without our other builds | Before | Fixed |
|---|---:|---:|
| Direct | 19.08 (18.8–19.51) | 19.335 (18.95–19.6) |
| Forced Bedrock | 4,553.495 (4,516.97–4,732.1) | 4,559.71 (4,513.24–4,671.68) |
| Hello sync | 1,034.5 (1,023–1,091) | 1,033.5 (1,025–1,088) |
| Hello batched | 5 (5–5) | 5 (5–5) |

| First series | Before | Fixed |
|---|---:|---:|
| Direct | 25.595 (22.53–28.36) | 27.14 (22.1–30.44) |
| Forced Bedrock | 6,072.56 (4,938.97–6,337.97) | 6,356.32 (5,225.65–6,617.99) |
| Hello sync | 1,336 (1,283–1,375) | 1,346.5 (1,278–1,610) |
| Hello batched | 7 (6–8) | 7 (7–8) |

The C hello binaries matched byte for byte. In both series all direct
boots took seven cell exits. All forced boots took 4,000,015.
Compare the [original measurement](channel-placement.md) of 19.4 ns
direct and 4.72 µs forced, and [admission](channel-admission.md) at
20.36 ns and 4.964 µs. The timing ranges reflect host variation.
The exit counts confirm the direct path still avoids Bedrock on each
exchange.

Use the [admission control](channel-admission.md#reproduce-the-placement-control)
on the base commit. For fixed placement, run the following after
`gmake`. The substitution asks for Bedrock on every transferable pair.
It changes neither the message descriptors nor the local-only rule.
Each ping-pong boot times one million checked round trips.

```sh
python3 - <<'PY'
from pathlib import Path
import subprocess as sp
for test in ('ping_pong', 'channel_admission', 'channel_private', 'channel_cancel', 'lend'):
    c = sp.check_output(['_build/lang', 'build', 'src', f'tests.{test}.main'], text=True)
    guard = 'if (wire && bedrock)'
    assert c.count(guard) == 1
    forced = c.replace(guard, 'if (wire && ((void)bedrock, 1))')
    for mode, body in [('ordinary', c), ('forced', forced)]:
        out = Path('_build/fixed') / test / mode
        out.mkdir(parents=True, exist_ok=True)
        src = out / 'test.g.c'
        src.write_text(body)
        sp.run(['_build/app-backend', '--direct', '_build/app.env', src, out], check=True)
PY
for mode in ordinary forced; do
  ./run.sh incognito=1 "_build/fixed/ping_pong/$mode/app.bin"
done
```
