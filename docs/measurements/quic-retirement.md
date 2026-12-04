# 2026-12-03, M13 guest QUIC retirement, verified echo and peak RSS

Garden `d13b7e5313d177cb924748f7321269ef9174cfe0` includes the account
vault from main at `8e7e98d`. The development build and bundled release SDK
produced the same 239,620-byte `quicprovider.g.bin`, SHA-256
`db8374e94404704549975d923590033f0f75753dfda37f3a214aac326679caa6`.
The packaged starter root was
`adde652fb3c05cddf039312af0bc357f375cf0e86eb3b3a18f35a8bb7f5e30ae`.

The shared M5 Max (Mac17,7) ran macOS 27.2 (26B123) with 16 KiB host
pages. Garden Linux 7.3.3 ran with 4 KiB guest pages, four VZ vCPUs,
2 GiB of RAM, EL0 cells and no nesting. The independent peer was
quic-go v0.65.0 over VZ NAT. Each row is one boot. Throughput counts
verified echo bytes once, from the first WRITE through the peer's FIN.

| Workload | Verified bytes | Elapsed (ns) | KiB/s | Provider VmHWM (KiB) | wait4 peak (KiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| 256 KiB echo, stock supervisor | 262,144 | 481,928,750 | 531.2 | — | — |
| 256 KiB echo, measurement supervisor | 262,144 | 524,009,958 | 488.5 | 1,844 | 17,156 |
| Four concurrent connections, measurement supervisor | 4 | — | — | 3,292 | 17,156 |

Both memory runs used the shipping provider and a measurement supervisor
that read cell 0's Linux high-water mark before termination, then collected
lifetime peak RSS at reap. The cutover floors and ceilings are 128 KiB/s
for bulk echo and 65,536 KiB peak RSS per provider on both workloads.
[Budgets and prior measurements](quic-native.md) · [Candidate acceptance and remaining qualification](https://github.com/playbit/garden/pull/40)

## After merging the hybrid AP handshake

Garden `17da4b8757500eb7d49f8e32674fcb8f71b49267` incorporates main
`67f354419eb130806738f1d1f8a3c8956304142a`, including the C-provider
and AP-handshake changes. On the same Mac and guest configuration, the
257,380-byte shipping G provider had SHA-256
`f2de0f7e30862b28e25be3cbe50e91c93d9b76865d32df0b8a45b3889cbf69bb`.
The quic-go peer negotiated X25519 on the echo test ALPN and X25519MLKEM768
on `garden-ap/2`. Each bulk boot verified all 262,144 bytes.

| Peer group | Supervisor | Workload | Elapsed (ns) | KiB/s | VmHWM (KiB) | wait4 peak (KiB) |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| X25519 | Stock | Bulk | 539,141,625 | 474.8 | — | — |
| X25519MLKEM768 | Stock | Bulk | 483,308,917 | 529.7 | — | — |
| X25519 | Measurement | Bulk | 478,364,958 | 535.2 | 2,128 | 17,156 |
| X25519MLKEM768 | Measurement | Bulk | 483,662,292 | 529.3 | 2,148 | 17,156 |
| X25519 | Measurement | Four connections | — | — | 3,612 | 17,156 |
| X25519MLKEM768 | Measurement | Four connections | — | — | 3,636 | 17,156 |

Guest hello linked against main's runtime and against the runtime with
the retired send-batch helper removed produced identical binaries
(`106ee7491f844c3b21f3d7666bf807d78b8eb0fb9dd4e0aa91d67024825ed9e8`).
One boot of each on the shared host took 24,770 and 39,722 ns per synchronous
round trip and 31 and 34 ns per batched op, respectively.

## 2026-12-03, one AP connection on UDP 443

Garden `25a9715daa69027b9f8970b8d8551729b6a582fe` incorporated the
guest-owned public profile and DNS changes from main `97515674`. It ran
on the same shared M5 Max and VZ NAT configuration. The development build
and packaged SDK produced the same 257,764-byte G provider with SHA-256
`ae71c5fad352898eae030212b1577333fdc395f7bfc3e8d21a3ef3b647a74119`.
The independent quic-go v0.65.0 peer echoed each of the 262,144 payload
bytes. Each four-connection run kept the connections and their streams open
together and verified four distinct replies.

| Peer group | Supervisor | Workload | Elapsed (ns) | KiB/s | VmHWM (KiB) | wait4 peak (KiB) |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| X25519 | Stock | Bulk | 501,988,166 | 510.0 | — | — |
| X25519MLKEM768 | Stock | Bulk | 486,161,375 | 526.6 | — | — |
| X25519 | Measurement | Bulk | 478,226,250 | 535.3 | 2,152 | 17,156 |
| X25519MLKEM768 | Measurement | Bulk | 468,621,958 | 546.3 | 2,156 | 17,156 |
| X25519 | Measurement | Four connections | — | — | 3,636 | 17,156 |
| X25519MLKEM768 | Measurement | Four connections | — | — | 3,644 | 17,156 |

The hybrid peer used `garden-ap/3`. The stock supervisor timed the echo.
The measurement supervisor collected the provider's Linux high-water mark
before termination and lifetime peak at reap. The cutover budgets remain
128 KiB/s and 65,536 KiB. [Procedure and budgets](quic-native.md)

## 2026-12-04, conformance candidate

Garden `2cc43406cf3efcd97e9d074595c9e8b9cfa26151` used the same
Mac17,7, guest configuration and quic-go v0.65.0 peer described above.
The development build and packaged SDK contained the same 258,516-byte
`quicprovider.g.bin`, SHA-256
`a0c5a163864fa43ef3d295688df952b7ed62fe7072d251c0ddc4b06e751ed8bc`.
The paired local AP fixture was `33c413bb6d8c319562ef149bcc6858f4dd013154`.

| Peer group | Supervisor | Workload | Elapsed (ns) | KiB/s | VmHWM (KiB) | wait4 peak (KiB) |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| X25519 | Stock | Bulk | 513,728,750 | 498.3 | — | — |
| X25519MLKEM768 | Stock | Bulk | 510,860,417 | 501.1 | — | — |
| X25519 | Measurement | Bulk | 635,997,625 | 402.5 | 2,160 | 17,156 |
| X25519MLKEM768 | Measurement | Bulk | 616,678,292 | 415.1 | 2,184 | 17,156 |
| X25519 | Measurement | Four connections | — | — | 3,664 | 17,156 |
| X25519MLKEM768 | Measurement | Four connections | — | — | 3,692 | 17,156 |

Each bulk run verified 262,144 bytes. The stock guest console identified
the G binary and the peer observed Garden acknowledge the first packet
sent with the updated keys. Both stock runs exceeded the 128 KiB/s
minimum. Provider lifetime peak stayed below 65,536 KiB on all four
instrumented runs. [Procedure and budgets](quic-native.md) ·
[Final candidate rerun](https://github.com/playbit/garden/pull/44)

## 2026-12-04, mandatory client obligations

Garden `82b5406bfc0281102c37b179e9ed73cbb66cc1cd` ran with the same M5 Max,
macOS, VZ NAT, guest configuration and quic-go peer described above. The
guest console identified `quicprovider.g.bin`. The development image and
packaged SDK contained the same 265,940-byte provider, SHA-256
`1a5369c19cf3104681bf31098e2212734046b15b96e11179e536d7cf3a452452`.

| Peer group | Supervisor | Workload | Elapsed (ns) | KiB/s | VmHWM (KiB) | wait4 peak (KiB) |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| X25519 | Stock | Bulk | 502,784,541 | 509.2 | — | — |
| X25519MLKEM768 | Stock | Bulk | 507,932,542 | 504.0 | — | — |
| X25519 | Measurement | Bulk | 583,974,291 | 438.4 | 2,180 | 17,028 |
| X25519 | Measurement | Four connections | — | — | 3,684 | 17,156 |
| X25519MLKEM768 | Measurement | Bulk | 583,686,209 | 438.6 | 2,204 | 17,028 |
| X25519MLKEM768 | Measurement | Four connections | — | — | 3,712 | 17,156 |

The stock bulk runs verified 262,144 echoed bytes through FIN. Each
four-connection run verified a separate reply on every connection.
VmHWM was read before termination and wait4 recorded the lifetime peak.
The stock bulk floor is 128 KiB/s and the per-provider ceiling is 65,536 KiB.
[Cutover budgets](quic-native.md) · [Final candidate rerun](https://github.com/playbit/garden/pull/44)

## 2026-12-04, HTTP/3 completion and QUIC teardown

Garden `9024b29cd100494201adec7a003ed0c39997267d` includes the cutover
parent and the HTTP/3 completion fixes. It ran on the M5 Max with the
macOS, VZ NAT, guest configuration and quic-go peer described above. The
guest console identified `quicprovider.g.bin`. The development image and
packaged SDK contained the same 271,892-byte provider, SHA-256
`a81b8965f81ee069852e0ecbce5322800df46bf2e92ec31dd6c19e1c0297444e`.

| Peer group | Supervisor | Workload | Elapsed (ns) | KiB/s | VmHWM (KiB) | wait4 peak (KiB) |
| --- | --- | --- | ---: | ---: | ---: | ---: |
| X25519 | Stock | Bulk | 602,716,791 | 424.7 | — | — |
| X25519MLKEM768 | Stock | Bulk | 591,262,458 | 433.0 | — | — |
| X25519 | Measurement | Bulk | 711,827,709 | 359.6 | 2,060 | 17,156 |
| X25519 | Measurement | Four connections | — | — | 3,568 | 17,028 |
| X25519MLKEM768 | Measurement | Bulk | 692,503,042 | 369.7 | 2,064 | 17,156 |
| X25519MLKEM768 | Measurement | Four connections | — | — | 3,576 | 17,156 |

The stock bulk runs verified 262,144 echoed bytes through FIN. Each
four-connection run verified a separate reply on every connection.
VmHWM was read before termination and wait4 recorded the lifetime peak.
The stock bulk floor is 128 KiB/s and the per-provider ceiling is 65,536 KiB.
[Cutover budgets](quic-native.md) · [Final candidate rerun](https://github.com/playbit/garden/pull/44)
