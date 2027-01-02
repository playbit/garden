# A batch of tests on another Garden

[`tools/test-batch.py`](../tools/test-batch.py) compiles and runs G tests on a
Garden that is set up for it, on this Mac or on another machine. This Mac sends source and
gets results. It compiles nothing and boots nothing.

```sh
gmake && gmake firecracker
python3 tools/test-batch.py up -n HOST --count 2     # once for a toolchain
python3 tools/test-batch.py run -n HOST math names tree
python3 tools/test-batch.py run -n HOST --all
python3 tools/test-batch.py down -n HOST
```

`HOST` is an ssh destination with python3: a Mac with macOS 27 or later, or a [Linux
parent](firecracker.md) with Firecracker on its `PATH`. `local` is this Mac. Set
`GARDEN_TEST_SSH` for an ssh command with options, such as a key. Exit 0
means every test passed, 1 that one failed, 2 that it is not known for all.

```mermaid
sequenceDiagram
    participant A as Agent A, revision 1
    participant B as Agent B, revision 2
    participant W as Worker w0
    participant T as Cells in w0
    A->>W: lease, then changes to the held source, "math names"
    B->>W: lease: waits, or takes w1
    W->>T: compile what it has no program for
    loop each test, once
        W->>T: start, wait, read its log
    end
    W-->>A: each outcome, with the source's digest and the job's number
    A--xW: the connection ends, and the lease with it
    W-->>B: w0 is free
```

## What a batch sends

- The G files under `src` that git tracks, as they are in the checkout, edits
  included. An untracked G file or a link stops the run: `git add` it first.
  The one generated file that goes along has two digests and nothing else.
- Nothing from outside the checkout: a directory that is a link stops the run too.
- Only what differs from the source the worker holds. A digest decides that, not the
  client's memory. A worker that holds something else says so before any test starts.
- The compiler's inputs, when the worker does not hold them.

Everybody who can use a worker shares it, and its tests can read what an
earlier batch left in its stores. Use it for our own sources and tests.

## One toolchain for each set of workers

`up` puts workers under `~/garden-tests/` in a directory named for the toolchain: the compiler, what it links,
Bedrock, the cell launcher, the kernel's sources and the worker's own programs, which have the
compiler in them. An edit of `src/sys/compiler` counts at once, one of Bedrock or the runtime once `gmake` has built it. A
checkout whose toolchain differs finds no workers there and has to run `up`.
The worker compares it again. So what is built of those layers is never tested with
an older one by mistake. Checkouts share workers if they differ only in source that the worker's programs do not
use, such as tests or `std.scene`. A syntax error outside `src/tests` leaves the
toolchain without a name, so nothing runs and `lang` says where it is.

A worker boots when a batch needs it and ends after an hour without one. `down`
ends the workers, deletes what `up` put there and fails if anything is left. It
also ends a batch that runs and turns away the clients that wait. After an edit that changed the
toolchain it names the ones that are there, for `--toolchain`.

## When something is lost

| Lost | Result |
|---|---|
| The connection | The same result, over a new one |
| The connection before the start is confirmed | The same result, found by the batch's label, or unknown |
| The worker, or its answers for a minute | Unknown |
| The client, by Ctrl-C or SIGTERM | The batch is stopped. Unknown |
| The client, by SIGKILL | The batch runs to its end, and then the worker is free |

A client whose network goes dark keeps its worker until the host's sshd notices.

**A job is not sent again once its start could have been taken.** Unknown is
exit 2. Whether to run the tests again is the caller's decision.

## Which tests can run

`python3 tools/test-batch.py list` prints them, and why not for each other test whose `main` takes nothing.
A test needs its expected output as `-- run: ` lines in its file, all printed by its own cell, in 32 lines or less.
Excluded are tests that

- keep data in the store, as tests share a few stores,
- start other programs or have blob constants, which need Source or init,
- expect a failure,
- are in the script's table `ELSEWHERE`, for what no rule can tell.

A test that asks for a new environment without a rule for it is refused at
its start, and the batch is incomplete. Displays, input, GPU, boot, recovery
and the Pi keep their own tests.

**A test is judged by its own cell.** A cell that it starts can fail unseen.
Lines of its file that begin with `bedrock: ` are not compared, and the result says so.

## How it works

The worker is a boot archive whose first cell holds the Instance and speaks the
[agent port's](../cell/agent.h) records. A `PUSH` brings the job, a watched `START` runs the
[supervisor](../tools/compiler/test_batch.g) as one cell, and that cell's log is the
result. The [managed service](hosting.md) can run the same image without a change: nine tests passed as
one `LAUNCH`. Its disposable workers take one launch each, so a batch there always compiles everything.

`python3 tests/test-batch.py [--host HOST]` checks all of the above with two
workers of its own. [Measurements](measurements/current/combined-test-batch.md)
