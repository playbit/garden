# 2026-12-14, same-cell Channel placement, round trip and creation

Garden `a607c099`, M5 Max (Mac17,7), macOS 27.2 with 16 KiB pages,
Linux 7.3.3 with 4 KiB pages, EL0 cells, nesting off. Four vCPUs and
2,048 MiB in each headless incognito VM. The cell counter ran at 24 MHz.

Compare two coroutines in **one cell**. A uses the ordinary G runtime.
B uses the same generated C with a call to `g_promote(ch)` just before
`g_chan_new` returns, failing the run on refusal. This creates the
Bedrock pair and counts the reader while the Channel is empty. Both
ends stay in the cell. No queued values move. Both binaries use the
same image, compiler and cell runtime objects.

| Quantity | A, direct | B, through Bedrock |
|---|---:|---:|
| Rendezvous round trip, ns | 19.40 (19.13–19.41) | 4,721 (4,610–4,840) |
| Cell exits over the whole million-round-trip boot | 7 | 4,000,015 |
| Depth-eight send and receive, ns per value | 15.05 (14.51–15.33) | 2,246 (2,242–2,443) |
| Create and drop a rendezvous pair, ns | 5.85 (4.73–6.56) | 4,430 (4,398–4,526) |

Medians (minimum–maximum) of three boots per variant. The first two
rows use [tests.ping_pong](../../src/tests/ping_pong.g), one million
checked round trips. The ratio of median times is 243. The direct
case makes no exit per exchange. The forced case makes four. The
[send and receive optimization](../../lang/crtbedrock/send.c) cannot
put the cell to sleep while another coroutine is runnable. In a
separate control boot, `tests.ping` across **two cells** took 2,634 ns
per round trip and the cells reported 1,023 and 1,013 exits over the
1,000-round-trip run.

## Method

Build with `gmake`. Emit the benchmark with `_build/lang build src
tests.ping_pong.main`. For B, forward-declare
`static int g_promote(struct g_chan* ch);` before `g_chan_new` and add
`if (!g_promote(ch)) G_FAIL("channel create failed\n");` after
`ch->live = 1;` in that function. Build each generated file with
`_build/app-backend --direct _build/app.env FILE.g.c DIR` using a
fresh directory for each. Boot `./run.sh incognito=1 DIR/app.bin`.

For the last two rows a temporary G program warmed up with one
exchange, then ran 50,000 checked round trips (21.25 ns and 4,609 ns
at the medians) and joined the echo coroutine. In the same boot it
timed 6,250 batches of eight consecutive integers sent to a depth-eight
Channel and read back in order by the same coroutine. It then timed
50,000 creations of an unbuffered integer Channel, dropping writer
and reader in that order each iteration. The creation time includes
the empty promotion in B and reuse of Bedrock's queue storage.

Run the temporary program A B B A A B, then the million-round-trip
benchmark A B B A A B. All twelve completed and checked their results.
One `tests/hello` boot before and one after gave 1,052 and 1,039 ns
per synchronous NOP and 5 ns per batched NOP both times. The image
was unchanged. These controls do not replace the current hello series.

## What requires local support

In the fresh build, 5 of 340 emitted `g_chan_new` calls under
`_build/obj/apps` had both size and element size zero in the matching
`g_msgs` descriptor. Two carry `opt arr byte` in the gateway. Three
carry WGPU events in the compositor, Home and the LLM app. Under
`_build/obj/tests`, 26 of 2,834 calls had such descriptors and three
more exceeded depth 16. These count generated call sites, including
repeated library code. Having a wire descriptor alone proves neither
escape nor that the actual payload and rights can cross.
