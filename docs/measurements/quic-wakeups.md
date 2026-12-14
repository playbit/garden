# 2026-12-13, G timed selects, QUIC wakeups and verified throughput

[The deadline change](quic-deadline.md) replaced the UDP timer with a
timed select. Two costs show up in the scheduler. A select already made
ready by a message still counted as sleeping until it ran, so dispatch
could read the clock to check an empty timer set. And each timed scheduler
wait needed another doorbell to sample the clock, even if an event ended
the wait.

[The fix](../../lang/crt.c) retires the deadline when the select becomes
ready. [The runtime](../../cell/hcall.c) queues the existing CLOCK behind
WAIT. When only one slot is free the ring can still split the two.
[Bedrock](../../bedrock/cell.c) allows the same thread hand-off with
that trailing CLOCK. The timestamp follows the wait, including a wait
that completed immediately. Due selects still wake in deadline order
before the scheduler hands out events.

The repeatable saving is fewer exits. In all ten comparisons Fixed
used fewer than Main, #248 and #254 on both upload and mixed.
The earlier end-to-end regression did not reproduce consistently
on the controls. I cannot attribute the entire gap to these trips
or claim a reliable throughput gain.

## Method

M5 Max, macOS 27.2, 16 KiB host pages. Garden Linux 7.3.3
(`bb03cd07…b879`), 4 KiB guest pages, four vCPUs, 2 GiB, EL0, no
nesting. One shared Mac, VZ NAT, local peers. Host load is the one-minute
average at block start. Unless noted, tables report medians [min–max] from three
boots per column per workload, two VMs per AP trial. Keep the
sittings separate given the change in load.

#248 is `27722c44`, #254 is its original follow-up head `786161e3`.
Main is `d575165b`, including intervening changes. Fixed is `7cee4a8d`.
Use Main vs Fixed to isolate the scheduler patch. Each block boots
hello, then runs the [native Go peer](../../tests/quic/peer) with
the corresponding provider and the same #248 C caller source. Verify
32 MiB after a 256 KiB warmup, including FIN and receipt in elapsed
time. Mixed probes a second stream with 512 one-byte round trips before
bulk and another 512 during it, one per 64 KiB. Each percentile is the
median of the corresponding per-boot percentiles. Exits count provider
task exits to Bedrock over its lifetime.

Last in each block is the [sustained AP test](ap-sustained.md) from
`14022a27`, using garden-ap `5ece0831` and its local UDP forwarder.
Two Garden instances, disposable same-account identities, 8,192 ordered
4,000-byte records, 31.25 MiB counted once. The fixture and its own G
runtime stay fixed so this measures the changed provider and Bedrock.
The Channel limit stays at four attached records. No pacing, stream,
TLS or AP changes.

## Complete ordinary comparison

Order per round was Main, Fixed, #248, #254, then the reverse, then
#248, Main, #254, Fixed. No diagnostic counters in these images.

| Median [range] | #248 | #254 | Main | Fixed |
|---|---:|---:|---:|---:|
| Host load | 19 [14–26] | 21 [12–23] | 15 [13–36] | 18 [12–32] |
| Hello sync ns | 1,115 [1,114–1,142] | 1,089 [1,070–1,114] | 1,105 [1,099–1,111] | 1,233 [1,068–1,457] |
| Hello batched ns | 5 [5–5] | 5 [5–6] | 5 [5–5] | 6 [5–8] |
| Upload MiB/s | 34.21 [28.97–35.85] | 33.86 [25.36–37.37] | 33.15 [29.36–35.44] | 27.15 [18.85–38.18] |
| Upload exits | 192,742 [188,974–194,042] | 189,881 [188,700–196,137] | 192,639 [187,305–195,880] | 167,259 [165,163–168,227] |
| Upload drain µs | 183 [161–242] | 229 [177–274] | 175 [165–210] | 299 [166–301] |
| Upload retries | 0 [0–4] | 0 [0–0] | 0 [0–0] | 0 [0–0] |
| Mixed MiB/s | 31.36 [29.08–35.21] | 28.93 [23.10–35.28] | 30.41 [26.48–33.31] | 22.93 [19.53–34.82] |
| Mixed exits | 209,228 [207,421–210,112] | 217,543 [212,645–217,701] | 216,233 [214,945–216,545] | 185,142 [184,868–186,564] |
| Unloaded p50 µs | 115 [110–134] | 130 [128–200] | 124 [123–138] | 160 [111–196] |
| Unloaded p95 µs | 145 [145–165] | 176 [169–253] | 150 [148–174] | 197 [138–260] |
| Unloaded p99 µs | 162 [152–251] | 213 [185–295] | 165 [156–206] | 223 [159–291] |
| Loaded p50 µs | 159 [140–175] | 173 [141–223] | 170 [152–187] | 221 [141–233] |
| Loaded p95 µs | 209 [178–227] | 234 [176–288] | 215 [184–254] | 276 [182–450] |
| Loaded p99 µs | 229 [217–251] | 291 [187–334] | 238 [204–286] | 301 [210–2,232] |
| AP MiB/s | 5.44 [4.57–6.01] | 4.88 [4.84–5.90] | 5.28 [4.97–5.44] | 5.41 [5.04–6.13] |

