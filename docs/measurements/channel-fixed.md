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
| 213 tests | 554 | 760 |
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
Values are medians with min–max for instructions. User CPU medians
to the tool's 10 ms precision were unchanged at 30, 30, 110 and
70 ms respectively.

| Root | Million instructions before | After | Peak RSS bytes before → after |
|---|---:|---:|---:|
| tests.ping_pong | 946.9 (945.8–947.0) | 947.2 (946.6–947.8) | 54,312,960 → 54,591,488 |
| tests.channel_boot | 981.5 (980.5–1,048.6) | 982.3 (981.2–1,010.2) | 54,362,112 → 54,657,024 |
| sys.home | 2,719.2 (2,718.1–2,719.5) | 2,744.1 (2,743.4–2,745.0) | 66,895,872 → 67,256,320 |
| sys.fs | 1,781.8 (1,780.5–1,782.2) | 1,794.9 (1,794.1–1,795.4) | 61,308,928 → 61,636,608 |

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
| tests.ping_pong | 74,556 | 73,388 | 1,865,616 → 1,865,632 |
| tests.channel_boot | 88,108 | 83,292 | 1,861,600 → 1,861,600 |
| sys.home | 2,039,580 | 1,989,628 | 105,738,224 → 105,738,224 |
| sys.fs | 1,223,204 | 1,172,636 | 23,129,344 → 23,129,344 |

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
| Direct | 18.925 (18.59–19.25) | 19.135 (18.46–20.09) |
| Forced Bedrock | 4,803.595 (4,534.42–5,220.39) | 4,795.54 (4,654.11–4,877.69) |
| Hello sync | 1,072.5 (1,028–1,097) | 1,068.5 (1,027–1,104) |
| Hello batched | 5 (5–5) | 5 (5–5) |

| First series | Before | Fixed |
|---|---:|---:|
| Direct | 24.24 (19.93–28.3) | 24.14 (19.53–29.95) |
| Forced Bedrock | 5,231.62 (4,810.39–6,612.52) | 5,679.105 (4,827.42–6,529.74) |
| Hello sync | 1,286.5 (1,095–1,430) | 1,284 (1,095–1,438) |
| Hello batched | 6.5 (5–8) | 6.5 (5–8) |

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
