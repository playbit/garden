# 2026-12-15, owned program arguments, startup time and space

Compare main at `9a82402b` (through #319, with only documentation
added by #320) with direct arguments timed at `028abb54`.
M5 Max Mac17,7, Darwin 27.2.0,
16 KiB host pages. Garden Linux 7.3.3, 4 KiB pages, Apple
Virtualization.framework, four vCPUs, 2,048 MiB, EL0, no nesting.
Each run uses an incognito disk. Hello timed one million NOPs per
mode in one boot per build. Sync was 1110 and 1101 ns per round
trip, batched was 5 ns per operation on both.

## Reproduce

Build both checkouts with `gmake`. From the new checkout with
`base` pointing to the built main checkout, run

```sh
python3 tests/entry-bench.py "$base" --build-only
python3 tests/entry-bench.py "$base" --memory
(cd "$base" && ./run.sh incognito=1 _build/tests/hello.bin)
./run.sh incognito=1 _build/tests/hello.bin
python3 tests/entry-bench.py "$base" --reuse --runs 7
for root in "$base" .; do
    llvm-size "$root"/_build/entry-trial/*/{trial,bench}/app.elf
done
```

[The benchmark](../../tests/entry-bench.py) builds both sides with each
checkout's own direct backend. A is main and C is direct. The time covers
argument setup, spawn of a separately compiled, pre-enrolled program,
startup to READY, exit and await. Each guest discards the first start
and measures the next 32 together with `monotime`. Alternate which
checkout boots first in each pair. Each entry gives the median and
range of seven guest averages in µs per start. The two size columns
give flat binary bytes for target / caller.

| Case | Main µs | Direct µs | Main bytes | Direct bytes |
|---|---:|---:|---:|---:|
| quiet | 263.72 (254.91–273.35) | 263.12 (252.40–395.02) | 57,652 / 66,880 | 57,700 / 64,508 |
| reader | 286.98 (268.09–294.06) | 282.87 (262.73–315.03) | 61,636 / 66,832 | 61,828 / 67,996 |
| writer | 281.77 (274.12–454.01) | 268.97 (259.68–281.15) | 60,948 / 66,848 | 60,980 / 67,964 |
| mixed | 293.44 (284.11–313.54) | 291.69 (279.49–340.04) | 65,804 / 72,304 | 62,042 / 69,340 |
| maximum | 328.84 (294.53–349.96) | 321.82 (281.17–680.11) | 65,604 / 72,848 | 61,476 / 70,158 |

Quiet uses the previously required dummy byte reader on main.
Reader and writer drop one end of an integer stream. Mixed uses
a scalar, window and drawing pairs and a present optional audio
writer. Maximum uses eight live writers and 3,936 inline bytes.
On main the two records pass through a prefilled depth-one Channel.
The ranges overlap. Treat the medians as costs of complete launches
on this machine. The test cannot resolve a small change to admission alone.

## Single-end cost

The reader and writer targets add 192 and 32 bytes over main.
Their callers add 1,164 and 1,116 bytes. A descriptor for the entry
endpoint made the generic send, receive and stash paths retain attachment
processing even when the only stream carried integers. The emitter now
records whether any Channel message can carry handles, including on
endpoints imported through an argument. The same argument descriptor,
first message, validation and ownership paths serve all calls. A plain
Channel still rejects unexpected attachments.

For a controlled comparison set `G_CHANNEL_CAPS` to 1 in the
generated `entry.c` files in the reader and writer directories
under `_build/entry-trial`. Relink with the same
`_build/app-backend --direct _build/app.env SOURCE NEW_DIRECTORY`.
This retains the general attachment paths even for integer streams.

| Binary | Full attachment dispatch | Pruned | Saved bytes |
|---|---:|---:|---:|
| Reader | 64,820 | 61,828 | 2,992 |
| Writer | 64,436 | 60,980 | 3,456 |
| Reader caller | 69,740 | 67,996 | 1,744 |
| Writer caller | 69,564 | 67,964 | 1,600 |

The real Sketch launcher went from 996,788 to 999,612
bytes and its client from 337,908 to 339,500.
Bedrock went from 400,736 to 401,560 bytes and C init from
157,816 to 158,104 bytes.

## Storage and copies

The probe samples the live share charge and the starter's local handles
through `std.instance.inspect`. The child replies once before the old
reader would drop, then again after that drop. This measures checkpoints
in one boot per build, not RSS or a continuous high-water mark.

| Checkpoint | Main bytes / handles | Direct bytes / handles |
|---|---:|---:|
| Before and after the call's scope | 3,145,728 / 5 | 3,145,728 / 5 |
| Five resources prepared | 3,497,028 / 15 | 3,497,028 / 15 |
| Immediately before spawn | 3,567,288 / 11 | 3,497,028 / 15 |
| First reply | 6,714,339 / 11 | 6,644,079 / 11 |
| Second reply | 6,644,079 / 11 | 6,644,079 / 11 |

The peak sampled charge falls by 70,260 bytes. The caller retains
all five gifts until admission. Removing one auxiliary pair frees
16 reserved FIFO positions, one of which held the value. Import
uses one existing 4 KiB CQ slot until the receiver takes it. The
16-page queue is unchanged. Boot info shrinks from 136 to 128 bytes.
A spawn request grows from 448 to 480 bytes. The G caller reuses its
bounce buffer and keeps a 224-byte transfer descriptor. Bedrock has
room on its stack for eight argument moves plus a separate sync endpoint.
C init's reusable desktop offer is 216 bytes. No cell reserves another
maximum payload. In the reader and mixed ELFs, caller BSS went from
1,865,696 to 1,866,416 bytes (+720). Target BSS went from 1,861,520
to 1,861,504 bytes.

Count full payload copies in the implementation, excluding expression
temporaries, descriptors, handle operations and any extra stash copy.
Main copies the mixed and maximum values into sender scratch, a FIFO,
a completion and the receiver. Direct [preparation](../../lang/crtbedrock/spawn.c)
and [delivery](../../bedrock/mailbox.c) skip the FIFO. That takes
224 to 168 bytes for mixed and 16,000 to 12,000 for maximum. One
endpoint goes from passing a handle alone to three copies of its
eight-byte slot. Empty has no payload. C init already owns the
desktop value in cell RAM so its payload needs two copies.

Program resolution can park while another coroutine mutates the
original. In a program with coroutine spawns, a variable-sized argument
that does not already own temporary storage takes a snapshot on a
statement stack before lookup. That can cost one extra local copy of
its live data. The fixed-size benchmarks above need no such stack.

## Implementation size

Using `git diff --numstat 6c854ae9`, count hand-written production
code separately from docs, scripts and tests. The compiler (`lang/`
excluding `test*` and `crt*`) adds 468 lines and deletes 586. The
generated runtime sources (`lang/crt*`) add 176 and delete 103.
Bedrock excluding tests adds 91 and deletes 58. The cell ABI and
helpers add 46 and delete 31. Init and Source add 110 and delete 74.
G callers and libraries outside tests add 106 and delete 172. The
Mac trailer check changes one line. The MCP instructions add four
lines and delete three. The compiler no longer searches
the call graph for an endpoint or recognizes desktop layouts. Init
still checks its own desktop protocol, prepares restricted endpoints
and retains them across a parked replacement. The runtime has one
argument validator and separate refusal rules for spawn and independent
admission.
