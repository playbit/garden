# Reading scalar constants in Garden

This is the [A9](../../docs/lang_plan.md#reading-checked-constants-as-data)
frontend experiment for [#821](https://github.com/playbit/garden/pull/821).
The [measurements](../../docs/measurements/checked-scalars.md) cover a tiny
G caller, two instances of that caller and one shared checker.

## Reproduce

Use the PR checkout on a [Garden build Mac](../../docs/running.md#build-dependencies).
Start from the repository root with an idle build directory. The measured
base is `9e0bc5035`. All experimental products go under
`_build/checked-scalars`. The VMs are headless with incognito stores.

```sh
gmake -j4
./run.sh incognito=1 _build/tests/hello.bin
tools/build-app.sh tests.compiler.frontend.main
python3 -B tools/checked-scalars/build.py
python3 -B tools/checked-scalars/scratch.py
python3 -B tools/checked-scalars/run.py verify
python3 -B tools/checked-scalars/run.py memory
python3 -B tools/checked-scalars/run.py time
```

Use Python with assertions enabled. `smoke` in place of `time` tries a
single round. Each mode has a private copy of src. `build.py` applies
[the compiler patch](check.patch) there and uses the build's lang and
app-backend. Inspect `{whole,local,remote}/trial.main/` and
`remote/trial.serve/` under the build directory. Each contains the
checker traversal (`closure`), direct program requirements (`app.deps`),
emitted C, ELF, linked symbols and flat binary. For example,

```sh
cd _build/checked-scalars
grep '^fn sys.compiler' local/trial.main/closure
grep -E ' f_(file|scalar_body|publish)$' local/trial.main/symbols
cat remote/driver.main/app.deps remote/trial.main/app.deps
```

## What a read means

The [14 original inputs](cases/) are separate documents. [check.py](check.py)
adds byte strings and expectations. A second VM runs the unmodified
`tests.compiler.frontend` in standalone Whole mode on each distinct input
with path `file.g`, no entry and no other file. Its success report is a
layout. Compare its status and complete diagnostics, then compare the
instrumented Whole values, types and spans with independent expectations
and both placements. No input becomes a program.

- [reader.g](reader.g) runs the ordinary scanner and parser on the slice.
  Refuse over 4096 bytes, over 64 declarations, nonconstant declarations,
  other result types and unsupported expressions. Leave parser nesting
  limits in force. A report exceeding 60 KiB becomes a single limit error.
  An empty file has zero rows. A missing reference fails the read. The
  application decides whether a required setting is absent.
- Whole calls `unit.check_unit` after the common admission checks. Replace
  its final report with `publish`. Local follows resolved references to
  prepare numeric constants in first-use order, sharing the numeric step
  of `fold.check`. It supplies a smaller expression walk to the same
  ordered constant pass. It uses the compiler's binding,
  name lookup, operand, type and folding routines. The walk is separate
  control flow to keep in sync with `instance.body`. No separate grammar
  or evaluator is involved.
- Only after every definition folds and its resolved type checks do we
  emit [rows](scalar.g) in source order. The tag comes from the compiler's
  type table. Both spans are half-open byte offsets. The declaration starts
  at `const` and ends with the initializer, before the explicit or implicit
  semicolon. A literal means one integer token. Parentheses, unary minus,
  units and references count as computed. Comments inside a span stay.
- [The caller](trial.g) holds an immutable input, decodes each private row,
  matches on its typed payload and reads its name from that input. Only the
  test report is text. A failure carries diagnostics alone. Tests alternate
  good reads, failures and edits. No result cache, filesystem lookup, source
  graph, prelude file, program selection by the document or application
  policy participates.
- [The driver](driver.g) pins binaries through the existing test selection
  and starts the workers. In the supplied case it gives each caller a writer
  to the same [checking cell](service.g). A [request](remote.g) gives a
  read-only copy of the input, its exact length and a fresh reply writer.
  Return a read-only result and its exact length. The cell is serial and
  trusted by the harness. Failed infrastructure operations end the test.
  The experiment defines no public API or durable wire format.

```mermaid
flowchart LR
  D["Driver"] -->|"Frozen Clock.g, 35 bytes"| C["G caller"]
  C -->|"Borrow"| W["Whole or local"]
  C -->|"Copy and reply channel"| S["Supplied cell running local"]
  W -->|"Checked rows or diagnostics"| C
  S -->|"Frozen result"| C
  C -->|"OFFSET_MINUTES, int −480, computed, [0,34), [27,34)"| T["Test report"]
```
