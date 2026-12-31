# 2026-12-30, tests built and run by one Garden, edit to result, CPU and bytes

After an edit to one of nine tests, a Garden that compiles and runs the batch
gave the result in 1.59 s on another Mac. Compiling here and running on an
instance that stays up here, the fastest way until now, took 3.03 s. The other
Mac was faster in 7 of 7 rounds. The same supervisor on this Mac took 2.56 s
and was faster in 6 of 7. **Compile where the tests run.** With nothing to
compile, sending nine tests away gained nothing.

This Mac was busy with other work throughout, and the gain grows with that. The
fastest rounds were 2.23 s for compiling here, 1.45 s for the other Mac and 1.69 s
for the supervisor here. An idle Mac was not measured. The supervisor is an
experiment on a branch, not on main.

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

| Arm | Compiles | Runs |
|---|---|---|
| Present path | `tools/programs.py`, a compiler VM of its own when there is a miss | [The batch driver](hosted-test-batch.md) on a worker that stays up |
| Supervisor | The same compiler, in the worker | The same worker |

This Mac is an M5 Max with 18 CPUs, load 87 to 123. The other is an M4 Pro over
`ssh` at 8 to 24 ms ping, also busy with CI. Both have macOS 27.2. Every worker
has 1 vCPU and 512 MiB under the [hosted bundle](../firecracker.md), with
Virtualization in Firecracker's place. All arms are built at `745d81a26`, whose
compiler and tests equal those of the [earlier comparison](hosted-test-batch.md)
at `f14842939`. Both machines gave the bytes of the build here for each program.
Nothing ran on Graviton.

