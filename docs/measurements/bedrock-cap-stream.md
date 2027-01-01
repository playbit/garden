# 2026-12-30, bounded clone and drop streams, µs per stream

Apple M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB host pages.
Virtualization.framework, nesting off, Linux 7.3.3, 4 KiB guest pages,
one vCPU, 512 MiB. [Track C](../bedrock_plan.md#bounded-clone-and-drop-streams)
on f77374a2a with this change. [Run it](../running.md#bedrock-conformance-and-proofs).

Both drivers read the same private list of requests. Each builds
its own table of results and uses its own returned handles.

- **Channel** starts with a duplex slot. It makes and drops 29 RECV
  clones, then clones twice in succession, using the first new handle
  as the source of the second clone. A stale drop fails. The last
  three drops release the original and both clones. The final drop
  drains 120 queues, unbinds two tables and frees 120 pairs.
- **Space** repeats eight groups of eight operations. Each group
  installs and refunds two snapshot clones and gets four refusals.
  The first successful drop also drains two queues. The original
  slot stays charged.
- **Chain and mixed** run the [three requests](bedrock-clone-discard.md)
  from the earlier trial through the same drivers. Both drop requests
  are prepared before the timer starts. Resolving the clone result
  stays inside the timer.

Three boots of the same isolated executable, ten pairs per case per
boot, C first in odd pairs and the shell with G first in even pairs.
The table gives medians and ranges at 24 ticks per µs. Each sample
covers one uninterrupted stream, including dispatch, recording results
and effects, all mailbox passes and any scheduling delays on the busy
host. It excludes fixture setup, prefix replays, state comparisons and
callback delivery.

| Case and path | First boot | Second boot | Third boot |
|---|---:|---:|---:|
| Channel, C | 11.875 (11.417–12.542) | 11.729 (10.875–12.708) | 11.792 (9.167–36.375) |
| Channel, shell and G | 21.146 (19.625–25.083) | 20.771 (19.833–25.833) | 21.833 (18.833–25.500) |
| Space, C | 5.333 (4.042–5.917) | 5.292 (5.000–6.083) | 5.396 (5.083–6.125) |
| Space, shell and G | 10.271 (8.708–12.083) | 9.479 (6.792–34.167) | 9.917 (7.625–11.333) |
| Chain, C | 10.354 (10.042–11.458) | 10.167 (9.208–11.125) | 10.521 (10.208–11.917) |
| Chain, shell and G | 17.208 (16.125–76.583) | 17.500 (15.417–22.042) | 18.521 (15.625–189.583) |
| Mixed, C | 8.062 (6.875–8.750) | 7.729 (6.750–8.917) | 7.771 (7.292–8.500) |
| Mixed, shell and G | 13.812 (12.083–17.250) | 13.396 (11.458–17.333) | 13.917 (12.583–16.708) |

| Case | Requests | Median paired G/C (range) | Pairs with G slower (of 30) |
|---|---:|---:|---:|
| Channel | 64 | 1.79 (0.55–2.16) | 29 |
| Space | 64 | 1.90 (1.12–6.83) | 30 |
| Chain | 3 | 1.70 (1.31–18.57) | 30 |
| Mixed | 3 | 1.78 (1.29–2.29) | 30 |

Live Bedrock stays in C. No timing budget changed.

## Returning stack bounds

The linked calls and Clang 23.1.5 static frames give 96 bytes for
the C driver and 128 for the shell driver. The G stream decision
uses 16 bytes and returns before dispatch. Up to 129 calls to it
share that space. Its linked code occupies 628 bytes.
Each [clone](bedrock-clone-discard.md#returning-stack-bounds)
or drop returns before the next request.

The largest bounds come from a drop with the
[three passes](bedrock-mailbox.md#returning-stack-bounds).
C uses at most 96 + 48 + 272 = 416 bytes. The shell with G uses
at most 128 + 144 + 528 = 800 bytes. These bounds exclude the timer,
ABI probe and fatal diagnostics. The 64 requests and their results
occupy 4,608 and 512 bytes respectively in each static fixture.
