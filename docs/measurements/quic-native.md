# 2026-11-21, M13 native G QUIC, stream throughput, resident memory and hello

Apple M5 Max (Mac17,7), macOS 27.2, 16 KiB native pages. Linux 7.3.3
hosted Garden's EL0 cells with 4 KiB guest pages, four vCPUs, 2,048 MiB
and nesting disabled. The Mac was shared.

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