The [supervisor](https://github.com/playbit/garden/blob/fef9309781c9598a692050e02ab75475358400a6/tests/suite/suite.g), [its client](https://github.com/playbit/garden/blob/fef9309781c9598a692050e02ab75475358400a6/tests/suite.py),
[its check](https://github.com/playbit/garden/blob/fef9309781c9598a692050e02ab75475358400a6/tests/suite-check.py) and [this comparison](https://github.com/playbit/garden/blob/fef9309781c9598a692050e02ab75475358400a6/tests/suite-measure.py)
are on the branch `claude/garden-build-test-experiment-23da0d`.

## Nine tests

Seconds from the command to the result, medians and ranges of seven rounds, the
arms one after the other in each. *Gain* is the present path less this arm,
paired by round.

| | Cold | Unchanged | One test edited |
|---|---:|---:|---:|
| Present path | 3.69 (2.27–10.20) | 1.09 (0.95–4.14) | 3.03 (2.23–10.50) |
| Built here, run on the other Mac | 3.90 (3.07–9.26) | 1.67 (1.53–3.03) | 3.48 (2.87–9.55) |
| Supervisor here | 3.80 (1.72–8.65) | 1.99 (0.82–3.47) | 2.56 (1.69–6.73) |
| Supervisor on the other Mac | 2.05 (1.85–4.21) | 1.20 (1.04–2.36) | 1.59 (1.45–3.75) |
| *Gain*, built here, run on the other Mac | −0.12, faster in 3 of 7 | −0.45, faster in 2 of 7 | −0.45, faster in 2 of 7 |
| *Gain*, supervisor here | +0.54, faster in 6 of 7 | +0.13, faster in 5 of 7 | +0.63, faster in 6 of 7 |
| *Gain*, supervisor on the other Mac | +1.73, faster in 7 of 7 | +0.05, faster in 4 of 7 | +1.49, faster in 7 of 7 |
| CPU of this Mac, present path | 2.73 | 0.87 | 2.27 |
| CPU of this Mac, built here, run on the other Mac | 2.40 | 0.55 | 2.00 |
| CPU of this Mac, supervisor here | 1.46 | 0.82 | 1.26 |
| CPU of this Mac, supervisor on the other Mac | 0.57 | 0.52 | 0.55 |

*Cold* is a worker just booted with an empty store, and an empty program cache here.
Boots are not in the table: 0.35 s here, 0.52 s there. A halt took 0.35 s and 0.58 s.

| Of one batch | Present path | Supervisor |
|---|---:|---:|
| Round trips | 2 a test | 2 a batch |
| Sent cold / unchanged / edited | 855,468 / 0 / 76,108 B of programs | 8,130,599 / 1,224 / 3,612 B |
| Received | 14,564 to 23,640 B, [measured before](hosted-test-batch.md) | 1,036 to 1,204 B |
| Compiler jobs cold / unchanged / edited | 9 / 0 / 1 | 9 / 0 / 1 |
| VMs booted for it | 1 / 0 / 1 | 0 |
| Cells started, cold | 9 tests | 9 tests, 9 compilers, a reader, the supervisor |

A cold batch sends all of `src`, 7.4 MB, and the compiler's inputs. Of the 1.59 s,
the client took 0.34 s to freeze the tree and have `lang check` name what each test
needs. The worker took 0.46 s to read the whole tree and compile one program, and
0.25 s to run nine tests. Connecting and `ssh` are the rest.

## 48 tests

The same with 48 tests that pass both ways, five rounds at load 70 to 118.

| | Cold | Unchanged | One test edited |
|---|---:|---:|---:|
| Present path | 13.83 (6.82–32.48) | 6.43 (4.20–19.66) | 9.17 (5.83–19.13) |
| Built here, run on the other Mac | 10.02 (7.70–15.87) | 5.64 (5.18–6.70) | 7.41 (6.42–9.29) |
| Supervisor here | 13.38 (6.36–30.45) | 6.45 (4.63–9.23) | 9.27 (4.75–31.16) |
| Supervisor on the other Mac | 5.53 (5.28–6.24) | 3.97 (3.73–4.29) | 4.94 (4.30–6.70) |
| *Gain*, built here, run on the other Mac | +3.82, faster in 4 of 5 | +0.79, faster in 3 of 5 | +1.76, faster in 4 of 5 |
| *Gain*, supervisor here | +0.47, faster in 4 of 5 | +0.36, faster in 3 of 5 | +0.51, faster in 3 of 5 |
| *Gain*, supervisor on the other Mac | +7.71, faster in 5 of 5 | +2.14, faster in 5 of 5 | +4.23, faster in 5 of 5 |
| CPU of this Mac, present path | 6.62 | 3.54 | 5.14 |
| CPU of this Mac, built here, run on the other Mac | 3.57 | 0.69 | 2.13 |
| CPU of this Mac, supervisor here | 4.84 | 3.59 | 4.21 |
| CPU of this Mac, supervisor on the other Mac | 0.72 | 0.72 | 0.74 |

On the other Mac compiling all 48 took 1.20 s and running them 2.9 s, of which `hello` is 1.2 s.
With more to run, sending the batch away gains also when nothing is compiled.

## The link

The nine and the 48 tests on the other Mac with nothing to compile, and a delay added
to each round trip. Seconds from the first connection to the result,
medians of two to five rounds.

| Added delay | 9, one start a test | 9, one submission | 48, one start a test | 48, one submission |
|---:|---:|---:|---:|---:|
| 0 ms | 1.12 | 0.63 | 4.53 | 3.01 |
| 40 ms | 3.29 | 1.20 | 11.05 | 3.75 |
| 120 ms | 6.49 | 2.12 | 20.66 | 4.73 |

A test started from here costs about 2.3 round trips. One submission costs about
twelve for the whole batch, most of them `ssh` connecting. So the delay of each test
is gone, and that of the batch stays.

## Memory

| Limit | Smallest that passed | Largest that did not |
|---|---:|---:|
| Supervisor and compiler, 48 programs one at a time | 192 MiB | 160 MiB |
| The whole VM, nine tests | 320 MiB | 256 MiB |

A test has its own budget beside the supervisor's. Sixteen edits in a row in one 512 MiB
worker took the same time from the second to the last, and nothing was left at its halt.

## What the result can say

[The check](https://github.com/playbit/garden/blob/fef9309781c9598a692050e02ab75475358400a6/tests/suite-check.py) passes 18 batches. Wrong text at exit 0,
another exit code, a fault, a deadline and a compiler diagnostic each fail their
test alone. A refused start, a compiler past its deadline and output that the log
lost make the batch incomplete, exit 2, also when another test failed. The console
showed every test started once at most, in these too:

| Lost | What the client got |
|---|---|
| Link, while a test ran | The same result on a new connection |
| Link, before the start was confirmed | The same result, found by the batch's label |
| The same, and the worker booted again | Unknown. It does not send the job again |
| The supervisor, stopped | Unknown, its test stopped with it. The next batch passed |
| The VM, killed | Unknown. A new boot ran the next batch |

A reused cell index and incarnation cannot pass for an old batch, as the result carries
the job's random number. It also carries the digest of the G source it compiled. That is
not a project's directory revision, which the caller has to keep beside it.

Limits:

- A cell's log keeps 32 lines. A batch has at most 64 tests, and a test that prints
  more is unknown. The first cell's log forgets old labels, so a label that is not
  there does not mean that the batch did not start.
- A test is judged by its own cell. 17 of the 48 start others, and the log of a cell
  is gone when another takes its slot. The result gives their number. A child that
  faults unnoticed does not fail its test, and the console driver would show it.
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

It is 1,900 lines, half of them the supervisor, and it stands on a first cell that
only a test worker has. So main gets the numbers and not the code.
