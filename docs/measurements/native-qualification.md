# 2026-12-17, native G app compilation at N6 and N7

**A verified local hit won each of 80 pairs.** The smallest paired
gap was 367 ms for a one-print program. The median penalty for a miss
ranged from 398 ms for that program to 889 ms for Home. Even the fastest
build of each program took longer than its slowest first hit. These
measurements support keeping local reuse. They say nothing about remote
transfer costs or how much a compiler already resident in memory could save.

## Time from request to verified executable

Run `python3 -Bu tests/compiler/measure.py` after `gmake` at `19a61f15`
(compiler at `ead67214`). We used the [same protocol and machine](native-apps.md#from-request-to-verified-bytes)
as the two earlier runs. Restore a disposable offline store for each
set of builds and a copy with authenticated binaries for each set of
hits. After seeding and one warm-up, alternate the order for ten pairs
per workload. Require byte identity and exactly one native job per
miss, zero per hit. Other guest tests ran concurrently. Compare within
each pair. The three runs differ in host load and compiler revision.

Cells give median and range. The first hit is the first request for
that program since boot. The immediate repeat is on the same boot.
Extra time is the paired miss minus first hit. RSS is peak resident
memory of the compiler child, including inherited pages and excluding
the Source parent and checker. File sizes include support and trailers.

| Program | Build ms | First hit ms | Repeat ms | Extra ms | Peak child RSS MiB | Native bytes | C bytes |
|---|---:|---:|---:|---:|---:|---:|---:|
| probe.main | 605.5 (570.2–637.4) | 207.7 (194.9–233.2) | 204.2 (196.8–208.2) | 398.0 (367.0–417.7) | 46.3 (40.6–46.5) | 14,660 | 58,090 |
| tests.hello.main | 610.1 (564.6–641.6) | 205.2 (191.1–241.1) | 199.8 (192.9–228.8) | 401.4 (370.6–415.3) | 45.5 (40.5–46.5) | 25,184 | 61,822 |
| sys.vault.main | 657.2 (648.0–706.3) | 211.4 (200.8–242.0) | 203.5 (197.6–220.1) | 451.2 (436.5–468.2) | 43.3 (40.6–46.5) | 336,144 | 240,244 |
| sys.gpu.main | 617.3 (588.0–699.7) | 207.7 (196.3–225.9) | 206.1 (192.0–214.2) | 409.5 (385.2–473.7) | 42.8 (40.6–46.5) | 146,432 | 103,524 |
| sys.quic.main | 720.0 (678.1–796.9) | 218.1 (197.5–241.3) | 207.8 (196.1–217.1) | 501.5 (459.6–555.6) | 42.7 (40.5–46.2) | 487,088 | 293,724 |
| sketch.main | 716.1 (662.4–754.5) | 207.9 (200.2–253.1) | 211.9 (199.1–222.9) | 505.3 (462.2–524.4) | 43.5 (40.6–44.9) | 554,368 | 437,524 |
| sys.compositor.main | 850.8 (788.4–903.2) | 225.6 (206.4–245.1) | 216.7 (203.7–239.9) | 619.7 (567.1–679.0) | 43.6 (40.6–44.8) | 883,968 | 866,820 |
| sys.home.main | 1,131.8 (1,073.0–1,197.6) | 240.5 (221.2–259.2) | 228.0 (219.1–237.0) | 889.3 (844.1–938.4) | 44.4 (40.6–44.5) | 1,887,376 | 1,996,660 |

The C controls came from the same programs in the paired suite and
a separate build of the probe. All eight 32-byte program identities
matched. The native images are smaller for the probe, Hello and Home.
QUIC has the largest relative increase, about 66%. Code size alone
does not measure execution speed.

The isolated Source binary was 2,024,504 bytes including the checker,
G driver and embedded 623,300-byte SDK. The uncompressed test initramfs
was 114,190,848 bytes. The service still performs its startup handshake.
The measured path includes the CLI, transport, checking on a miss,
linking, publication and verification. It excludes VM boot, source
import and starting the result.

The host was an Apple M5 Max Mac17,7 with 18 logical CPUs, 128 GiB,
16 KiB pages and macOS 27.2 (26B123). Virtualization.framework ran
four vCPUs, 2,048 MiB, EL0 cells and a 512 MiB disk without nesting.
Linux 7.3.3 used 4 KiB pages. Mac ISA was `0x001097fb`.

| Input | SHA-256 |
|---|---|
| Kernel | `bb03cd07e0da60a60aefcce0af1f5fd4adcb10a4cd0d7da6927e3b8d18ccb879` |
| Imported commit including probe | `08b0be12cf3aa894ba86ebeec6be1feaab6129c58c0ef3966bd9de93ecd10000` |
| Toolchain T | `2c2275b5e126771cd462f79ef2563c106ff47800f59ba2760447643a05f59859` |
| Test Source | `67bdcfe400c84f7c2475517f11bedd9745d8872276aba55d21205db2fd4aeaea` |
