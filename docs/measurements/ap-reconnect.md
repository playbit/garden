# 2026-11-22, M13 Garden AP reconnect, time to membership snapshot

[M5 Max host](README.md#november-2026-mac-setups), Darwin 27.2.0 arm64. Both
endpoints ran natively with Go 1.26.1 and quic-go v0.65.0. A UDP loopback proxy
delayed each datagram by 20 ms per direction (40 ms nominal round trip). The
relay used a local synthetic account directory.

Each group ran the Go client from `572243aa`, the pipelined client with
a new empty ticket cache, and then the same client reusing the ticket.
The old client waited for Welcome before sending Join. All three used
the same relay, topic and Ed25519 account key. The timer started before
Dial and stopped after decoding Snapshot. Every warm connection reported
`Used0RTT`. The table gives elapsed milliseconds, truncated to integers.

| Group | Serial, cold | Pipelined, cold | Pipelined, early Identify |
| ---: | ---: | ---: | ---: |
| 1 | 170 | 126 | 85 |
| 2 | 168 | 126 | 85 |
| 3 | 168 | 127 | 84 |
| 4 | 170 | 126 | 84 |
| 5 | 169 | 125 | 85 |
| Median | 169 | 126 | 85 |

Pipelining saved about one round trip. Sending Identify with ClientHello
saved a second. These are protocol timings on the reference client. They
exclude public network variability, remote account lookup and native
Garden cryptography costs.
