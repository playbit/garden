# 2026-11-10, M7 A1: the gpu cell and the streams

docs/m7.md 4 and 6: `apps/gpu` relays between its clients and the GPU
ring, and `vzrun` gives each stream a wire server of Dawn's. Nothing in
`sv` changed and nothing here is on the cell-to-`sv` path; the numbers
are what the relay costs a client. Apple M5 Max (Mac17,7), macOS 27.2,
the Garden image (Linux 7.3.3) under Virtualization.framework, 4 KiB
host pages, 4 CPUs, 2048 MiB, Dawn at chromium/7895 on Metal, every
boot on a clone of the store. The Mac was not idle.

`./run.sh incognito=1 gpu=0 _build/apps/gpu.bin _build/apps/gpuclient.bin
_build/apps/gpuclient.bin _build/apps/gpuclient.bin`. The client of
stream 3 asks Dawn for an adapter, a `GPU_WIRE` frame of 72 bytes, and
takes the answer, one of 648, in three ways: 200 times one after the
other, sleeping until each answer; 6,000 times before it takes an
answer; and 60,000 times as fast as it can write them, a request a
frame, which is more than its queue holds.

| Measure | |
|---|---|
| a request and its answer, one at a time, three runs in a row | 138 / 133 / 131 µs |
| the same over sixteen runs of the day, with one to three clients | 107 to 173 µs |
| a knock on the GPU port and a note to the client, per request one at a time | 1 and 1 |
| 6,000 answers, 3,888,000 bytes, through the queue of 2 MiB | every one, in order; 1 frame waited in the `gpu` cell for the client's room |
| 60,000 requests, 4.8 MB, through the client's queue of 2 MiB, six runs | 1,594 to 2,079 ms, 27 to 35 µs each; 17,983 to 32,328 of them waited for room |
| the same from two clients at once, two runs | 7,941 and 7,941 ms; 7,271 and 7,280 ms |
| exits for the whole run, the client and the `gpu` cell | 42,268 to 54,866 and 44,623 to 55,788 |

One at a time, every hop sleeps and is woken: the client's note wakes
the `gpu` cell, its knock wakes `vzrun`, which has spun its 50 µs out
since the last frame, and the `gpu` cell's note wakes the client;
only the `gpu` cell is still spinning when the answer comes. That is a
knock and a note per request, as counted, and the time is the sum of
those wake-ups, each of the size the ring's sleeping round trip has (85
to 100 µs for two on these boots) and a message round trip between
cells has (63 µs batched, `apps/ping` the same day). What Dawn takes for
the request itself was not measured apart.

The 6,000 pipelined requests, written into a queue with room, cost the
client 5 notes. The 60,000 do not fit: once the client's queue is full
it waits for room, every answer that arrives is a note that wakes it,
and it finds room for about one request more. So most of that part's
exits are a note and a wake-up per request, on both sides, and 27 to
35 µs is their price. One run of seven went another way: the whole
test in 978 ms with 2,215 notes from the `gpu` cell where the others
have 43,684 to 55,008, the two cells having found a rhythm in which the
client slept less often; nothing in the design asks for it. The test
sends a request a frame; a client that batches sends a frame's worth of
commands in one. The independent
review's own client sent 7,281 requests a frame and got 2.2 million
through in under five seconds, about 2 µs a request.

`apps/gpuring`, the transport alone, after this change: 303 to 331 ns
a round trip with both sides awake, 85 to 100 µs with both asleep, 1,061
exits for 312,073 round trips, as before it.

Not measured: a frame near `GPU_FRAME_MAX` through the relay by this
change's own test, which is copied twice in the `gpu` cell; throughput
in bytes; and anything with a device, which no client of this step can
ask for.
