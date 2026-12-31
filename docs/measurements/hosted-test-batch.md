# 2026-12-30, a batch of G tests on another machine, time, CPU and bytes

No batch of ordinary G tests finished sooner on another Mac than on a running
instance of this one, from 5 tests to 46. The other Mac added 0.8 to 1.6 s
and saved at most about one second of CPU here. **Run tests on a local instance that
stays up.** Send them elsewhere to free this Mac's CPU or RAM, or for a machine
it lacks, and compile there too when the programs are not built yet.

Everything here is from two Macs. Nothing ran on Graviton for this entry.

## What ran

One batch is a list of built test programs. A driver uploads those the
instance does not hold, starts each by its SHA-256, one after the other,
and takes its exit code from the gateway's completion of that cell and its
output from the console. It is not on main. The branch
`claude/hosted-batch-driver` keeps it, with
[the driver](https://github.com/playbit/garden/blob/9c3164e7c8367c850512268db79928fa2cd954af/tests/run-batch.py)
and [the check that repeats this comparison](https://github.com/playbit/garden/blob/9c3164e7c8367c850512268db79928fa2cd954af/tests/hosted-batch.py).

| Where | Machine | Instance |
|---|---|---|
| This Mac | M5 Max, 18 CPUs, macOS 27.2, load 60 to 130 from other work | `garden boot`, 4 vCPUs, 2,048 MiB |
| Worker here | The same | The [hosted bundle](../firecracker.md), 1 vCPU, 512 MiB, Virtualization in Firecracker's place, no network |
| Worker on pbmini2 | M4 Pro, macOS 27.2, load about 17 before the runs, from CI | The same bundle over `ssh`, ping 9 to 40 ms |

A worker is an empty 256 MiB store and an image with init and the gateway.
Every program passed on all three from the same bytes, by its exit code and
the output its file declares. Built at `f14842939`. Medians and ranges of
three rounds, the machines side by side.

## Seconds a batch

| Tests | This Mac, warm | Worker here, warm | pbmini2, warm | pbmini2, cold | Uploaded cold |
|---:|---:|---:|---:|---:|---:|
| 5 | 0.15 (0.15–0.15) | 0.45 (0.43–0.45) | 0.96 (0.92–1.03) | 1.04 (1.00–1.13) | 0.6 MB |
| 10 | 0.18 (0.16–0.25) | 0.46 (0.44–0.59) | 1.09 (1.00–1.13) | 1.31 (1.24–1.56) | 1.3 MB |
| 20 | 0.41 (0.37–0.70) | 0.70 (0.69–0.76) | 1.55 (1.42–1.61) | 2.00 (1.88–3.50) | 2.3 MB |
| 30 | 1.07 (0.96–1.33) | 1.12 (1.10–1.39) | 2.16 (2.08–2.16) | 2.73 (2.63–2.94) | 3.4 MB |
| 46 | 1.40 (1.30–1.45) | 1.68 (1.41–2.12) | 3.01 (2.54–3.04) | 3.56 (3.50–3.89) | 5.1 MB |
| 46 and three more | 6.07 (6.04–7.20) | 3.89 (3.50–4.46) | 5.15 (4.79–5.69) | 5.95 (5.55–6.06) | 5.6 MB |

*Warm* is an instance that runs and holds the binaries. *Cold* is one just
booted with an empty store. Its boot is not in the table: 0.36 s for this
Mac's, 0.6 s for the worker here and 0.9 s on pbmini2. Halting and deleting
the worker took another 0.6 s and 1.0 s. A disposable worker on pbmini2
therefore took 5.4 s for the 46 tests, and this Mac 2.2 s from boot to halt.

The three more are `hello`, `link` and `ride_cases`. They look like
a gain for pbmini2 and are not one: a one-vCPU worker on this Mac beat both.
`link` took 2.9 s on the four vCPUs of the busy Mac and 0.5 to 0.6 s on
one vCPU of either machine.

## One test edited, and the rest of the cost

Nine tests, medians. The build is the same work wherever the tests run then.
A cold build has a new build directory and an empty program cache. A warm one
has the same directory, unchanged.

| | Cold | Warm | One test edited |
|---|---:|---:|---:|
| Build here, wall | 1.80 s | 0.56 s | 1.58 s |
| Build here, CPU without its VM | 0.70 s | 0.42 s | 0.67 s |
| Batch on this Mac | 0.46 s | 0.45 s | 0.41 s |
| Batch on pbmini2 | 1.41 s | 1.29 s | 1.23 s |
| CPU here, worker here, client and VM | 0.45 s | 0.43 s | 0.43 s |
| CPU here, worker on pbmini2, client | 0.12 s | 0.11 s | 0.11 s |
| Sent over `ssh` | 865,388 B | 9,024 B | 85,212 B |
| Received | 14,564 B | 18,740 B | 23,640 B |
| Compiler VMs | 1 | 0 | 1 |
| Worker VMs | 1 | 0 | 0 |
| Retries | 0 | 0 | 0 |

The driver never starts a test twice. The 46 warm tests used 1.05 s of VM CPU
here, which is what sending them away gives back. VM CPU is the difference in
`ps` time of the process that had the worker's store open.

## The link decides

A request takes about 10 ms at 8 ms ping, and a test needs two. The same nine
tests on pbmini1, over Wi-Fi with a median ping of 174 and 276 ms in two
samples, took 9.2 to 18.4 s cold and 1.2 to 4.5 s warm, three rounds built at
`f9309a64a`. The warm cells themselves ran as fast as on pbmini2.

The usual `./run.sh` boots a VM a test: 2.63 s for the nine (2.61–2.66, five
rounds). One instance for all of them, boot and halt included, took 0.95 s.

## What a hosted Graviton would need

[The first hosted run](hosted-graviton.md) has the figures to expect: 28 s until
a new parent is ready, 1.3 s for a boot over `ssh` and no faster core. No
batch above is near paying for that. A remote worker can win when it does the
compiling as well, runs many VMs at once, or has work of minutes. None of
these was measured here.
