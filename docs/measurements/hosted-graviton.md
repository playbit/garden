# 2026-12-29, Garden in Nitro Sandboxes on Graviton4, RAM, start, batches and cost

The first hosted run, step 3 and part of step 4 of [Management
first](../machines_plan.md#management-first). One EC2 `m8g.xlarge` in
us-west-2: 4 vCPUs of which one core belongs to the parent, 16 GiB,
Amazon Linux 2023 with Linux 6.18.65 and 4 KiB pages, Firecracker 1.19.0,
12 GiB set aside for sandboxes. Guests had Garden Linux 7.3.3 with
`linux/firecracker.config`, 4 KiB pages, direct and debug mode and one
vCPU unless named. The guests' images were built at `9447bdf17`. The
reference builds and the client of the last section ran on a Mac.

A second parent of the same kind, 35 minutes later, repeated the checks with
the runner at `adc7e2126`, and gave the idle figures below. Its three
batches of twelve on three vCPUs took 3.09 to 3.13 s, as the first one's.

A third, on Dec 30, ran the checks at `83027e668`, with every fix to the runner
and main's change to the installation key (#989). All 91 passed, among them
that a worker without Source refuses a source operation and a start that asks
for a trusted build. Two batches of twelve on three vCPUs, from that day's
compiler and sources, took 3.22 and 3.25 s with the Mac's bytes. The parent was
ready after 29 s and gone two minutes after its launch, about $0.005.

## Start, RAM and idle

Times are from the runner's start to the console line or stream.

| Boot | RAM | Runs | Kernel | Bedrock | Service |
|---|---:|---:|---:|---:|---:|
| C Hello | 256 MiB | 5 | 0.332 s | 0.532 s | |
| Batch compiler | 2,048 MiB | 1 | 0.435 s | 0.635 s | 0.724 s |
| Batch compiler | 384 MiB | 1 | 0.346 s | 0.546 s | 0.633 s |

- **Hello** exits 0 with 256, 192, 128 and 96 MiB, the last three once
  each. With 64 MiB Nitro does not start the guest. It took 1,754 ns a
  synchronous NOP (1,753 to 1,758) and 12 ns a batched one, medians of five.
- **Reserved RAM** is the guest's whole size plus 2 MiB: 258 MiB for a
  256 MiB worker, from its start to its end, used or not.
- **An idle worker** cost the parent 0 to 10 ms of Firecracker CPU and 0 to
  20 ms of the runner's in 30 s, two workers read from `/proc/PID/stat` in
  ticks of 10 ms. Their memory was 18 MiB for a runner and 261 MiB for a
  Firecracker, nearly all of it the guest's mapped RAM. An idle worker also
  keeps its vCPU: three guests of one vCPU fill this parent whatever they do.
  The guest's own idle CPU use cannot be seen from the parent and was not
  measured.
- **Cleanup.** An orderly halt took 0.087 s. After every case the pool was
  back at its first value and no Firecracker was left.

## Batches

A batch boots a VM for itself, builds and powers off. The driver ran on the
parent. *Twelve* is Hello, Ping, nine more programs up to Sketch's file test
(1.28 MB) and the gateway. Every binary had the SHA-256 of the same root
built on the Mac.

| Programs | VMs × vCPUs | RAM each | Runs | First program | Whole batch | Programs a minute | Cost a batch |
|---:|---|---:|---:|---:|---:|---:|---:|
| 1 | 1 × 1 | 2,048 MiB | 3 | 1.41 s | 1.60 s | 38 | $0.000083 |
| 12 | 1 × 1 | 2,048 MiB | 2 | 1.41 s | 4.69 s | 154 | $0.000243 |
| 12 | 1 × 2 | 4,096 MiB | 2 | 1.29 s | 3.54 s | 203 | $0.000183 |
| 12 | 1 × 3 | 6,144 MiB | 3 | 1.35 s | 3.11 s | 232 | $0.000161 |
| 12 each | 3 × 1 | 1,536 MiB | 3 | 1.46 s | 4.77 s | 453 | $0.000082 |

Three small VMs did twice the work of one large one. vCPUs run out before
RAM does: the twelve also built in 1,024 and 768 MiB in the same time, once
each. Nothing between 768 and 512 MiB was tried. With 512 MiB Sketch's file test failed and the other eleven were
right.

## Cost

$0.1863 an hour: $0.1795 for the instance, $0.0050 for its public address,
$0.0018 for 16 GB of gp3. The prices are AWS's of the day, not a bill. The
table charges a batch for the whole parent while it ran and for nothing
else.

- **The first session:** 10.3 minutes from launch to termination, $0.032. It
  completed 25 batches, 19 of twelve programs and 6 of one, and failed
  one. All the idle time, other checks and the failure included, that is
  $0.0017 for each completed batch of twelve, taking the small ones as free.
- **One batch on a parent of its own:** the parent was ready 28 s after its
  launch, and the second one 29 s, with the reboot that the memory pool needs. EC2 charges at least
  a minute, so about $0.003.
- **A parent left running** costs $4.47 a day with no batch at all.

## From a Mac over SSH

[The CLI of #983](https://github.com/playbit/garden/pull/983) against a
256 MiB worker, wall time of the command, a few times each over the
three sessions. A command that only asks took 0.6 to 0.8 s, nearly all of it a
new SSH connection.

| Command | Time |
|---|---:|
| `garden boot`, until the gateway answers | 1.3 to 1.5 s |
| `garden cells`, `binaries`, `instances` | 0.6 to 0.8 s |
| `garden push` of 72 KB | 0.67 to 0.72 s |
| `garden start` | 0.58 to 0.67 s |
| `garden halt` | 0.7 to 0.8 s |
