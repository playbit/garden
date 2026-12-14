# 2026-12-14, Source build pipe CPU time and upload latency

G2, [building inside Garden](../source_plan.md#g2-building-inside-garden).
Compare immediate retries on `93ecae8c` with waiting for ROOM on the same
4 KiB build port. Shared M5 Max, macOS 27.2, 16 KiB host pages, Garden
Linux 7.3.3 with 4 KiB pages, 2 GiB, EL0 without nesting. Each row uses
a fresh headless VM and store. Loaded runs add one continuously runnable
Linux process per guest CPU, started by the test fixture before the
worker handshake. No extra load in the other runs.

## Uploads

Temporary probes in Bedrock timed the first header submission through
acceptance of the last fragment with the monotonic clock. Bytes may still
be in the ring or pipe. They counted build port refusals and sampled
`getrusage(RUSAGE_THREAD)` at the two boundaries. CPU is the sum of user
and system time on the Bedrock thread serving Source. This excludes the
separate Source process, the compiler and the epoll thread. The probes
also sampled process CPU for all Bedrock threads. Both policies paid for
the probes, including a clock read per attempt.

For a distribution without 64 compiles, Source sent the emitted Hello
unit 64 times with successive IDs (16 + 164,747 bytes each). A local
build of the guest service read each header and body through the normal
pipes, mounted scratch space, wrote the file and unmounted it per job.
It compiled and replied only on the last job. These back-to-back uploads
can overlap the previous job's last reads and cleanup. Each policy ran in
one boot per CPU and load combination, immediate retries first. Times
are median, nearest-rank p95 and maximum in ms. CPU and refusals are
totals over the 64 uploads.

| vCPUs | Load | Policy | Upload ms | Refusals | Thread CPU ms | Bedrock CPU ms |
|---:|---|---|---:|---:|---:|---:|
| 4 | None | Retry | 0.234 / 0.429 / 0.748 | 1,232 | 12.70 | 13.42 |
| 4 | None | ROOM | 0.203 / 0.237 / 0.303 | 27 | 10.14 | 10.47 |
| 4 | Loaded | Retry | 11.995 / 12.021 / 12.039 | 283,257 | 493.25 | 494.72 |
| 4 | Loaded | ROOM | 12.015 / 20.016 / 24.004 | 249 | 9.02 | 11.49 |
| 1 | None | Retry | 0.232 / 0.928 / 8.317 | 2,309 | 12.46 | 12.53 |
| 1 | None | ROOM | 0.183 / 0.206 / 0.346 | 1 | 6.33 | 6.33 |
| 1 | Loaded | Retry | 0.207 / 2.482 / 5.344 | 3,583 | 12.39 | 12.46 |
| 1 | Loaded | ROOM | 0.199 / 1.523 / 3.247 | 182 | 6.89 | 7.20 |

## Where the time went

The earlier [port experiment](port-output.md#build-worker-and-disconnects)
timed through the last pipe write. A subsequent prototype saw 10.117 ms
for one Hello upload with two refusals. That sample had no internal
timestamps, so its exact cause is unknown. The worker's 10 ms retries
while obtaining the cache key precede INFO and the upload.

The new probes reproduced waits of that scale. In upload 42 with four
busy CPUs, the worker finished reading the first header byte 11.967 ms
after the refusal. Bedrock entered the writable handler at 11.978 ms,
took the lock within 0.5 µs, flushed and notified by 11.988 ms. Source
retried at 12.001 ms. Other samples also show a delay after notification,
up to about 4 ms under that load. Even immediate retries saw an 8.317 ms
upload on one CPU. The delays depend on when the reader, event loop and
sender run. There is no evidence here for a fixed ROOM timeout or a lost
wake. Scheduling varied between boots. In an earlier four-CPU loaded
trial with a separate ROOM scan, median and p95 were 24.007 and 28.005 ms.

The largest cost of parking in the comparison was an extra 8 ms at p95
with all four CPUs busy. It saved about 484 ms of sender-thread CPU over
those 64 uploads. In the other three configurations both p95 and sender
CPU fell.

## End-to-end builds

On separate fresh stores, import a copy of `src`, then time each
`garden src build` from CLI launch through return. Each program ran once
per boot, in table order for that machine. Hello, Clicker and Gateway
sent 164,747, 246,175 and 3,508,683 bytes of C respectively. The first
pass timed uploads as above, with one real compile per upload. The second
pass reversed policy order and removed the Bedrock probes. Unloaded runs
used the packaged compiler service. Loaded runs used the local service
with the extra Linux processes and read timestamps. Each binary had the
same SHA-256 across runs.

All times in ms. Each pair gives immediate retries / ROOM. Only the first
pass has separate upload times and counts of refused submissions.

| vCPUs | Load | Job | Upload | Refusals | First build | Second build |
|---:|---|---|---:|---:|---:|---:|
| 4 | None | Hello | 0.305 / 0.339 | 29 / 1 | 787 / 820 | 741 / 747 |
| 4 | None | Clicker | 0.403 / 0.461 | 26 / 1 | 1,130 / 1,203 | 1,050 / 1,050 |
| 4 | None | Gateway | 4.385 / 4.496 | 39 / 2 | 10,585 / 11,510 | — |
| 4 | Loaded | Hello | 0.426 / 3.267 | 0 / 0 | 1,013 / 1,127 | 965 / 1,152 |
| 4 | Loaded | Clicker | 19.602 / 22.311 | 4,642 / 3 | 1,429 / 1,692 | 1,356 / 1,390 |
| 4 | Loaded | Gateway | 181.482 / 4.959 | 72,849 / 0 | 13,848 / 13,039 | 12,322 / 12,935 |
| 1 | None | Hello | 0.373 / 2.062 | 19 / 0 | 757 / 768 | — |
| 1 | None | Clicker | 3.911 / 2.790 | 0 / 1 | 1,082 / 1,088 | — |
| 1 | Loaded | Hello | 0.349 / 0.313 | 0 / 0 | 1,563 / 1,497 | 1,475 / 1,474 |
| 1 | Loaded | Clicker | 2.554 / 0.378 | 0 / 3 | 2,247 / 2,147 | 2,090 / 2,093 |

The small builds were often slower with ROOM on the four-CPU guest.
For loaded Hello the first pair differed by 114 ms, even though neither
upload encountered backpressure. Loaded Gateway changed direction between
passes. In the second pass its worker took 408 ms between first and last
input reads with ROOM and 3.9 ms with immediate retries. Whether the reader
ran alongside Source dominated that interval. There are too few builds
to infer an end-to-end speed change. The reason to park is the large CPU
saving when the pipe fills. The longer loaded tail is a real cost, still
small compared with compilation and within the existing job deadline.

## Hello

Two four-vCPU boots of `./run.sh incognito=1 _build/tests/hello.bin`
per policy in retry, ROOM, retry, ROOM order, without probes. Synchronous
and batched NOP ns per operation were 1,272 / 7, 1,029 / 5, 1,041 / 5
and 1,038 / 5. This workload does not run Source.
