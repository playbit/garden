# 2026-11-21, M13 native G QUIC, stream throughput, resident memory and hello

[EL0 on the M5 Max](README.md#november-2026-mac-setups). The Mac was shared.

## Verified stream throughput

A second Garden cell wrote 262,144 bytes to a QUIC stream and verified
each echoed byte from quic-go v0.65.0 on the Mac over VZ NAT. The guest
clock covered the first write through receipt of the peer's FIN. Each
echoed payload byte counts once. Connection setup and stream allocation
preceded the timer.

Each row used a fresh VM. The library provider ran first in each pair,
followed by the native provider. All seven network boots reused one
guest NIC address. Both providers used the same caller, measurement
supervisor, kernel and host peer.

| Pair | Provider | Time (ns) | Payload bytes/s | Provider VmHWM (KiB) | wait4 ru_maxrss (KiB) |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1 | ngtcp2 / wolfSSL | 244,479,250 | 1,072,254 | 908 | 26,040 |
| 1 | G | 646,565,667 | 405,440 | 1,656 | 25,660 |
| 2 | ngtcp2 / wolfSSL | 228,990,334 | 1,144,781 | 908 | 26,044 |
| 2 | G | 646,000,708 | 405,795 | 1,656 | 25,656 |
| 3 | ngtcp2 / wolfSSL | 235,811,250 | 1,111,668 | 908 | 26,040 |
| 3 | G | 649,143,541 | 403,830 | 1,656 | 25,660 |

The G median was 395.9 KiB/s. Its slowest run delivered 394.4 KiB/s
against the 128 KiB/s cutover budget. The library median was 1,085.6 KiB/s.

## Peak resident memory

An instrumented supervisor read the provider's `VmHWM` from
`/proc/<pid>/status` immediately before reaping cell 0. This captures the
Linux high-water mark of the provider's address space, including its
stacks and resident code and data. The supervisor also collected
`ru_maxrss` from `wait4` when it reaped that PID. This second reading
covers the process lifetime, including the launcher's address space
before exec. Both columns use KiB.

In a separate boot, the caller kept four authenticated connections and
four streams open together, sent a distinct byte on each, and received
the replies in reverse order. The native provider reached 3,096 KiB
VmHWM and 25,660 KiB lifetime peak RSS. The three bulk runs each reached
1,656 KiB VmHWM. Both workloads stayed under the 65,536 KiB budget by
both readings.

The native flat binary was 202,808 bytes with SHA-256
`50e9c37d4d9529adf0ecfab77dfb9324d2b5c1092fd2521e46fa37fc1a35b967`.
The native ELF contained 202,788 bytes of text, 8 bytes of data and
5,852,864 bytes of zero-initialized BSS. Linux commits those BSS pages
as the provider touches them.
The library flat binary was 511,320 bytes with SHA-256
`3664b4550129794c869b2f63f8c666a742a0209fcbc4558a1c7e471e7384eaa5`.
The library ELF contained 511,228 bytes of text, 88 bytes of data and
3,730,384 bytes of BSS.
The native build's 9,945,088-byte initramfs included both providers and
the G conformance cells. The Linux Image was 4,913,160 bytes.

## Stock hello at the earlier native revision

Three alternating pairs booted stock `tests/hello` on the temporary
provider revision 8e156a91 and the native revision f0f66213. These
single-cell boots used the ordinary supervisor.

| Pair | Before sync (ns) | Native sync (ns) | Before batched (ns/op) | Native batched (ns/op) |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 24,762 | 27,034 | 29 | 47 |
| 2 | 27,926 | 24,855 | 29 | 29 |
| 3 | 31,052 | 28,062 | 38 | 29 |
| Median | 27,926 | 27,034 | 29 | 29 |

## 2026-12-03, sharing and retained blobs on the M13 candidate

Garden `c377dcb7597c3e54630b9cdfa5c0688edb8587bc` and the disposable
garden-ap peer `f76a6ecb1ad29a2bda22c96e038c73ad0211af6f` ran on a
shared M5 Max (Mac17,7), macOS 27.2 (26B123), 16 KiB Mac pages. VZ NAT
connected the quic-go peer to Garden Linux 7.3.3, four vCPUs, 2 GiB and
4 KiB guest pages, with cells at EL0 and nesting off.

The development build and release SDK produced the same 236,964-byte
`quicprovider.g.bin`, SHA-256
`10ffd2932ebb1fb9e5dd3ce81a42faf2d67995d6af993d0a954c5380cfe373e3`.
The echo, AP and blob consoles identified that binary. The packaged
starter disk named its hash in the QUIC role. Stock hello greeted, timed
1,000,000 synchronous and 1,000,000 batched operations and exited 0.

| Workload | Verified bytes | Elapsed (ns) | KiB/s | Provider VmHWM (KiB) | Lifetime peak (KiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Bulk, stock supervisor | 262,144 | 561,371,333 | 456.0 | — | — |
| Bulk, measurement supervisor | 262,144 | 863,358,958 | 296.5 | 1,840 | 17,156 |
| Four simultaneous connections, measurement supervisor | 4 | — | — | 3,288 | 17,156 |

The memory runs used the same provider, caller workload, kernel and
quic-go v0.65.0. Only the measurement supervisor read cell 0's
`/proc/<pid>/status` before termination and collected its `wait4` usage.
The budgets are 128 KiB/s for bulk and 65,536 KiB peak on both workloads.

**Transport.** All eight vector cells and all 19 independent echo cases
passed. They covered TLS name, chain, dates and ALPN, both key-exchange
groups, QUIC Retry, loss, duplicate and reordered packets, flow control,
concurrent streams, directional resets, peer loss and endpoint cleanup.
The two-account AP fixture observed exactly the 74-byte replay-safe prefix
on early stream 0. Both accounts completed cold, accepted and declined
early-data routes. After an interruption at four verified objects
(462 bytes), the recipient installed the remaining six (314 bytes).
Both versions ran on the rebooted recipient while the publisher was down.
The tested peers accepted a share in the first ClientHello. TLS
HelloRetryRequest remains outside this profile.

**Retained blob.** The 1,048,576-byte fixture used ordinary inline writes.
After revocation interrupted the authenticated PUT, the guest and AP
reopened their disks. Publication resumed at byte 65,536, returned RETAINED,
and the next guest boot reopened the receipt. A separate signed-out Garden
was denied PUT, reopened its cached read base after reboot with the AP
stopped, and verified the descriptor and full payload over HTTP/3.
The Blob ID was `a60316eb3d8527f82dafd4020940c0996024e50254c48c41222b390793db7576`
and payload SHA-256 was `9c5dcd5ff5d81bd76e139a541f9e0b2c7a9c1e9c5deafd48c2c3a50b762b2898`.
The 2,097,169-byte fixture also passed, including refusal to seal a damaged
descriptor or payload.

In the first 1 MiB run, resume and receipt reopen succeeded, then the
duplicate PUT remained pending. The guest retained its local copy. A fresh
run of the same command passed. Two diagnostic runs using the same G
provider and additional caller logging replayed the receipt after 16 and
100 consecutive guest reboots respectively. The cause of the first
failure remains unknown. The C comparison passed the 1 MiB fixture.

**Packaged Home.** Two disposable accounts booted separate copies of the
same ad-hoc-signed Garden.app starter disk. After packaging, the author
changed Clicker's on-colour to cyan and published
`7AqQhBa6RxaV6LbKpeoeHdgy6MPrKQkRZoaLpDnBuMLz`. The recipient began
with a cache miss and confirmed the hash in Home. The local AP withheld
the source-pack END after five verified objects (3,287 bytes). Restarting
the relay let the recipient finish from its verified cache and launch the
78,772-byte local build. Rectangle 10 turned cyan. With the author and AP
stopped, the recipient rebooted without a NIC, reopened the same pin in
Home and clicked rectangle 10 again. Home listed one pin and the recipient's
`main` history matched its starting history.

**Public endpoint and hardware.** The candidate and an independent
quic-go client each authenticated `ap.playbit.garden:443` for `garden-ap/2`
with the packaged Amazon Root CA 3. Both timed out on UDP 4434 for
`garden-blob/2` and `garden-info/1` from this network. Public blob PUT,
discovery and the advertised production read origin still need a run from
a permitted network. The Finder-to-Home journey on a clean physical Mac
with stock tools also remains open.
