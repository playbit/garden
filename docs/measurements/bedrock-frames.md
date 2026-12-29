# 2026-12-28, isolated Bedrock stack checks, bytes on returning paths

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Run the trials](../running.md#bedrock-conformance-and-proofs)
on a26529f2e with the updated checks. Clang 23.1.5 static frame reports
and linked instructions give two changes to the isolated C shells.
The timer, ABI probe and fatal diagnostics are outside the bounds.

- In [clone reservation](bedrock-reserve.md) the reclaim check
  `share_own_fits` uses 48 bytes, up from 16. It has no returning
  callees. Table growth still uses 64 in a separate call. Reservation
  stays within 176 bytes for C and 144 for the shell with G. The later
  [admission check](bedrock-admit.md) returns within the same overall
  bounds of 256 and 224 bytes respectively.
- In [standalone pair teardown](bedrock-teardown.md) the shell loop
  uses 176 bytes, up from 160. With 176 for release and 16 for its G
  call this raises the bound from 352 to 368. C still uses at most 192.
  The combined discard trial already used a 176-byte loop frame.

Three boots repeated the standalone teardown workload of 8,192 pairs
per sample, ten alternating pairs of samples per boot. The median
within-pair G/C time ratio was 1.17 (0.88–1.75) with both ends listed
and 1.37 (0.86–1.99) with one end held. The shell with G took longer
in 26 and 29 of the 30 pairs respectively. No live budget changed.
