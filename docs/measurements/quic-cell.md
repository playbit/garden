# 2026-11-21, M13 QUIC cell, image size, transport and hello

Apple M5 Max (Mac17,7), macOS 27.2 with 16 KiB native pages. Linux 7.3.3
hosts the EL0 cells with 4 KiB guest pages. The VM had four CPUs, 2,048 MiB
and nesting disabled. The before image was built from the sharing plan
revision 8e0c3886. Both builds used the same toolchain.

## Image and transport

| Bytes | Before | With the temporary provider |
| --- | ---: | ---: |
| Linux Image | 3,778,568 | 4,913,160 |
| Initramfs | 8,202,240 | 8,717,824 |
| Supervisor binary | 277,168 | 280,256 |
| QUIC cell flat binary | — | 511,224 |

The cell ELF had 511,136 bytes of text, 88 bytes of data and 3,730,336
bytes of BSS, including the two MiB library pool and bounded stream
storage. BSS is virtual zero-initialized storage. Resident memory was
not sampled.

In one `gmake quic-echo` run the C caller wrote and read back 262,144
bytes through its stream capability in 133,985,250 ns (1,956,513 payload
bytes/s). Timing begins after connect and stream creation and ends at peer
FIN. The independent server ran on the Mac over VZ NAT. The library heap
peaked at 75,680 bytes on the P-256 bulk transfer and at 65,328 on the
Ed25519 echo. Both ended at zero bytes allocated.

## Stock hello

Three alternating pairs booted each checkout's stock `tests/hello` using
`./run.sh incognito=1 _build/tests/hello.bin`. These boots used the
ordinary single-cell path. The Mac was shared during the experiment.

| Pair | Before sync (ns) | After sync (ns) | Before batched (ns/op) | After batched (ns/op) |
| --- | ---: | ---: | ---: | ---: |
| 1 | 31,931 | 24,789 | 29 | 30 |
| 2 | 27,008 | 30,299 | 38 | 30 |
| 3 | 24,613 | 24,657 | 29 | 31 |
| Median | 27,008 | 24,789 | 29 | 30 |

The synchronous ranges overlap. These three loaded-host samples do not
establish a change in ordinary doorbell performance.

## Implicit peer stream qualification

After the provider gained support for writing first on an implicitly
opened peer stream, the flat binary was 511,352 bytes. Its ELF contained
511,252 bytes of text, 88 bytes of data and 3,730,368 bytes of BSS.
The initramfs remained 8,717,824 bytes. Using the same host peer and bulk
timing method, the new provider echoed 262,144 bytes in 149,427,375 ns
(1,754,323 payload bytes/s). The heap peaked at 75,680 bytes and ended
at zero. This is a single interoperability-suite sample on the shared Mac.
