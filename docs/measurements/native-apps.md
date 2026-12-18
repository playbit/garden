# 2026-12-17, native G builds and verified local hits, time and memory

On the M5 Max, **loading and verifying a local executable won all 80
pairs**. Even the fastest build of each program took longer than its
slowest first hit. An earlier run also favored hits in all 80 pairs.
The smallest program still pays for the Source request, checker and
fresh compiler process on a miss. These results give no local crossover
at which to retire binary reuse.

## From request to verified bytes

Run `python3 -Bu tests/compiler/measure.py` after `gmake` at `f7808676`
(compiler at `08350b79`). Each cell gives the median and full range
for ten observations. Times are milliseconds. Extra time is the
median of the **paired** miss minus first hit. It estimates how much
more the hit path alone would have to cost to reach parity here.

| Entry | Build | First hit after restart | Immediate repeat | Extra time | Peak child RSS, MiB |
|---|---:|---:|---:|---:|---:|
| probe.main | 856.3 (812.0–879.0) | 295.7 (276.3–351.3) | 292.1 (278.8–312.6) | 549.0 (516.0–597.9) | 46.3 (40.6–46.5) |
| tests.hello.main | 852.5 (820.4–890.7) | 301.0 (280.6–339.8) | 297.6 (262.1–312.4) | 534.8 (488.1–610.0) | 45.6 (40.5–46.5) |
| sys.vault.main | 954.7 (896.8–1011.3) | 309.5 (266.3–384.8) | 296.1 (275.5–326.2) | 638.0 (587.1–692.7) | 43.3 (40.4–46.5) |
| sys.gpu.main | 901.4 (834.3–940.1) | 305.7 (284.8–367.0) | 303.8 (264.1–331.5) | 589.8 (479.2–635.1) | 42.8 (40.3–46.3) |
| sys.quic.main | 1036.1 (993.1–1108.3) | 323.8 (278.8–390.5) | 303.1 (283.8–336.4) | 713.7 (652.2–817.9) | 42.7 (40.7–46.2) |
| sketch.main | 1034.8 (983.3–1129.8) | 312.7 (289.9–359.8) | 309.5 (280.6–386.5) | 720.2 (648.3–789.7) | 43.4 (40.5–45.0) |
| sys.compositor.main | 1252.0 (1203.2–1259.4) | 325.9 (287.7–386.5) | 311.0 (288.9–345.9) | 908.0 (870.4–970.9) | 43.8 (40.4–44.7) |
| sys.home.main | 1721.3 (1671.4–1829.5) | 344.6 (323.1–395.9) | 326.4 (320.0–373.4) | 1378.2 (1304.0–1433.5) | 44.3 (40.6–44.5) |

The [harness](../../tests/compiler/measure.py) imports the tree plus a
one-print probe. It saves the imported disk and a copy after building
all eight programs. Restore only while halted, keeping the same profile
key. Warm up both paths once, alternate which disk runs first and rotate
program order within each pair. Each program's first hit is its first
request since boot. Host file pages may be warm. Network is off.

Time the host CLI request through reading the result, checking the
program trailer and comparing SHA-256 to the seed. This includes transfer,
lookup and verification on both paths, plus checking, compiling, linking
and publishing on a miss. Require one native job for the expected P and
T per miss and zero jobs per hit. VM boot, disk restoration, source
import, admission and execution are outside the timer. This measures
the end-to-end cost of the current local build service. It does not
isolate the optimizer or predict a remote fetch.

The [measurement image](../../tests/compiler/rss.c) requests Linux
[ru_maxrss](https://man7.org/linux/man-pages/man2/getrusage.2.html)
at the final wait for each compiler child. Divide KiB by 1,024.
This includes resident runtime and inherited pages in that process.
The parent's checker and the rest of the VM are outside that figure.
Measuring scratch peaks and individual pass times remains open.

## Payload and generated code

The native test Source binary is 1,983,312 bytes including the checker,
G driver and 611,780-byte embedded SDK. The test keeps the 48,304-byte
service for its startup handshake, the 611-byte objects list and the
32-byte identity. The installed Source binary is 941,256 bytes plus
35,571,134 bytes of service, compiler, SDK and identity files in the
manifest. The respective uncompressed initramfs sizes are 113,720,832
and 148,208,640 bytes. These totals include support and test-image
differences. Neither is an installed-system upgrade measurement.

| Program | Native flat bytes | C backend flat bytes |
|---|---:|---:|
| One print | 14,692 | 58,090 |
| Hello | 25,216 | 61,822 |
| Vault | 333,328 | 240,244 |
| GPU | 144,128 | 103,524 |
| QUIC | 483,904 | 293,724 |
| Sketch | 551,296 | 437,524 |
| Compositor | 880,480 | 866,820 |
| Home | 1,876,960 | 1,996,660 |

The C sizes use the corresponding Mac prebuilt G programs and host
controls for Sketch and the probe. The native sizes include the trailer and linked support.
Hello and Home shrank. QUIC and Sketch warrant a closer look at code
size. Size alone cannot establish execution speed.

For execution we alternated the earlier run's verified native Hello
(25,172 bytes) with the prebuilt C control in separate incognito boots.
After one warm-up, ten pairs gave 1,486 ns (1,235–1,828) per synchronous
round trip versus 1,450 (1,268–1,851), and 8.5 ns (6–11) per batched
operation versus 7.5 (7–9). The latter exceeds the proposed 10% budget
at the program's whole-nanosecond reporting precision. Repeat on an
idle host before making a switch decision. The build measurements also
overlapped other VM tests. No paired LLVM cold-build comparison, Home
frame timing or service throughput claim follows from these runs.

## Reproduction

- Apple M5 Max Mac17,7, 18 logical CPUs, 128 GiB, macOS 27.2 (26B123),
  16 KiB pages. Virtualization.framework, no nesting, EL0 cells, four
  vCPUs, 2,048 MiB and a disposable 512 MiB sparse disk. Linux 7.3.3,
  4 KiB pages, Image SHA-256
  `bb03cd07e0da60a60aefcce0af1f5fd4adcb10a4cd0d7da6927e3b8d18ccb879`.
- Mac ISA `0x001097fb`, imported commit
  `3a3233b5c4f72eab98f397e0db02804df5869f95c3abc35b135c213cb72bb10e`,
  T `78141c55d45e44c70f865791fcfa38e1013066372552eb8e4b4ca57957ab0fc8`,
  test Source SHA-256
  `aa3c77dd89f2642e281371d2aa12bd8f931ef1dbde925e4250a759e6237f0f13`.
- Earlier run at `092015d2`, imported commit
  `fd96f287cb8b8d4adb613b134eafc9e6059e02d202e2ee30542220080bb1e6c2`,
  T `161ec7013b0ea7f18420c3faeeee247f4b5ed607308406abb2ba1e78e9dde5b8`.
  Same protocol with the trailer assertion outside the timer. For
  Hello, Sketch and Home respectively the build medians were 655.0,
  800.5 and 1,218.7 ms versus first hits of 227.6, 239.7 and 277.1 ms.
  Host load and compiler revisions differ between runs.
