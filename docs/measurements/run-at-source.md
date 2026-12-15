# 2026-12-15, garden run, agent turns and bytes

A named run of `tests.hello.main` at `main` took one START turn on a fresh
connection. Cold and warm runs sent 1,656 bytes and received 88. The reply
carried the executable digest, the exact cell target and DONE.

| Operation | Before, sent | Before, received | After, sent | After, received |
|---|---:|---:|---:|---:|
| PING | 16 | 16 | — | — |
| SOURCE HASH | 1,384 | 97 | — | — |
| SOURCE EXPORT | 1,384 | 3,939,574 | — | — |
| SOURCE BUILD | 1,384 | 62,148 | — | — |
| PUSH | 62,140 | 80 | — | — |
| START | 280 | 48 | 1,656 | 88 |
| Total | 66,588 | 4,001,963 | 1,656 | 88 |

The CLI still checks availability and prepares assets as needed when given a
source hash alone. Those requests precede the checked START. The table
measures the named path.

## Elapsed milliseconds

Medians and ranges of three boots per client and delay. Cold is the first
run after import, warm is the second on that boot. Compiler logs showed one
job cold and none warm. The Mac was shared with other builds and VM tests.
Timing varied enough that differences between delay settings include noise.

| Added delay per turn | Cache | Before | After |
|---|---|---:|---:|
| 0 ms | Cold | 1,805 (1,434–1,986) | 811 (805–1,160) |
| 0 ms | Warm | 893 (810–1,219) | 164 (158–190) |
| 25 ms | Cold | 1,701 (1,603–2,075) | 830 (829–1,075) |
| 25 ms | Warm | 1,010 (945–1,230) | 190 (186–210) |

## Method

Apple M5 Max, macOS 27.2, 16 KiB host pages, Linux 7.3.3 with 4 KiB
pages, 2 GiB guest, EL0 cells, nesting disabled. Alternate the CLI from
481c8510 and the CLI from defde457 against the same image and graph
from defde457. These measurements preceded the Bedrock compatibility
check for graph starts and the merge of #308 and #309.
Each client gets a new offscreen incognito boot with networking and the
agent service disabled, gateway at 0 and Source at 1. Import a copy of
`src` without `.base`. Wait for Hello to exit before the next launch.

Forward a second instance socket to the guest's agent socket. For each
request read its eight-byte header and payload, optionally sleep 25 ms,
then forward the record. Relay replies immediately through PONG or DONE.
Count both directions including headers, excluding unsolicited EXITED and
WAITING records. Time the CLI process from launch through return from
`garden run -n <proxy> tests.hello.main`, without waiting for completion.

The original image and tree at 481c8510 also took six turns in a separate
baseline. Its source export was 256 bytes smaller, for 4,068,295 bytes total.