All 36 workloads completed. Even hello slowed in the last Fixed
block. The patch reduced exits in every round. These three rounds
alone show slower median upload and mixed throughput on Fixed, with
the AP median between #254 and #248.

## Balanced upload and mixed repeat

I repeated the two native-peer workloads without AP, with four boots
per arm and each build in each position once. In the order above
the columns are A, B, C, D. The rounds were ABDC, BCAD, CDBA and
DACB. Each ordered pair appears once within rounds.

| Median [range] | #248 | #254 | Main | Fixed |
|---|---:|---:|---:|---:|
| Host load | 11 [10–16] | 12 [9–15] | 12 [9–13] | 11 [10–14] |
| Hello sync ns | 1,127 [1,115–1,160] | 1,104 [1,082–1,109] | 1,114 [1,107–1,129] | 1,127 [1,120–1,141] |
| Hello batched ns | 5 [5–6] | 5 [5–5] | 5 [5–5] | 5 [5–6] |
| Upload MiB/s | 29.62 [26.22–29.98] | 30.04 [27.71–34.23] | 32.66 [25.42–37.17] | 29.61 [29.36–37.09] |
| Upload exits | 191,050 [189,785–193,271] | 192,064 [190,308–194,893] | 191,524 [187,899–193,924] | 168,088 [166,085–169,452] |
| Upload drain µs | 198 [185–209] | 192 [169–241] | 202 [159–226] | 230 [188–248] |
| Upload retries | 0 [0–0] | 0 [0–0] | 0 [0–1] | 0 [0–0] |
| Mixed MiB/s | 28.48 [25.57–31.69] | 28.36 [22.86–31.45] | 29.77 [24.62–34.21] | 28.11 [28.00–28.61] |
| Mixed exits | 208,740 [208,072–210,075] | 215,498 [214,800–216,795] | 214,464 [211,390–219,837] | 186,773 [184,671–187,236] |
| Unloaded p50 µs | 123 [114–142] | 134 [125–137] | 132 [121–168] | 130 [116–132] |
| Unloaded p95 µs | 167 [142–200] | 168 [160–197] | 166 [144–224] | 163 [151–221] |
| Unloaded p99 µs | 213 [166–259] | 188 [186–238] | 193 [154–249] | 196 [176–278] |
| Loaded p50 µs | 177 [156–193] | 180 [145–215] | 174 [137–211] | 181 [170–184] |
| Loaded p95 µs | 239 [212–274] | 247 [184–294] | 219 [165–281] | 236 [235–256] |
| Loaded p99 µs | 281 [261–323] | 305 [211–359] | 241 [193–342] | 267 [261–302] |

All 32 workloads completed. The balanced repeat put upload within
0.01 MiB/s of #248 and loaded p99 38 µs below #254. Main still had
higher median throughput and lower loaded p99 than Fixed. The ranges
overlap. The four rates and RTTs describe this sitting only.

At 100 MiB/s the balanced 168,088 exits per 32 MiB would consume
525,275 exits/s. At the measured 1.127 µs synchronous hello cost that
is 59% of one second in round trips alone. This is a scale estimate.
Real waits can park, and work on other cores can overlap. The measured
11.54 ms of task CPU per MiB in the diagnostic run would also require
1.15 cores at target on a single-threaded provider. Do not add those
two estimates. Four 4,000-byte credits cover 153 µs at target. At
5.41 MiB/s they cover 2.82 ms. The next experiment should timestamp
packet input, write admission and cumulative Taken return on the same
endpoint to separate CPU cost from time waiting for credit.

## Earlier, heavily loaded sitting

