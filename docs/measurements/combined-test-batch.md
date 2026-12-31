# 2026-12-30, tests built and run by one Garden, edit to result, CPU and bytes

After an edit to one of nine tests, a Garden that compiles and runs the batch
itself gave the result sooner than compiling in a VM of its own and running on
an instance that stays up. It was 1.1 s sooner on this Mac, in 7 of 8 rounds,
and 1.4 s on another, in 8 of 8. **Compile where the tests run.** With nine
tests the other Mac beat a worker of its size here only in rounds where this one
was slow, with 48 in 3 of 4. With nothing to compile, nine tests gained 0.2 s.

On one Mac a compiler VM that stays up between builds has most of that gain, for about
a tenth of the code, though it was slower with an empty cache. **Do that first.** The
supervisor has its use when the tests run on another machine.

Both Macs were busy with other work. An idle one was not measured, and nothing
ran on Graviton. The supervisor is an experiment on a branch, not on main.

## What ran

One submission holds the source and the names of the tests. The worker compiles
what it lacks, runs each test once as a cell of its own and keeps one result.

```mermaid
sequenceDiagram
    participant C as Client
    participant F as Worker's first cell
    participant S as Supervisor, one a batch
    participant T as Compilers and tests
    C->>F: PUSH job, START with WATCH
    F->>S: Job, kept source and programs
    F-->>C: STARTED, the exact cell
    S->>T: Compile the misses, a cell each
    loop Each test, once
        S->>F: Run these bytes
        F->>T: Start a cell
        T-->>F: Its own end and log
        F-->>S: Outcome
    end
    S-->>F: Exit 0, 1 or 2
    F-->>C: COMPLETED
    C->>F: LOG of that cell, on any connection
    F-->>C: Every outcome, bound to source and job
```

- **Built here** is `tools/programs.py`, which boots a compiler VM of 1 vCPU and 2 GiB a
  job when a program is missing, and [the batch driver](hosted-test-batch.md), which
  uploads the programs and starts them one after the other.
- **Supervisor** compiles in the worker, one program at a time on 1 vCPU, up to four
  on 4 vCPUs.
- **Here** is an M5 Max with 18 CPUs, **there** an M4 Pro over `ssh` at 8 to 24 ms ping.
  Both have macOS 27.2.
- **Workers** stay up between batches. One of 1 vCPU has 512 MiB, one of 4 has 2 GiB.
  All run the [hosted bundle](../firecracker.md) with Virtualization in Firecracker's
  place.

All arms are built at `745d81a26`, whose compiler and tests equal those of the
[earlier comparison](hosted-test-batch.md) at `f14842939`. Unedited programs had the
same bytes wherever they were compiled. The arms take turns in each round, and another
one goes first in the next.

