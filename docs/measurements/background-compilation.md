# 2026-12-17, background compilation of the known G graph

**Prepare deployed roots and their static program dependencies on a
configured builder.** Add recently used entries while idle, with a small
budget and demand first. Leave other instances on demand. In this replay
the selected policy moved 20 of 25 required jobs off the launch path
for four unused builds. Sweeping the graph bought five more hits at the
cost of another 2,007 unused builds.

This is the [G4 scheduling experiment](../lang_plan.md#where-to-compile)
for [milestones 12 and 13](../project.md#6-milestones-after-m0).
A request here means someone needs the selected revision ready for a
target. Preparing it grants no permission to publish, install or run it.
No transport, remote cache, Pi time or fleet usage was measured.

## What could run

At Garden `0c631bb4aa6fd8dcb975b124063ca7ce4ccecc3d`, the imported
`src` tree was
`3a3339c0deb3f1dee711564e68aa4d58566f9ac0f55b61c03c91033797de3026`.
It had 4,763 functions with bodies. **974 entries, 974 distinct code hashes (P)**.
532 took no arguments and 442 took one. Only 260 were named `main`.
589 entries were in tests, 302 in sys, 68 in std, eight in sketch and
seven in the prelude. Even `printbool` can be a program.

Starting with the shape filter in [run_find_program](../../lang/run.c),
check each candidate in isolation. Require a code hash, [program_arg](../../lang/call.c)
and a successful full G build through emission. The last step rejected
62 additional candidates, including `printbytes` (borrowed string) and
`sys.home.client` (capability without a fixed offset). This counts G
entries. It does not establish that every backend job would succeed,
that the result fits the publication limit, or that a caller can supply
the grants. No candidate is launched by the census.

## One trace for all three policies

Start with no binaries. Take `sys.garden.main` as deployed and
`tests.hello.main` as previously used. After each commit, let the idle
queue drain, then request the following roots in order. Each request
needs its full static closure. Remember the names requested so far.
Keep old binaries through the end. The last step changes the target C
compiler from Homebrew Clang 23.1.5 to Apple Clang 21.0.0 with the same
AArch64 flags, runtime and linker. It leaves source unchanged.

| Step | Requests | Existing entries changing H / P | Demand jobs | Selected ahead + on demand | All ahead |
|---|---|---:|---:|---:|---:|
| Import | Desktop, Hello, Spawn, Clicker | — | 11 | 7 + 4 | 974 |
| Comment on `std.scene.kind` | Clicker | 83 / 1 | 0 | 0 + 0 | 1 |
| Change its length check from `< 4` to `<= 3` | Desktop, Clicker | 83 / 83 | 3 | 3 + 0 | 83 |
| Assert a nonnegative count in Writer | Spawn | 2 / 2 | 2 | 2 + 0 | 2 |
| Add `tests.ahead.main` | New twice | 0 / 0 | 1 | 0 + 1 | 1 |
| Add `tests.ahead.broken` with `assert 42` | Hello, New | 0 / 0 | 0 | 0 + 0 | 0 |
| Switch toolchain | Desktop, Hello, New | 0 / 0 | 8 | 12 + 0 | 975 |

These are exact counts for a **scripted** workload. Five requested names
reached 12 distinct entries including dependencies, 11 of the original
974 plus the new program. They required 17 distinct P and 25 compatible
builds over both toolchains. No inference about personal usage follows
from the number of tests, mains or entries named by other programs.

Desktop is `sys.garden.main`, Hello is `tests.hello.main`, Spawn is
`tests.prog_spawn.main` and Clicker is `tests.clicker.main`.
The desktop needs the gateway, vault, GPU, clipboard and Home session.
The Source binary is an existing content dependency. Follow checked
`prog` edges as [Source](../../apps/source.c) does. Ordinary callees
and `spawn cell` functions compile into their caller. Dynamic choices
can still miss. For example, `tests.prog_spawn.main` names Reader and
Writer. Editing Writer changes its own P and Spawn's P. Reader stays
warm. The broken sibling committed normally and failed its own check
with E008. Hashing the good sibling at that commit still succeeded.

The [bound source hash H](../lang.md#source-identity) includes comments.
After the comment edit 82 changed entries could reuse code after
checking the new source association. The exception was
`sys.home.drawings.main`, which [embeds](../../src/sys/home/drawings.g)
`sourceof sketch.window.main`. A rule to ignore comment edits would
have kept stale bytes. A change to the [toolchain](../source-build.md#from-clicker-to-an-executable)
requires new bindings even with the same P.

## Costs

### Measured host work

Apple M5 Max, macOS 27.2, Darwin 27.2.0, 16 KiB pages. Two runs on a
shared machine, one alongside a large build and one after it. The
second run is the comparison below. Counts and bytes agreed.

| Probe through G emission | CPU seconds | Wall seconds |
|---|---:|---:|
| Import | 12.468 | 12.897 |
| Comment | 3.688 | 3.704 |
| Library | 3.816 | 3.920 |
| Writer | 0.814 | 0.875 |
| New | 0.755 | 0.797 |
| Broken | 0.788 | 0.841 |

These include reading the graph,
checking changed entries and retrying refused candidates. They exclude
commit and backend time. This census is measurement overhead. Neither
demand nor the selected policy needs to enumerate helpers.

For one AArch64 target, run [app-backend](../../tools/app-backend.c)
on emitted C. Measure user plus system CPU of each driver and its
children, monotonic wall time through flattening, binary length and
SHA-256. Price a shared job once across policies. Retained bytes are
logical flat binaries per binding with no eviction, excluding source,
runtime content stored separately, blobs, metadata and allocation
rounding. The binaries themselves are discarded after measurement.

Wall here is the sum of elapsed job times, a model of serial work.
Four workers overlap on the host. Time on the launch path assumes
all prior preparation finished before each request. These totals
exclude graph scans and start, transfer or cache lookup overhead.

| Policy | Jobs | Unused | CPU s | Summed wall s | Wall s on launch path | Retained bytes |
|---|---:|---:|---:|---:|---:|---:|
| Demand | 25 | 0 | 81.33 | 82.00 | 82.00 | 8,592,566 |
| Selected | 29 | 4 | 82.81 | 83.53 | 1.39 | 8,975,584 |
| All, costs estimated below | 2,036 | 2,011 | ≈2,327 | ≈2,356 | 0 | ≈350,995,000 |

Selected moved 80.61 s of backend work out of the modeled wait.
The full sweep could remove only another 1.39 s on this trace.
Waiting for an eager queue to drain would reverse that advantage.

The four unused selected builds were Clicker, Spawn, Writer and
Reader under the second compiler. They cost 383,018 bytes. On
the busy run, demand took 112.54 CPU seconds and 398.17 summed wall
seconds. Selected took 113.98 and 399.64. The first census alone took
17.22 and 128.50. An earlier attempt with a larger sample timed out
on a 120 s host job limit and is excluded throughout.

### Extrapolation

Sample separately on import, for additional keys after edits, and on
the second toolchain. Include every selected or demanded key. Group
the rest by C size below 256 KiB, then doubling the upper bound. Take
the lowest six P in each group below 1 MiB and two per group above or
at 1 MiB, or all if smaller. Multiply each group mean by the group size
and add the fully measured keys. The reported sampling standard errors
treat hash order as random within groups, with a finite population
correction. Two observations can miss wide variation. The same P can
be sampled under both compilers. The estimates assume all unsampled
programs link. Sampling errors exclude variation from system load.

| Cohort | Compiled / jobs | Actual batch wall s | Sample CPU s | Sample bytes | Estimated CPU s ± SE | Estimated summed wall s ± SE | Estimated MB ± SE |
|---|---:|---:|---:|---:|---:|---:|---:|
| Import | 37 / 974 | 29.05 | 109.15 | 11,841,046 | 914 ± 41 | 923 ± 42 | 148.3 ± 7.3 |
| Edits | 26 / 87 | 25.21 | 99.70 | 11,468,318 | 274 ± 14 | 275 ± 14 | 42.5 ± 2.4 |
| Toolchain switch | 38 / 975 | 29.35 | 115.56 | 11,615,072 | 1,139 ± 101 | 1,157 ± 102 | 160.2 ± 8.3 |

All 101 sampled binaries had distinct byte digests. The busy run
estimated 1,335 CPU seconds for import and 2,963 for the full trace,
with the same byte estimates. Avoid attributing differences between
cohorts to compiler choice. Both the inputs and host load varied.

### Guest launch check

Four new incognito, offscreen boots, demand / prepared / prepared /
demand. Garden Linux 7.3.3, 4 KiB pages, four vCPUs, 2 GiB, EL0,
Virtualization.framework without nesting. Measure wall milliseconds
from CLI invocation through return from START, excluding app execution.

| Boot | Explicit build before launch | First Hello | Second Hello |
|---|---:|---:|---:|
| Demand | — | 1,141.17 | 218.16 |
| Prepared | 1,074.56 | 210.74 | 207.86 |
| Prepared | 1,121.12 | 210.95 | 208.02 |
| Demand | — | 1,124.83 | 199.17 |

Preparing Hello saved 930.43 and 913.88 ms on first use. Each boot
compiled once. There was no repeatable second-launch benefit. An
explicit build also returns bytes to the CLI, so starting it at request
time would have increased the wait.

In a fifth boot, run Spawn twice, commit the Writer edit and run Spawn
again. The console showed three jobs, zero, then two including the
children. Commit New, run it, commit the broken sibling and run New
again. One job then zero, 927.80 then 193.37 ms to START. These five
boots exercised **five entry names** from source including the two
children and the newly added function. Four were in the original graph.
Desktop and Clicker requests belong to the replay only.

## Reproduce

On an Apple silicon Mac with the [build dependencies](../running.md#build-dependencies)
and a clean tree, run from the repository root. For the original graph
use the revision above with the measurement files and Makefile change
from this PR. Check the printed tree hash before comparing results.

```sh
gmake -j8
gmake _build/measure-preparation
python3 -u tools/measure-preparation.py
```

The [driver](../../tools/measure-preparation.py) uses `lang graph` in
a temporary directory. The [probe](../../tools/measure-preparation.c)
opens the private store after each commit. It reuses successful checks
at unchanged H within the run. Expect diagnostics for refused entries.
The graph file must fit in 256 MiB, emitted units in 1 GiB, each
graph command in 60 s and each scan in 180 s. The host sample uses at
most four concurrent drivers, 64 jobs per cohort, 300 s per job and a
20-minute backend deadline. These are experiment limits only.

To repeat the launch check, use a fresh instance name and a disposable
copy of `src` without `.base` on each boot. From the root, set `n` to the
name and `tree` to the copy. Use the host monotonic clock around each
CLI process. Wait for the counter line before the next launch. Count
`cc-service: build` lines in `_build/$n.console`.

```sh
_build/garden boot -n "$n" incognito=1 offscreen=1 service=0 network=0 gateway=0 source=1 \
  _build/apps/gateway.g.bin _build/apps/source.bin
_build/garden src -n "$n" import "$tree"
_build/garden src -n "$n" hash main tests.hello.main
# On prepared boots only
_build/garden src -n "$n" build tests.hello.main
# Twice, waiting between calls
_build/garden run -n "$n" tests.hello.main main
_build/garden halt -n "$n"
```

For the fifth boot replace the Hello steps after import with the sequence
above. Use `src open main edit`, then `src put edit <namespace>` and
`src commit edit <step>` for each of the driver's last three edits.
Wait for Spawn's last refusal or New's greeting before proceeding.

## On a configured Garden

A G program with a suitable Channel can own the queue. Treat
[change notifications](../../src/std/gateway.g) as hints. The current
[relay](../../src/sys/gateway/service/source.g) tells Home about agent
writes and can [coalesce names](../../src/sys/gateway/home.g).
It isn't a general subscription to all replicated ref changes. Reread
selected heads on connection or a hint, freeze the revision and
use [ordinary preparation](../source_plan.md#preparing-the-selected-function).
Today a local explicit build can fill the authenticated cache. General
scoped observation and obtaining a [portable result](../sharing_plan.md#reusing-a-build-from-another-machine)
for another installation remain open.

Keep deployed selections and a bounded recent list in the program.
Coalesce by target, recipe, P and toolchain while preserving each checked
source and declaration. Drop superseded queued work, stop on CPU or
storage pressure and defer failed entries until they change. With one
[compiler slot](../source-build.md#the-private-compiler-endpoint), yield
between jobs. An already running build can still make a foreground
request busy. Start with explicit deployments where that delay matters.
No commit hook, stored application index or distributed compiler is
needed to make this scheduling decision.