Order was #248, #254, Main, Fixed, then reversed, then #254, #248,
Fixed, Main. One Fixed mixed boot failed to acquire a route and was
retried. A local helper named inspect.py shadowed Python's standard
library and prevented ten AP starts. The first two AP rates were
2.45 (#248) and 3.41 (#254) MiB/s. I renamed the helper and repeated
all four builds above.

| Median [range] | #248 | #254 | Main | Fixed |
|---|---:|---:|---:|---:|
| Host load | 123 [110–179] | 126 [117–149] | 129 [97–133] | 123 [103–125] |
| Upload MiB/s | 13.68 [9.56–22.37] | 15.17 [12.99–23.49] | 14.06 [12.15–23.97] | 13.23 [11.73–26.36] |
| Upload exits | 185,158 [183,724–189,800] | 192,170 [191,505–192,753] | 195,823 [191,006–195,942] | 166,361 [166,117–167,037] |
| Mixed MiB/s | 20.24 [11.73–24.78] | 13.50 [11.47–21.50] | 13.33 [12.38–22.01] | 13.60 [11.43–24.46] |
| Loaded p99 µs | 562 [299–2,824] | 2,410 [392–3,117] | 2,665 [379–3,623] | 2,891 [342–4,648] |

## Where the work went

Separate instrumented 32 MiB uploads on #248, #254 and Fixed, then
the reverse, then #254, #248 and Fixed. All nine completed. Count
SYS_OP_CLOCK and SYS_OP_TIME in dispatch. These exclude Bedrock's
internal clock reads. Count G parks in g_sel_park, including selects
that another coroutine can satisfy without a cell wait. Count WAIT
attempts at op_wait minus resumed drains, actual parks where the cell
enters CELL_WAITING, and deadline wakeups in cell_step. Every park had
a matching resume. Count cell_wake notifications separately from
successful futex waits on the cell thread. EAGAIN means the wake
raced ahead of the wait. A successful futex wake does not measure
time off CPU. Count timer submissions and expiry records in #248's UDP
driver. All counts include setup and drain. The G summary adds an
output doorbell. CPU and peak RSS come from wait4 for the provider
task alone, excluding Bedrock, caller, host and relay.

| Per upload | #248 | #254 | Fixed |
|---|---:|---:|---:|
| Instrumented MiB/s | 18.54 [17.76–22.9] | 16.29 [16.15–25.42] | 22.72 [21.33–24.85] |
| Provider exits | 188,921 [187,077–195,590] | 192,701 [191,506–196,433] | 168,879 [167,801–169,043] |
| Monotonic reads | 81,293 [78,780–83,147] | 115,443 [113,375–115,955] | 101,536 [101,227–101,599] |
| Wall reads | 15,964 [14,709–16,642] | 14,525 [14,186–16,537] | 16,495 [15,779–16,529] |
| Finite until checks | 0 [0–0] | 29,525 [28,789–30,880] | 30,815 [30,096–31,134] |
| Immediately due | 0 [0–0] | 14 [0–15] | 8 [7–9] |
| G select parks | 30,144 [29,804–30,711] | 29,512 [28,775–30,881] | 30,808 [30,090–31,126] |
| Timer scans with a reading | 0 [0–0] | 38,532 [34,964–40,834] | 21,159 [20,672–23,005] |
| Parked selects woken by time | 0 [0–0] | 18 [0–33] | 8 [5–25] |
| WAIT calls | 12,511 [9,353–13,102] | 13,638 [8,780–14,936] | 11,005 [10,250–12,477] |
| Bedrock parks | 8,438 [5,408–8,506] | 9,543 [4,818–10,600] | 6,619 [5,843–7,955] |
| Deadline wakes in cell_step | 0 [0–0] | 0 [0–2] | 0 [0–2] |
| cell_wake calls | 8,439 [5,409–8,507] | 9,544 [4,819–10,599] | 6,618 [5,844–7,956] |
| Successful futex wakes | 8,432 [5,391–8,485] | 9,525 [4,785–10,579] | 6,585 [5,817–7,931] |
| Futex timeouts | 0 [0–0] | 0 [0–1] | 0 [0–1] |
| Futex EAGAIN | 17 [6–21] | 19 [18–33] | 26 [24–32] |
| UDP timer submissions | 31,379 [29,607–31,867] | 0 [0–0] | 0 [0–0] |
| UDP expiry records | 61 [35–90] | 0 [0–0] | 0 [0–0] |
| Task CPU ms/MiB | 13.19 [11.12–14.42] | 13.16 [10.87–13.99] | 11.54 [10.95–11.76] |
| Peak RSS KiB | 13,060 [12,932–13,060] | 12,980 [12,980–12,980] | 13,188 [13,060–13,328] |

The median timer scans fell by 17,373. The 11,005 median scheduler
waits on Fixed can now return a reading in the waiting doorbell.
These counts vary together with traffic, so individual medians do
not sum to the difference in exits. The many event wakes and very few
timeout wakes argue against a storm of timer expiries. #248 still
takes fewer monotonic readings and separately submits about 31,000
device timer messages per transfer.

In preliminary generated-C trials on the #254 base, retiring a deadline
at wake alone gave 178,310 median exits (two boots). Pairing alone gave
182,650 (one boot). Together they gave 165,754 (two), compared with
199,219 on #254 (two). The pairing prototype omitted the final result
check and hand-off hint. Only the complete change ran in the ordinary
comparison. Two other diagnostic starts had no DHCP route.

## Idle

Same order, three boots each. A caller held the service open for five
seconds with no connection. In every boot two untimed parks ended in
two successful futex wakes. No timed park or timeout. Provider CPU
including startup and shutdown was 200 [191–286] µs on #248,
191 [190–303] on #254 and 195 [187–233] on Fixed. Exits were always
23, 20 and 20 respectively. The fixed provider binary grew by 832
bytes from Main, with no new queue, per-coroutine field or privileged
operation.
