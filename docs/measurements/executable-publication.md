# 2026-12-17, peer progress during executable publication

M5 Max, macOS 27.2, 16 KiB host pages. Garden Linux 7.3.3 with 4 KiB
pages, four vCPUs, 2 GiB, EL0 without nesting. Alternate fresh incognito
boots of `e8e02530` and the implementation here. Five pairs after the
host build finished. Another guest was building or booting the desktop
during parts of the series. Timings include descheduling.

## Does another cell get through?

Use a disposable init built like [the boundary test](https://github.com/playbit/garden/blob/81a7dba5ceb3a9a2ef50b3deb284de667f0b9ad9/tests/publication.c).
Start a peer with the ordinary wiring before publishing. Supply a fresh
frozen image each time, one new binding followed by 23 identical images.
Each duplicate requires both a SHA-256 and a comparison through the last
byte. Take `cell_ticks()` immediately before and after each call. Construct
the images and compute the expected digest outside those intervals.

In the peer run Hello's million synchronous NOPs. Sample the same 24 MHz
counter before every hundredth call. Print samples only after the loop.
Count a group of 100 only if **both** sampled endpoints fall inside the
same publication. On the fifth main boot the first sample came after the
first call. I repeated the fifth group of three probes and kept the
original Hello pair. Samples bracketed each series used below. This
measures a lower bound on peer work during each call. Run the 4 MiB case on the new build only
after each pair. Each row covers 120 calls. Report medians and ranges.

| Image | Calls with a complete peer group | Peer groups per call | Publication, µs |
|---|---:|---:|---:|
| 2 MiB before | 0 | 0 (0–0) | 1,546 (670–2,196) |
| 2 MiB after | 120 | 12 (4–14) | 1,544 (672–2,003) |
| 4 MiB after | 120 | 25 (10–29) | 3,120 (1,347–4,343) |

## Ordinary doorbells

Boot [Hello](../../tests/hello.c) alone before each 2 MiB probe. Each boot
measures one million synchronous NOPs and one million batched NOPs.
Synchronous NOPs in ns, in order, were 1,113, 1,246, 1,140, 1,142 and
1,187 before (median 1,142) and 1,165, 1,197, 1,176, 1,123 and 1,195
after (median 1,176). Batched medians were 5 ns in both builds (5–7
before, 5–6 after).

A first series of three pairs ran alongside a full host build. The peer
completed a group during 0/72 calls at 2 MiB before and 72/72 at each
size after. Median groups per call were 0, 12 and 25 respectively. Median
synchronous NOPs were 1,230 ns before (1,226–1,262) and 1,228 ns after
(1,227–1,592). Batched medians were 6 ns in both builds. The experiment
shows progress while the verifier runs. It does not establish a scheduling
guarantee or a speed change for ordinary doorbells.
