# 2026-12-03, Garden-to-AP hybrid QUIC handshake cost

Two native G providers connected to the same quic-go v0.65.0 test peer
on the host over VZ NAT with ALPN `garden-ap/2`. Each measurement used
a fresh guest, a fresh CA and server certificate, and a full TLS handshake.
The peer recorded the negotiated group and QUIC packets. The six bulk runs
used the [M5 Max EL0 setup](README.md#november-2026-mac-setups) with
macOS 27.2 (26B123), 16 KiB host pages, Linux 7.3.3 with 4 KiB pages,
four vCPUs, 2 GiB guest RAM and nesting disabled. The host was shared.

The guest timed CONNECT through receipt of the verified connection handles.
This includes any wait for the guest network route. A separate timer ran
from the first application write through receipt of FIN, counting each of
262,144 verified echo bytes once. The supervisor read the provider task's
`VmHWM` from `/proc/<pid>/status` immediately before reaping cell 0.
Only the measurement initramfs contained that instrumentation.
[Bulk and memory budgets](../quic.md#native-g-provider)

| Pair | Negotiated group | CONNECT (ms) | Verified echo (bytes/s) | Peak provider RSS (KiB) |
| ---: | --- | ---: | ---: | ---: |
| 1 | X25519 | 8.274 | 467,476 | 1,840 |
| 1 | X25519MLKEM768 | 8.218 | 491,258 | 2,148 |
| 2 | X25519 | 7.921 | 464,170 | 1,840 |
| 2 | X25519MLKEM768 | 16.592 | 495,953 | 2,148 |
| 3 | X25519 | 7.274 | 505,113 | 1,840 |
| 3 | X25519MLKEM768 | 10.557 | 432,509 | 2,148 |

The median CONNECT took 7.921 ms with X25519 and 10.557 ms with
X25519MLKEM768. All three hybrid runs exceeded 128 KiB/s. Separate
four-connection boots held four authenticated streams open at once and
verified the replies in reverse order. Provider RSS peaked at 3,288 KiB
with X25519 and 3,636 KiB with X25519MLKEM768 against the 65,536 KiB budget.

| Server qlog observation, over the three bulk runs | X25519 | X25519MLKEM768 |
| --- | ---: | ---: |
| ClientHello (TLS bytes) | 281 | 1,394 |
| Client Initial packets carrying ClientHello | 1 | 2 |
| ServerHello (TLS bytes) | 90 | 1,178 |
| TLS bytes in Initial and Handshake CRYPTO streams, both directions | 1,015–1,021 | 3,222–3,226 |
| Total QUIC Initial and Handshake packet bytes, both directions | 2,514 | 5,679–5,683 |

For each TLS stream, take the largest CRYPTO frame end offset in that
direction and encryption level. Packet byte totals sum the qlog raw lengths
of Initial and Handshake packets, including padding and ACKs. The hybrid
client sent its ClientHello in 940 and 454 byte fragments. Each run
observed group `0x001d` or `0x11ec` as expected. The baseline flat binary's
SHA-256 was `10ffd2932ebb1fb9e5dd3ce81a42faf2d67995d6af993d0a954c5380cfe373e3`.
The hybrid binary's was `4d992ec19debd6229d4a4b1887bc318b385347013155cefc66a33c937c056c7d`.

To collect the hybrid packet counts and timings on a built checkout,
set `QUIC_HOST` to a Mac IPv4 address reachable from the guest.

```sh
QLOGDIR="$PWD/_build/pqc-qlog" gmake quic-echo QUIC_CASE=pqc QUIC_PROVIDER=_build/apps/quicprovider.g.bin
```
