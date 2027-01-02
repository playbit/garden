# 2027-01-01, the last conversation's state kept on the GPU, time to a second turn's first token

`tests.llm_ask` in Home's place asks `sys.llm` about a 2,724-token
conversation. It gets a 47-token answer and sends one more message. Times are from
the Go to the first Piece, as the program sees them. The last row says
the same 2,797 tokens in a new conversation, which both builds read whole.

| | `main` | kept state |
|---|---|---|
| First turn, 2,724 tokens | 8,846, 8,796 ms | 8,470, 9,239 ms |
| Second turn, 2,797 tokens | 8,886, 9,104 ms | 136, 160 ms |
| The same in a new conversation | 9,007 ms | 8,765, 9,573 ms |

The kept state read 26 tokens in the second turn. Its answer of 131
tokens was the same text as the new conversation's. The two builds ran
in turn, two boots each. In the first boot `main` ran an older test that
ended after the second turn.

Going on into larger buffers took 3 to 7 ms for histories of 152, 1,085
and 2,893 tokens, and the next 41 tokens 162 to 175 ms
(`tests.llm_engine`).

Of 24 further turns in 12 conversations, with answers up to 400 tokens,
all found their state kept.

## Ids against a whole read

Three prompts of 89, 1,022 and 2,830 tokens were read in two parts on
`main`, cut at 33 places, and 64 tokens decoded. In 24 the ids were the
whole read's. In the other 9 they parted after 27 to 52 ids. In a
second run over 26 of the cuts 7 parted, where the best two logits of
the whole read were 0.01 to 0.24 apart, and once 1.07.

To tell a wrong state from rounding, the 1,022-token prompt was cut both where
`main` may end a chunk and where it never does. The change is that of the
distance between the best two logits, over the ids before they part.

| Cut at | Ids the same | Mean change | Largest |
|---|---|---|---|
| 512 | 52 | 0.394 | 2.404 |
| 768 | 32 | 0.042 | 0.295 |
| 256 | 45 | 0.092 | 0.613 |
| 1,020 | 64 | 0.004 | 0.124 |
| 511 | 27 | 0.392 | 1.937 |
| 510 | 52 | 0.387 | 2.419 |
| 509 | 64 | 0.041 | 0.591 |
| 255 | 64 | 0.032 | 0.594 |
| 1,017 | 45 | 0.112 | 0.618 |
| 1, then one at a time | 64 | 0.047 | 0.608 |

Cuts at multiples of four move the logits as much as the others, so the
difference comes from the chunks' sizes and not from where they start.

## Home

Home on the model answered three requests in one thread. Three repairs
were of finished answers and read 44 tokens each, of 1,047, 1,156 and
1,030. The two later requests read their 671 and 706 tokens whole.

Setup: M5 Max, 128 GB, macOS 27.3, the v6 weights, a Garden VM with four vCPUs
and 2,048 MiB, EL0 cells, offscreen. Base 698bcbf60. Other builds and
VMs ran on the Mac with a load average near 100, so prefill was slower
than the 573 tokens a second measured before.
