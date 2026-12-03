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
| 1 | X25519 | 11.987 | 337,125 | 1,840 |
| 1 | X25519MLKEM768 | 13.691 | 339,022 | 1,916 |
| 2 | X25519 | 17.595 | 327,423 | 1,840 |
| 2 | X25519MLKEM768 | 12.795 | 265,746 | 1,916 |
| 3 | X25519 | 9.437 | 365,128 | 1,840 |
| 3 | X25519MLKEM768 | 13.762 | 387,313 | 1,916 |

The median CONNECT took 11.987 ms with X25519 and 13.691 ms with
X25519MLKEM768. All three hybrid runs exceeded 128 KiB/s. Separate
four-connection boots held four authenticated streams open at once and
verified the replies in reverse order. Provider RSS peaked at 3,288 KiB
with X25519 and 3,404 KiB with X25519MLKEM768 against the 65,536 KiB budget.

| Server qlog observation, over the three bulk runs | X25519 | X25519MLKEM768 |
| --- | ---: | ---: |
| ClientHello (TLS bytes) | 281 | 1,394 |
| Client Initial packets carrying ClientHello | 1 | 2 |
| ServerHello (TLS bytes) | 90 | 1,178 |
| TLS bytes in Initial and Handshake CRYPTO streams, both directions | 1,023–1,029 | 3,217–3,220 |
| Total QUIC Initial and Handshake packet bytes, both directions | 2,514 | 5,625–5,677 |

For each TLS stream, take the largest CRYPTO frame end offset in that
direction and encryption level. Packet byte totals sum the qlog raw lengths
of Initial and Handshake packets, including padding and ACKs. The hybrid
client sent its ClientHello in 940 and 454 byte fragments. Each run
observed group `0x001d` or `0x11ec` as expected. The baseline flat binary's
SHA-256 was `10ffd2932ebb1fb9e5dd3ce81a42faf2d67995d6af993d0a954c5380cfe373e3`.
The hybrid binary's was `1eb7e8440d9da29fb9175a2415d99d1df38a2393e8e2ec5083f32c3e1de4c7a1`.

To collect the hybrid packet counts and timings on a built checkout,
set `QUIC_HOST` to a Mac IPv4 address reachable from the guest.

```sh
QLOGDIR="$PWD/_build/pqc-qlog" gmake quic-echo QUIC_CASE=pqc QUIC_PROVIDER=_build/apps/quicprovider.g.bin
```