The [supervisor](https://github.com/playbit/garden/blob/4cca9a640ef4399123c82e06f57ade2577316904/tests/suite/suite.g), [its client](https://github.com/playbit/garden/blob/4cca9a640ef4399123c82e06f57ade2577316904/tests/suite.py),
[its check](https://github.com/playbit/garden/blob/4cca9a640ef4399123c82e06f57ade2577316904/tests/suite-check.py) and [this comparison](https://github.com/playbit/garden/blob/4fd9c175aead88b596f7f651c10646b23c191be9/tests/suite-measure.py)
are on the branch `claude/garden-build-test-experiment-23da0d`.

## Nine tests

From the command to the result, medians and ranges of eight rounds at load 36 to 84.

| Seconds | Cold | Unchanged | One test edited |
|---|---:|---:|---:|
| Built and run here, 1 vCPU | 2.36 (2.12–7.59) | 1.50 (0.99–3.20) | 3.29 (1.98–7.90) |
| Built and run here, 4 vCPUs | 2.83 (2.28–7.69) | 1.51 (1.09–3.38) | 3.27 (2.13–8.50) |
| Built here, run there | 3.12 (3.01–7.48) | 2.01 (1.62–3.75) | 3.78 (2.62–7.67) |
| Supervisor here, 1 vCPU | 1.96 (1.53–8.11) | 1.27 (0.82–3.24) | 3.06 (1.33–6.65) |
| Supervisor here, 4 vCPUs | 2.52 (1.44–5.43) | 1.54 (0.84–2.72) | 1.63 (1.34–6.72) |
| Supervisor there, 1 vCPU | 2.52 (1.91–5.27) | 1.53 (1.07–1.99) | 2.00 (1.49–3.17) |

| CPU seconds of this Mac | Cold | Unchanged | One test edited |
|---|---:|---:|---:|
| Built and run here, 1 vCPU | 2.07 | 0.83 | 1.76 |
| Built and run here, 4 vCPUs | 2.11 | 0.92 | 1.84 |
| Built here, run there | 1.73 | 0.53 | 1.44 |
| Supervisor here, 1 vCPU | 1.48 | 0.86 | 1.31 |
| Supervisor here, 4 vCPUs | 1.67 | 0.90 | 1.40 |
| Supervisor there, 1 vCPU | 0.59 | 0.56 | 0.55 |

After an edit, in the same round:

| Seconds sooner than | Supervisor here, 1 vCPU | Supervisor here, 4 vCPUs | Supervisor there |
|---|---:|---:|---:|
| built and run here, 1 vCPU | 1.09, in 7 of 8 rounds | 1.26, in 7 of 8 rounds | 1.40, in 8 of 8 rounds |
| built and run here, 4 vCPUs | 0.95, in 7 of 8 rounds | 1.30, in 7 of 8 rounds | 1.38, in 8 of 8 rounds |

Rounds differ by a factor of four, and the recorded load does not predict which. In
the four where building here was fastest, the supervisor here took 1.33 to 1.57 s and
the one there 1.49 to 1.80 s. In the other four the one there was ahead of the
one here of its size.

*Cold* is a worker just booted with an empty store, and an empty program cache here.
Boots are not in the table: 0.40 s here, 0.52 s there. A halt took 0.36 s and 0.57 s.

| Of one batch | Built here | Supervisor |
|---|---:|---:|
| Requests that wait for an answer | 2 a test | 2 a batch |
| Sent cold / unchanged / edited | 855,468 / 0 / 76,108 B of programs | 8,130,599 / 1,224 / 3,612 B |
| Received | 14,564 to 23,640 B, [measured before](hosted-test-batch.md) | 1,036 to 1,204 B |
| Compiler jobs cold / unchanged / edited | 9 / 0 / 1 | 9 / 0 / 1 |
| VMs booted for it | 1 / 0 / 1 | 0 |
| Cells started, cold | 9 tests | 9 tests, 9 compilers, a reader, the supervisor |

A cold batch sends all of `src`, 7.4 MB, and the compiler's inputs. Of the 2.00 s there
after an edit, the client took 0.59 s to freeze the tree and have `lang check` name what each
test needs. The worker took 0.47 s to read the whole tree and compile one program, and
0.27 s to run nine tests. Connecting and `ssh` are the rest.

## 48 tests

The same, four rounds at load 29 to 99.

| Seconds | Cold | Unchanged | One test edited |
|---|---:|---:|---:|
| Built and run here, 1 vCPU | 7.02 (5.21–10.89) | 5.54 (4.36–12.27) | 6.20 (4.76–8.20) |
| Built and run here, 4 vCPUs | 9.02 (7.84–11.05) | 6.46 (5.16–23.36) | 6.40 (6.23–11.56) |
| Built here, run there | 8.16 (7.69–8.63) | 5.26 (4.77–5.98) | 6.18 (5.89–6.97) |
| Supervisor here, 1 vCPU | 6.72 (6.03–7.36) | 4.63 (3.36–7.05) | 5.33 (3.99–17.97) |
| Supervisor here, 4 vCPUs | 7.44 (5.23–9.30) | 5.92 (5.41–7.83) | 5.97 (5.66–24.18) |
| Supervisor there, 1 vCPU | 5.50 (5.46–6.17) | 3.81 (3.52–4.65) | 4.75 (4.13–4.99) |

| CPU seconds of this Mac | Cold | Unchanged | One test edited |
|---|---:|---:|---:|
| Built and run here, 1 vCPU | 5.99 | 3.60 | 4.43 |
| Built and run here, 4 vCPUs | 7.90 | 5.30 | 5.89 |
| Built here, run there | 2.90 | 0.61 | 1.50 |
| Supervisor here, 1 vCPU | 5.23 | 3.64 | 4.07 |
| Supervisor here, 4 vCPUs | 6.99 | 5.49 | 5.63 |
| Supervisor there, 1 vCPU | 0.80 | 0.81 | 0.72 |

After an edit, in the same round:

| Seconds sooner than | Supervisor here, 1 vCPU | Supervisor here, 4 vCPUs | Supervisor there |
|---|---:|---:|---:|
| built and run here, 1 vCPU | 0.77, in 3 of 4 rounds | −0.45, in 2 of 4 rounds | 1.63, in 4 of 4 rounds |
| built and run here, 4 vCPUs | 0.97, in 3 of 4 rounds | 0.33, in 3 of 4 rounds | 1.92, in 4 of 4 rounds |

## Keeping the compiler VM

The simpler change: today's build and driver, but the compiler's VM stays up and takes
one build after the other. [It](https://github.com/playbit/garden/blob/4fd9c175aead88b596f7f651c10646b23c191be9/tests/suite-keep.py) is a loop in the VM's
first cell and a process here that holds the connection, 130 lines. The VM has 1 vCPU
and 512 MiB, as the supervisor. This was a run of its own on 2026-12-31, eight rounds of
nine tests at load 115 to 179 and four of 48 at 96 to 138, so compare within this table
only.

| Seconds | 9: cold | 9: unchanged | 9: one edited | 48: one edited |
|---|---:|---:|---:|---:|
| A compiler VM a build, run here | 3.72 (2.54–9.31) | 1.81 (1.47–3.13) | 4.88 (3.16–8.25) | 10.01 (9.48–12.22) |
| The VM kept, run here | 5.04 (2.93–9.14) | 1.76 (1.40–3.24) | 3.64 (2.78–6.23) | 8.44 (8.07–14.25) |
| Supervisor here | 3.93 (2.54–8.84) | 1.59 (1.09–3.30) | 3.74 (2.39–4.97) | 8.44 (7.97–12.86) |
| Supervisor there | 2.37 (1.79–3.55) | 1.49 (1.16–3.39) | 2.27 (1.59–2.72) | 4.22 (4.01–5.01) |

After an edit to one of nine, in the same round, the kept VM was 1.3 s sooner than a VM a
build, in 8 of 8, and the supervisor here 1.7 s, in 8 of 8. The supervisor was 0.2 s
sooner than the kept VM, in 5 of 8, and 0.2 s with 48 tests, in 2 of 4. So **on one Mac
keeping the VM has most of the gain**. With 48 the kept VM was 1.3 s sooner than a VM a
build, in 3 of 4, and 2.0 s later in the fourth.

With the tests on the other Mac, the supervisor there was 1.7 s sooner than building in
the kept VM here and running there, in 8 of 8, and 2.0 s with 48, in 4 of 4. A kept VM
there was not measured.

With an empty cache the kept VM was slower: by 0.5 s with nine tests, sooner in 3 of 8,
and by 0.1 s with 48, sooner in 1 of 4, where the build alone took 4.13 s against 2.71 s.
It compiles one program at a time, and a VM a build has up to eight jobs of 2 GiB. Which
size suits real builds is open: Home alone needs over 384 MiB.

The nine programs had the bytes of today's build, twelve edits in a row took no longer at
the end, and a build after two refused ones had the same bytes. A build tool that kept a
VM would have to handle what the experiment does not:

- **A new compiler.** `tools/programs.py` names a program by the compiler on disk, not by
  the one that the VM runs. An old VM's program would go into the shared cache as the new
  compiler's. So the VM must be bound to its compiler's digest.
- **No memory.** The driver tells that from the VM's console, which it does not have here.
  A good program then reads as refused, exit 1 in place of 2.
- **A client that leaves in a build.** It ends the VM.

## The link

The nine and the 48 tests on the other Mac with nothing to compile, and a delay added
to each round trip. Seconds for the whole command, medians of two to five rounds.

| Added delay | 9, one start a test | 9, one submission | 48, one start a test | 48, one submission |
|---:|---:|---:|---:|---:|
| 0 ms | 1.12 | 1.06 | 4.53 | 3.55 |
| 40 ms | 3.29 | 1.66 | 11.05 | 4.32 |
| 120 ms | 6.49 | 2.83 | 20.66 | 5.49 |

A test started from here costs 2 to 3 round trips. One submission costs 15 to 19 for
the whole batch, most of them `ssh` connecting. So the delay of each test is gone, and
that of the batch stays.

## Memory

| Compiling one program at a time | Passed | Did not |
|---|---:|---:|
| Budget of the supervisor and its compilers, 48 programs in a VM of 2 GiB | 192 MiB | 160 MiB |
| The whole VM, nine programs | 320 MiB, budget 224 | 256 MiB, budget 192 |

A test has its own budget beside the supervisor's. Sixteen edits in a row in one 512 MiB
worker took the same time from the second to the last, and nothing was left at its halt.

## What the result can say

[The check](https://github.com/playbit/garden/blob/4cca9a640ef4399123c82e06f57ade2577316904/tests/suite-check.py) passes 19 batches. Wrong text at exit 0, another exit
code, a fault, a deadline and a compiler diagnostic each fail their test alone. A
refused start, a compiler past its deadline and output that the log lost make the
batch incomplete, exit 2. The last was also tried beside a test that failed. The
console showed every test started once at most, in these too:

| Lost | What the client got |
|---|---|
| Link, while a test ran | The same result on a new connection |
| Link, before the start was confirmed | The same result, found by the batch's label |
| Link, and the worker booted again | Unknown, also when another client's batch had taken the same cell and incarnation. It does not send the job again |
| The supervisor, stopped | Unknown, its test stopped with it. The next batch passed |
| The VM, killed | Unknown. A new boot ran the next batch |

Every answer carries the job's random number, since a cell index and incarnation come
again after a boot. The result also carries the digest of the G source it compiled. That
is not a project's directory revision, which the caller has to keep beside it.

Limits:

- A cell's log keeps 32 lines. A batch has at most 64 tests, and a test that prints
  more is unknown. The first cell's log forgets old labels, so a label that is not
  there does not mean that the batch did not start.
- A test is judged by its own cell. 17 of the 48 start others, and the log of a cell
  is gone when another takes its slot. The result gives their number. A child that
  faults unnoticed does not fail its test, and the console driver would show it.
- A cell that a test started and that holds its own handle outlives the test. One kept
  running into the next batch, and shared its CPU and memory. None of the 48 leaves one.
  The supervisor would have to stop every cell charged to the test's budget.
- Tests take turns with the same few stores, so only programs that commit nothing run.

## Which tests can move

`src/tests` has 289 files, 135 with a `main` that takes nothing.

| Tests | |
|---:|---|
| 48 | pass with both runners |
| 4 | pass with the supervisor. Three print from other cells, which the driver counts, and `ride_cases` [needs two vCPUs](hosted-test-batch.md) |
| 15 | qualify by their file and do not pass: ten need blob assets, three print what their file does not say, two were still running at their deadline |
| 34 | keep data in a store, and need a fresh one each |
| 34 | have no declared output (23), expect a failure (7), start other programs (3) or print over 32 lines (1) |

Fresh boots stay for the kernel, Bedrock, init, boot, recovery and stores kept across
a restart. Displays, input, GPU and the Pi stay with their devices.

## What it would take on an ordinary Garden

G can already spawn a `cap prog0`, wait for its exit and stop it. The child shares
its parent's memory budget and name. Three things are missing for a supervisor that
is an ordinary program:

- turning bytes just compiled into a program,
- a budget and fresh data for each test,
- the test's output. Only the Instance reads another cell's log.

Here the worker's first cell has the Instance and does these for the supervisor, one
narrow request a test. In an ordinary Garden init would have to, which changes what a
cell may do. That is a person's decision and was not made here.

## What could go

If a supervisor replaces the present path, the 48 tests no longer need a compiler VM
a build, a copy of each program on this Mac, its upload, two requests a test or a boot
a test. Images still need programs exported. Nothing is deleted yet.

The supervisor is about 2,000 lines with its client and checks, and it stands on a first
cell that only a test worker has. On one Mac a [kept compiler VM](#keeping-the-compiler-vm)
does nearly as well. So main gets the numbers and not the code.
