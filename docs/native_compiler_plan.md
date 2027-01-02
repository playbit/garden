# Native G compiler

**Next for [milestone 14](project.md#6-milestones-after-m0).** Retire
the last users of G-to-C compilation. [Source](source-build.md) runs the
G compiler for development builds, and [the image's programs](#building-the-image-in-garden)
come from the same compiler.
The end goal is [A9 D6](lang_plan.md#what-d5-and-d6-must-prove).
On hardware I can edit Garden, rebuild it, boot it and recover from a
bad change with just the Garden I already have.

## Building the image in Garden

I remove the duplicate request path from [`std.fs`](../src/std/fs.g).
I can check, share and merge the change, try Home and rebuild the
installation. The same program that opens my projects on the installed
system must fit in a clean image build. The C emitter [overflowed on the
smaller native program](measurements/suspending-calls.md#one-filesystem-request-path).

For a build started outside Garden, boot a minimal Garden VM once for
a batch. Inside Garden, use the local compiler cell. The external
host starts the VM and moves inputs and outputs. The target descriptor
chooses the generated code even when the compiler runs on another
kind of machine.

```mermaid
flowchart TD
    Seed["Pinned native batch.main"] --> VM["Minimal Garden VM"]
    VM -->|build batch.main| G["Current G compiler"]
    Installed["Working Garden on hardware"] -->|build compile_job| G
    Source["Compiler source and build inputs"] --> VM
    Source --> Installed
    Inputs["Frozen source, target, runtime and ordered objects"] --> G
    G -->|binary or diagnostics| B["Build caller"]
    B -->|verified program and direct requirements| Image["Assemble image"]
    B -->|prepared program| Trial["Run or stage on this instance"]
```

Work on the open steps in parallel. The [batch driver](../tools/native-build.py)
is the boundary between the VM and image assembly. It takes a source
tree, selected roots, target inputs and an output directory, and
returns a binary or a diagnostic per root.

### Shortening the development cycle

**First priority alongside the image switch.** Run a real suite
[through Garden alone](system.md#d0-one-change-through-garden-alone).
Use one G supervisor locally and [on a hosted worker](machines_plan.md#hosted-garden-for-development).
Give it a frozen project revision, roots, compiler and budget. Compile
misses where the tests run. Keep prepared programs there. Export bytes
only for an explicit consumer such as image assembly. Run every requested
test even on a complete build hit.

Collect one [group completion](cells_plan.md#24-completing-a-test-group)
per test. Apply the [same verdict rules](system.md#judging-a-test) to a
fresh build and a cache hit. Keep the existing comparisons during migration.

**Experiment C. Assertions in G.** Start with [actors](../src/tests/actors.g)
checking both worker exits and [home_link](../src/tests/home_link.g)
checking the effect of a refused vault write directly. A diagnostic from
a helper can interleave with unrelated work. Try a shorter wait in
[llm_talk](../src/tests/llm_talk.g) through the same conversation code
while preserving the [production timeout](llm_plan.md#the-queue).
Keep output comparisons where printing is the behavior under test.
Inject a worker fault after its last send, a wrong answer at exit zero
and lost output, both required and incidental. Compare eligible tests,
verified passes, output requirements removed and elapsed time on the
same corpus. Keep boot and integration tests on their required targets.

Compare a warm test Garden, keeping the compiler VM across batches
and combined execution. [The batch reader](../tools/compiler/batch.g)
already shares one read within a batch, then ends. Move
[namespace loading](source-build.md#load-namespaces-on-demand) into
that shared preparation step. Try retaining consulted files for the same
immutable revision. Start new lookups when the revision changes.
Keep a fresh compiler cell per job and compare single roots and whole
batches against [today's costs](measurements/current/source-preparation.md).

Measure cold, unchanged, one edit and branch switch with one and several
clients. Include waiting, idle memory, total CPU and edit to result.
Check resource growth over repeated runs, a failed compiler, a lost
client and a succeeding next batch. Move ordinary cases from
[the corpus](../tests/compiler/corpus.py) as they qualify. Retain fresh
boots for recovery and actual foundation changes.

**While building from checkouts.** Keep the whole suite available as an
explicit build and in CI.

1. **Build what runs.** The development image holds no program. A boot
   reads the ones it names from the share, or from a
   [sealed image](running.md#build-and-boot) of just those. The default
   build makes Garden and no G test, and
   [one test](running.md#build-and-boot) builds with the programs it
   starts. Test programs in C and the store fixtures still come in groups.
   Count which targets still generate C, including indirect prerequisites.
2. **Avoid duplicate compilation.** [Check roots together](measurements/check-each.md)
   and use the [private worktree cache](measurements/program-cache.md)
   before starting a compiler. Batch only misses. Preserve the
   [exact inputs](source-build.md#what-determines-a-result) and verify
   returned outputs. Keep this cache independent of installed build
   reuse and installation keys. Always run the requested tests.
3. **Bound concurrent work.** Compare one and two large builds per Mac
   under a shared CPU and memory budget. Include nested makes, VM workers
   and simulation processes. Start with limits in the outer runner and
   distribute batches over available machines. Measure time waiting as
   well as throughput. Defer a scheduler, new service or LTO conversion.
4. **Qualify the transition.** Compare the selected compiler, target
   and program bytes against the existing batch driver. Retire binary
   round trips, per-test VM launches and host receipts as their last
   consumers move. Keep the retained seed independent of the test runner.
   A development receipt or a remote digest
   alone cannot authorize [installed publication](source-build.md#verified-installations).
   Require a clean offline build with the cache empty and no host service.
   Running tests alone on another Mac [did not pay](measurements/hosted-test-batch.md):
   up to 46 built tests finished sooner on a local instance that stays up.
   [Compiling and testing in one Garden](measurements/combined-test-batch.md) did
   after an edit, by about a second here and more on another Mac. Here a
   compiler VM that stays up between builds had most of that for a tenth
   of the code, and [`GARDEN_KEEP_COMPILER`](source-build.md#keeping-the-vm-between-builds)
   keeps one. It [saves about a quarter of a second](measurements/kept-compiler-vm.md)
   on a Mac that is not overloaded. Half a second of each such build is the VM
   reading the whole source tree, which
   [loading namespaces on demand](source-build.md#load-namespaces-on-demand) would cut.
   The entry lists the 48 tests that qualify and what an ordinary
   supervisor still lacks: a program from new bytes, a budget and fresh
   data for each test, and its output.

Compare clean, unchanged, second-worktree and single-edit runs with
the [local baseline](measurements/hosted-builds.md). Count generated
C files, compiler jobs, VM boots, image bytes, peak memory, CPU and
elapsed time to the test result. Require zero program compilations on
a fully reusable build. Exercise simultaneous publishers, interrupted
writes, stale inputs, a changed toolchain and a deliberately bad result.

### 1. Check without emitting

Done. [`prepare_program`](../lang/run.c) makes every check of a program
and leaves what a backend or a caller reads. Its last pass is a
[walk](../lang/program.c) that visits each concrete instance once.

```mermaid
flowchart LR
    T[Program in a tree] --> P["prepare_program: types, stacks, coroutines, last checks, hashes"]
    P -->|refused| D[Diagnostics]
    P -->|yes or no| W[Tree check, sharing, review]
    P -->|blob slots| A[Asset inventory]
    P -->|identities, direct requirements| R["lang check SRC NAME FILE"]
    P -->|checked program| B[C or native backend]
```

A diagnostic about the program belongs in the walk. The emitter reports only
its own limits. A successful check makes no promise that a particular target
has room for the binary. Source admits each program with the same function.
Never install a binary just because a compiler returned it.
[Time and memory](measurements/check-without-emission.md)

### 2. Boot the compiler from a clean checkout

`gmake native-seed` builds the [minimal compiler VM](source-build.md#building-outside-garden)
from source, pinned Linux and Dawn and a [retained native seed](source-build.md#the-retained-seed),
which compiles the compiler. It needs no built application, cache or
personal store, and no generated C. One VM compiles a batch from one tree
and survives a failed job. The table there records
[what still uses C](source-build.md#what-the-seed-is-made-of).

### 3. Keep image programs native

The Makefile and [single-app builds](../tools/build-app.sh) compile
[every G program](running.md#g-programs) in the build VM and publish a
binary only when its identity, boot type and right to its one store are
those the host checker found. It does not compare the rights to named
stores. A program the compiler refuses fails the build.
There is no retry through C. Give a new language feature its native
lowering in the change that first uses it in a program.

These still emit C. Keep each until its replacement lands:

| Consumer | What it needs | Owner | Goes when |
|---|---|---|---|
| [Probe of a replaced compiler](../tests/compiler/source.mk), `guest-control` | One program built through C to push and start | Compiler bootstrap | The emitter goes, and with it the probe's lines in the replacement test |
| [Native comparison suites](../tests/compiler/) | C's output as the expected result | Compiler qualification | Each case states what it prints. A case then needs no second compiler |
| [Host language suite](../lang/test.sh), [source test](../tests/sourceof.py) and [entry refusals](../tests/entry.py) | Emitted C that Clang accepts | Compiler qualification | The cases run on native G, and refusals come from `lang check` |
| [Replica explorer](../tests/sim/replica_cell.c) | The filesystem's code on the Mac, outside a cell | Simulation | It explores in a cell, or a host build of native G exists |
| Studies whose results are recorded: [entry-bench](../tests/entry-bench.py), [executable pages](../tools/executable-pages/), [scene compatibility](../tools/scene-compat/), [scene payload](../tools/scene-payload/), [checked scalars](../tools/checked-scalars/), [typed palette](../tools/typed-palette/), [icons](../tools/icon-study/) | Emitted C to measure | Image migration | The next change after the switch deletes them. Their measurement entries stay and name the last commit that has the tool |

With the last of these the emitter goes too, as
[listed below](#retiring-the-remaining-c-backend).

### 4. Account for coroutine memory

Compile a function once per concrete instance. A direct call uses the
running coroutine. Only `spawn coro` creates another one in the cell.
Keep suspension analysis for lifetime checks and restrictions on
initialization and scrubbed calls. Use the [native stack and context
switch](../lang/native/coro.c) for waiting. Avoid a new C state machine
or a second stackful implementation.

[The compiler](../src/sys/compiler/program.g) sizes the stack of each
spawned function: the frames of its deepest call chain, its fixed
arguments and result, and a reserve for the runtime. The build
[computes the runtime's deepest chain](../tools/native-stack.py) from its
objects and stops if the reserve is smaller. A stack is kept for the next
coroutine of its size until the cell ends. Machine stacks are separate
from [data stacks](stacks.md). [Measured use](measurements/coroutine-machine-stacks.md)
covers Home, the filesystem, networking, the compiler and a mix of one
deep coroutine and many small ones.

**Next, [remove fixed record counts](cells_plan.md#capacity-inside-one-cell).**
The stack proof does not depend on them. The check refuses any recursion
without a limit, and [a parked neighbour](../tests/compiler/nested_drop.g)
shows that a long chain of drops stays within the
[24 KiB reserve](measurements/iterative-drop.md).

Charge each `select` for its own offers. Keep them in the suspended
caller's frame through the last use by the winning arm and cleanup of
losers. A helper returning before suspension cannot own them. Include
the storage in frame sizing and check the largest call path, including
the compiler itself. Compare a coroutine without a choice, one with a
single operation and one with the largest supported choice. Keep the
remaining C backend as a control until retirement.

### Retiring the remaining C backend

The build VM's compiler comes from a [retained seed](source-build.md#the-retained-seed).
Move or retire host fixtures with their coverage intact.
When the last control and bootstrap users are
gone, delete the G-to-C emitter, inline suspension expansion, generated
frames, resume switches, per-root free lists and duplicate scheduler.
Keep unrelated C applications and foundation objects on their existing
build paths until their own replacements land. The image switch can
proceed independently of the Bedrock port.

### Finishing the native build path

The Linux service is gone. A [verified installation](source-build.md#verified-installations)
gets its key and manifest from Bedrock, and its kept builds start without a
compiler. Source and init read a result from the compiler's own Memory
[in place](source-build.md#a-build).

Rebuilding Bedrock in G and recovering a failed kernel remain separate D6 work.

## Progress

| Decision | Evidence needed |
|---|---|
| Can G generate useful code? | N0–N3 replace one running cell's runtime with a page compiled from its edited G bodies. |
| Which optimizations pay? | N4 compares each pass with the unoptimized native page. |
| Can G build the apps? | N5–N6 run Hello, the language suite and Home against the existing cell objects. |
| Can we omit LLVM from the guest? | N7 links and runs the same corpus with the native compiler alone in a test image. |
| Can the native backend build itself? | N8.0 reproduces the compiler executable from frozen checked input. |
| Can G compile its own source? | N8.1–N8.6 move the front end to G and reproduce the compiler from source. |
| Can we compile without a Linux service? | Yes. [Verified installations](source-build.md#verified-installations) get their key from Bedrock. |
| Can we maintain Garden locally? | N8.7–N8.8 qualify the installed compiler and recover on hardware. |

**Test image progress.** These results qualify the compiler in an
existing image. [The seed](source-build.md#building-outside-garden)
runs the compiler without one. The [standalone backend
test](../tests/compiler/bootstrap.py) reproduced the complete compiler
executable from frozen checked input. See the [paired measurements](measurements/native-bootstrap.md).
The [G source reader and checker](../tests/compiler/snapshot.py) compare
frozen snapshots for all Garden programs. The [source entry
suite](../tests/compiler/entry.py) builds and runs a subset directly
from those packs. It compares complete Mac and web images with a
checked-stream control. The [standalone source compiler](../tests/compiler/selfhost.py)
rebuilds its own frozen closure through the test port, including
an edited backend and rollback. Each of the six stages builds the raw
frontend and compiles the full executable corpus for both profiles.
See the [rebuild trace and measurements](measurements/native-rebuild.md).
The [build suite](../tests/compiler/corpus.py) feeds the same compiler
stored records for both target profiles, compares complete diagnostics
for four build refusals and runs both profiles' recorded scenarios on
the Mac runner. The web runs use the browser test image with web
companion binaries. Chromium separately builds and runs Hello.
See the [peak memory measurements](measurements/native-corpus.md) and
[inventory of prebuilt objects](measurements/native-source.md#rebuild-trace).
These suites still import the graph on the host. The [batch
build](source-build.md#preparing-source-in-g) reads the files in G. The [raw frontend
test](../tests/compiler/frontend.py) checks whole files, named roots and
directory trees in a G cell. The pinned fixtures match 255 check reports,
159 accepted build inputs and 340 rejections, including diagnostic
order and source locations. G makes its own [last
checks](../src/sys/compiler/late.g) of a program, as C does in
[`program.c`](../lang/program.c). C alone still checks the layouts of
`std.mailbox.Packet`, `std.replica.Boot` and `std.replica.Control`, the
schema limit of a persistent type and the size of a spawned program's
boot type. Both find what a spawned cell stores by following its [checked
calls](../src/sys/compiler/validate.g).

G reports the first type error of a statement. C may go on in the same
statement and add more, some of which only follow from the first. A
program that either refuses the other refuses too, with four exceptions.
Three are refused by C only. C lets no `opt opt ref` leave the block that
binds it, wherever the reference points. C counts what the initializers of
all the prelude's printers read as stores of every program that prints. G
counts only the printers in use, until the program is frozen. C also applies
the limit of 31 storage namespaces to each program that another one starts.
The fourth is refused by G only: a single file that declares a chain of more
than 64 constants in order, each using the one before.
In a single file C also checks the prelude functions that nothing reaches. A
file that names a global `int` fails there.

The native compile stops at the first error and leaves some checks to the
check before it, such as a reference held while mapped memory is taken out of
the same value. That check is C's today. Before C's goes, every program must
pass the G front end before it is compiled.

The project comparison also checks Home,
the frontend driver and the full source tree. This test stops before
emission. A frozen closure alone can omit errors in unused declarations.
The [test driver](../tests/compiler/test.py) uses the existing C checker
and a private stream of checked functions. The [G compiler](../src/sys/compiler/)
generates ARM64 code for both runtime and app functions. The runtime's
three functions go through the [passes of N4](#n4-optimize-the-same-loops).
A program's functions go through [their own](#passes-over-a-programs-functions). The [program suite](../tests/compiler/program.py)
compares Hello, layout, data stack, arithmetic, atomic and persistence cases
against separate controls. It also runs Home, Sketch and system services.
Any unsupported operation fails the suite. It skips the programs named in
`SOURCE_ONLY`, which only build from source.
[`entry.py`](../tests/compiler/entry.py) runs all but `await_bench`.
The [flat linker](../src/sys/compiler/linker.g) consumes G sections and
pinned cell objects. Host LLD supplies the byte comparison.

The [installed driver](../src/sys/compiler/guest.g) reads frozen
applications and runtimes, including on the [editable Pi](running.md#edit-and-restart-the-pi-desktop-locally).
Source retains an independent C admission
check and has init [start the compiler](source-build.md#selecting-the-compiler) on each miss. The [Source suite](../tests/compiler/source.py)
boots a prepared parent and child without a compiler. The [replacement
test](running.md#replacing-the-installed-compiler) checks recovery from
another compiler, other support objects and an incompatible compiler,
with rollback and saved work. See the [initial comparison](measurements/native-installed.md),
[runtime loop results](measurements/native-loops.md) and
[measurements at the switch](measurements/native-default.md).

The [offline recovery test](running.md#offline-compiler-recovery) rebuilds
the G compiler, runtime code, bootstrap and an edited program from stored
inputs. It exercises both a Bedrock failure before the first cell and a
compiler failure. The Mac boots separate kernels. The Pi 5 restarts
Bedrock under one kernel with a RAM store. A separate
[independent recovery test](running.md#independent-foundation-recovery)
keeps both Bedrocks and their root inputs on disk across resets under
a fixed rescue kernel. N8.8 still needs the
[Bedrock port](bedrock_plan.md#track-c-the-core-in-g), the installed
system and physical D6 qualification including kernel recovery. See the
[run recipes](running.md#native-g-compiler),
[runtime measurements](measurements/native-runtime.md) and
[N6 and N7 results](measurements/native-qualification.md) for coverage,
remaining objects, code quality and the cost of a local build versus a
verified hit.

## First program

The three functions in `sys.runtime` exercise loops, control flow,
byte addressing, checked indexing and stores. They fit in one page,
have real callers and already have a replacement and rollback test.
The first artifact can go straight from a G byte buffer to a runtime
file without an assembler, object format or linker.

```mermaid
flowchart TD
    R["One frozen revision of sys.runtime"] --> C["Existing checker and runtime restrictions"]
    C -->|"checked functions, types and locations"| G["Experimental G compiler cell"]
    C -->|"same functions"| O["C emitter, Clang and LLD"]
    G -->|"SSA, then ARM64 instructions"| N["Pack three exports and code"]
    N -->|"candidate bytes"| H["Disposable test instance"]
    O -->|"control bytes"| H
    H -->|"same app source, two runtime selections"| E["Edited label reads 71"]
    H --> W["Witness still reads 103"]
```

In the [existing edit](../tests/source-runtime.py), a 31-byte copy
starting with an eight-byte length changes byte 8 from 103 to 71 when
the original byte is 103. Keep the length test before the load. The
short path must work with a zero-length input at a page boundary.
The edit proves we compiled the supplied body. A replacement of every
function named `memcpy` with a library copy would fail.

## What to take from Go

Use Go 1.26.1 as a reading baseline. Implement the passes in ordinary G.
Keep Go out of the build and the guest. Retain the [Go license and
notices](https://go.dev/LICENSE) with any translated source or rules.

| Read in Go | Implement in G |
|---|---|
| [SSA representation](https://go.dev/src/cmd/compile/internal/ssa/README) | Dense function-local IDs, explicit control flow and ordered memory effects. |
| [Pass ordering](https://go.dev/src/cmd/compile/internal/ssa/compile.go) and [generic rules](https://go.dev/src/cmd/compile/internal/ssa/_gen/generic.rules) | Simple typed rewrites, common subexpressions, range proofs and dead code removal. Start with switches and a test for each rule. |
| [ARM64 rules](https://go.dev/src/cmd/compile/internal/ssa/_gen/ARM64.rules) | Select target operations while values still have SSA uses. Fold addressing modes and constants before allocating registers. |
| [Register allocation](https://go.dev/src/cmd/compile/internal/ssa/regalloc.go) | Track next use, spill under pressure, reconcile locations on incoming edges. |

Garden supplies the language semantics, calling convention, stack
discipline, fault behavior, instruction encoder and binary layout.
Do not import Go's type system, goroutine stack checks, garbage
collector, object format or generated rewrite files.

## Where the architecture enters

```mermaid
flowchart LR
    A["Checked G"] -->|"typed operations and source sites"| B["Build and verify SSA"]
    B --> C["Optimize and verify"]
    C -->|"portable SSA"| D["ARM64 selection and ABI"]
    D -->|"machine operations and constraints"| E["Schedule, allocate and place edge copies"]
    E -->|"locations and frame slots"| F["ARM64 frame, encoding and fixups"]
    F -->|"code, data, symbols and references"| G["Pack runtime or link app"]
    C -.-> X["Future x86_64 selection and ABI"]
    X -.-> E
    E -.-> Y["Future x86_64 frame, encoding and fixups"]
    Y -.-> G
```

Build the shared parts under `sys.compiler`, with `sys.compiler.ssa`
and `sys.compiler.arm64` as the first implementation namespaces.
Use concrete calls. Add a second target dispatch when it has a caller.

- **Shared SSA** describes widths, signedness, addresses, alignment,
  checked operations, effects, logical arguments and results. A pointer
  and an integer remain distinct. Source locations survive rewrites.
  No physical register, instruction length, ARM condition or immediate
  encoding belongs here.
- **Target selection** owns argument and return locations, register
  classes, fixed operands, ties between operands, clobbers, legal
  immediates, addressing modes and flag lifetimes. Introduce each
  constraint with its first use. The allocator works with allowed
  locations and interference. It must tolerate a result overwriting
  one input and handle values live across calls.
- **Layout** names labels and records offsets in bytes. The target
  encodes instructions, computes branch displacements, resolves
  relocations and checks reach. Keep the four-byte instruction stride,
  PC convention, stack alignment and register save set local to ARM64.
  An x86_64 encoder can later choose instruction lengths and relax
  branches without changing the SSA builder.
- **Garden** owns the artifact contract. Target identity, ABI, feature
  set, compiler and runtime participate in build identity. Keep source
  identity independent. Today's ISA word names ARM capabilities.
  An x86_64 Garden would also need a distinct admission contract,
  startup, fault handling and runtime. Defer those decisions and any
  x86_64 build flag until there is a target to run.

For example, represent signed addition as a sum and an overflow
predicate. A branch to a fault consumes the predicate. ARM64 can use
`ADDS` and `B.VS`. A future x86_64 selector can use a tied destination
with `ADD` and `JO`. If the sum is unused, keep the fault. If a proof
eliminates the fault, the selector may use an ordinary add.

**Check the boundary at N5.** Dump verified SSA for the same scalar
function and the same logical input under the two ARM64 feature
profiles. Require byte-identical dumps before selection. Build and run
the SSA evaluator without importing the ARM64 namespace. Exercise
tied operands and a fixed result register in allocator tests. These
checks let us change the selector later without shipping a dummy target.

## Milestones

Each step leaves the C build runnable. Each acceptance test becomes a
regression test at the narrowest level that catches the failure. Keep
large differential runs out of the normal edit cycle.

### N0. Give the G compiler the actual runtime bodies

1. Build the experimental compiler as an ordinary G program with the
   current toolchain. Run it in a disposable instance without the
   trusted build channel, cache writer or any ability to install code.
2. In [run_runtime](../lang/run.c), factor the checked result immediately
   before `emit`. Use the same checks for signatures, reachability,
   statelessness, stack assignment and suspension as the C path.
3. For the test driver, write the reachable, instantiated functions
   in stable order. Include typed expressions and statements, local
   and parameter IDs, constant values, source sites and entry IDs.
   Have a test cell lend a bounded, length-checked input in read-only
   Memory to the compiler cell and collect bytes or a diagnostic in
   a separate reply. Never serialize C
   pointers, compiler structs or generated C. Keep this exchange private
   to the experiment and remove it when the G checker takes over.
4. Feed target constants from the same [ABI header](../cell/sys.h)
   and [build settings](../Makefile) as the control. Record the
   control artifact, timings and peak memory before the first rewrite.

**Pass when** the original and edited snapshots each yield the same
input digest on three fresh builds, the edit changes the body, and an
unrelated definition changes neither input. Reject a wrong signature,
global state, suspension, a truncated record, a bad ID and an unsupported
construct with a diagnostic and zero output bytes. The test driver must
observe zero writes to the installed build cache.

### N1. Lower all three functions to verified SSA

Use per-function arrays of blocks, values, operands, edges and source
sites with integer IDs. Reserve an invalid ID. Use iterative worklists
for graph walks and reuse the scratch space after each function.
Record high-water counts. Check every capacity before appending and
report the function and exhausted limit. Test the limit and one over.

Start with arguments, constants, comparisons, checked increments,
byte loads and stores, length, indexing, branches, returns and traps.
Represent a borrowed slice or view as base and length. Build blocks for
short-circuit expressions and early returns. Insert a phi for each
live binding with differing incoming definitions. Fill loop back
edges once the body is built and remove trivial phis.

For `memcpy`, the wrapper supplies the same count to both lengths.
A phi chooses the input associated with the predecessor edge.

```text
entry     i0 = 0, m0 = initial memory
          jump head
head      i = phi(entry i0, body next)
          m = phi(entry m0, body written)
          if i < n then read else done
read      check 0 <= i < src.len else trap
          b = load8(src, i, m)
          check 0 <= i < dst.len else trap
          jump body
body      written = store8(dst, i, b, m)
          next = checked increment i, trap on overflow
          jump head
done      return dst, m
```

This sketch abbreviates checks. Give each failure an explicit edge
before optimization. Loads depend on the current memory value. Stores
consume and produce memory. Order a load before a store that can
overwrite its input, even when both consume the same memory value.
Returns and faults retain the effects that precede them.

**Pass when** the verifier checks predecessor order and phi arity,
dominance including incoming edges, types, terminators, memory order
and failure edges. Corrupt each property in a test and require rejection.
Run a small test evaluator for this subset on both revisions against
the N3 corpus. Require identical results, touched bytes and traps to
the control. Test the first bad index separately with an invalid access
in an edited body. No speculative access may precede its check.

### N2. Emit an unoptimized ARM64 runtime

Select integer arithmetic, zero-extending byte loads, byte stores,
comparisons, branches, return and local trap. Schedule within blocks,
split critical edges for phi copies, break copy cycles with a scratch
location and allocate registers in deterministic order. Initially use
caller-saved registers for these leaves. Report excess pressure until
N5 adds spills. Reject any implicit helper call.

Follow [the three current wrappers](../lang/emit.c) and AAPCS64.
Use only general registers. The third argument in `x2` is the count.

| Export | First two arguments | Return |
|---|---|---|
| `memcmp` | `x0` and `x1` point to borrowed bytes | G result narrowed to C `int` in `w0` |
| `memcpy` | `x0` destination, `x1` source | Original `x0` |
| `memset` | `x0` destination, low byte of `w1` | Original `x0` |

Emit to a byte buffer. Resolve local labels after layout. Reject bad
alignment, unencodable operands and out-of-range branches. Pack
`SYS_RUNTIME_TAG` including NUL, little-endian ISA and the three
ordered name/address pairs. Each address is `SYS_RUNTIME_IPA` plus
its entry's byte offset in the code.
Hash the complete artifact. Only the instructions are mapped.

**Pass when** independent assembly fixtures agree on the bytes for
each instruction form and its immediate boundaries. Check forward
and backward branches, parallel-copy cycles and out-of-range failures.
Decode the whole result independently. Require three distinct,
four-byte-aligned entries within the emitted code, the current 67-byte
descriptor and at most 4,096 bytes of whole instructions. Reject a
page plus one instruction. No external references, writable data,
FP/SIMD use or direct branches outside the emitted code. Both
Mac and web ISA profiles must pass with their own descriptor.

### N3. Run the native page in Garden

Use a test-only variant of [the host pair build](running.md#link-on-the-host)
to bind the checked candidate addresses and digest into the caller's
entry object. Reuse the existing runtime validation and start path in
a disposable profile. The application is still built by the control.
A byte digest identifies the candidate and conveys no compiler grant.

**Pass all of the following** with the original and edited G bodies.

- Compare against the same G revision compiled via C. Cover lengths
  0 through 257 and 4,095, 4,096 and 4,097. Vary each alignment from
  0 through 15. Include equal inputs, first, middle and last differences
  in both directions, high-bit bytes, all 256 fill bytes and high bits
  set in the C fill argument. Use disjoint copy buffers. Check return
  values, untouched guards and source bytes. Add 10,000 seeded cases
  per export and print the seed and first difference on failure.
- Place buffers against inaccessible boundaries, including the
  zero-length case. Check preserved registers and SP with an assembly
  caller. Run [tests/runtime.c](../tests/runtime.c) with the candidate
  selected. Only the child writing the RX page faults. The parent
  verifies the page again and exits zero.
- Run the two-label edit described above. The witness keeps its
  incarnation and byte 103. The edited label reads 71 and returns
  to 103 on rollback. Reject malformed exports, wrong ISA and a
  digest mismatch before replacing the running label. Repeat an
  offline start from the pinned pair with the compiler disabled.

### N4. Optimize the same loops

Add one pass at a time. Verify the graph after each in tests. Compare
each prefix of the pipeline with N1 and rerun N3 with optimization on.

1. Fold constants with G's width and checked arithmetic. Simplify
   branches, eliminate unreachable blocks, propagate copies and trim
   dead values. Retain observable checks, including those with unused
   results. Bound rewrite iteration and diagnose a nonconverging pass.
2. Number equivalent expressions in dominance order. Merge reads only
   with the same address, memory input and proven access conditions.
   Keep unknown calls, shared-memory operations and atomics conservative.
3. Propagate edge facts and recognize counted loops. In the original
   copy, the wrapper establishes equal lengths. Zero initialization,
   the unit step and the true edge imply `0 <= i < n`. The increment
   fits because `n` fits a G integer. Discharge both checks and the
   increment guard. A loop over unrelated lengths needs a separate
   proof for the second access.
4. Select indexed loads and stores, fold immediate operands and reuse
   condition flags where legal. Inspect the resulting loop, including
   which checks were removed and why.

#### Passes over a program's functions

[`refine.g`](../src/sys/compiler/ssa/refine.g) rewrites each function that
comes from source, between two runs of the verifier.

```mermaid
flowchart LR
  lower[Lower source to SSA] --> v1[Verify]
  v1 --> small[Small copies and<br/>clears become operations]
  small --> walk[Walk the blocks with<br/>ranges and known conditions]
  walk --> cut[Cut branches, thread joins,<br/>drop unread frame stores]
  cut -->|changed, four rounds at most| walk
  cut --> write[Write out short loops<br/>with a constant count]
  write -->|changed, twice at most| walk
  write --> hoist[Hoist what a loop<br/>holds still, order blocks]
  hoist --> fold[Fold addresses<br/>into accesses]
  fold --> v2[Verify]
  v2 --> emit[Select, allocate, encode]
```

The walk visits blocks in dominance order and keeps, for each value, its
least and greatest possible number and whether a condition is known. A
check that the ranges decide disappears with its branch. An expression
already computed on the way is used again. A load is used again only
when its address is rooted in the frame, a global or constant data.
Two reads of mapped memory stay two reads, since another cell can write
between them. A load from the frame takes the value that was stored
there, if no call could have changed it. Only operations that cannot
fault move out of a loop.

[`unroll.g`](../src/sys/compiler/ssa/unroll.g) writes out a loop that
constants make run 16 times at most, if its turns compute no more than
256 values in all. The loop has no call and ends only at its head or in
a failed check. The walk then sees constant indices, so the bounds checks
of a fixed array go, and what one turn stores the next one reads from a
register. Loops around such a loop get one more turn of the same.

The AArch64 emitter shares loop rotation and byte-fill unrolling
between applications and the runtime. After copying the incoming
values, a backedge can repeat a simple header comparison and branch
directly to the body. For a single invariant byte store, the emitter
can group eight iterations when the index starts nonnegative, advances
by one and the bound matches the destination length. Where the walk
removed the bounds check, an index that starts above zero also needs a
limit that is never negative. The original loop handles the tail. A check
against a different length must still run.
The [application fixture](../tests/compiler/loops.g) exercises these
rules independently of the three [runtime benchmarks](measurements/native-loops.md).

**Pass when** all three stock loops have zero redundant per-byte bounds
and increment checks, zero spills and zero calls. Retain the loop exit
and mismatch branches. For unequal lengths, a shifted index, an
intervening write and overflow at the signed maximum, compare the first
fault and preceding effects with the control. Require zero differences
across 10,000 seeded small programs over the supported operations,
including dead results and untaken branches. Record code bytes and
cycles per byte at 16, 256 and 4,096 bytes before and after each pass.

### N5. Call functions and build the first app

Add non-leaf functions, stack arguments, aggregates, calls and spills
using the existing cell ABI. Compute liveness through loops. Prefer
free registers, then evict a value with distant next use. Reconcile
edge locations with parallel copies. Track fixed registers, clobbers
and callee saves. Allocate aligned frame slots and restore SP on every
return. Validate assignments with a test walk that tracks which value
each register and slot contains.

Emit the subset of relocatable AArch64 ELF required by a single real
caller. Link against existing entry and cell objects with LLD and
[cell.ld](../cell/cell.ld). Start with one G function called from C,
then a G entry that writes and exits. Supply C support routines as
separate objects while moving their semantics into G. Name every
remaining C dependency in the link report.

**Pass when** C calls G and G calls C with more arguments than fit in
registers, mixed-width values and a live result across another call.
Force spills and a loop with cyclic copies. Check stack alignment,
callee saves, result bytes and guards. Run a checked sum with a live and
a discarded result at both signed limits. Verify the correct diagnostic
and fault site. An out-of-range relocation must fail before publication.

### N6. Run G Hello and the language suite

Move these groups in order. For each group compare all applicable
[language fixtures](lang_plan.md#1-decisions-the-plan-rests-on) before
expanding the accepted subset. Count unsupported inputs separately.
Never run the C emitter silently for an unsupported function.

| Increment | Demonstration |
|---|---|
| Integer widths, division, conversions, constants, strings, printing, clock and ring operations | [G Hello](../src/tests/hello.g) prints its greeting, completes one million synchronous NOPs and 1,000 batches of 1,000, reports both clocks and exits zero. Check actual submission and doorbell counts against the control. |
| Layout, generics, records, variants, arrays, views and data stacks | Cross-call layout fixtures, growth, borrows, moves and stack exhaustion match the control. |
| Floating point and remaining builtins | Check boundary conversions, NaNs, infinities, signed zero and rounding. Preserve the existing ban on implicit multiply-add contraction. |
| Persistent roots, handle drops, coroutine frames, messages, channels, atomic operations and child starts | Match ownership, cleanup on each exit, suspension and resume, refusal behavior and grants. Run communication and persistence tests across a restart. |
| Program dependencies, assets, interface trailers and selected runtime | Build the complete reachable program set, then start Home and its services, open a client, exercise input and restart it. |

Preserve the [movement and concurrency invariants](concurrency.md).
Keep nondeterministic inputs, ring access and synchronization ordered.
Do not embed compiler-process addresses, handles or mutable graph
references in an executable. Distinguish runtime-page traps from the
ordinary app's diagnostic and fault path.

**Pass when** every accepted program in the pinned tree and language
suite builds with zero unsupported operations. All negative fixtures
retain their diagnostics and all runnable fixtures meet their recorded
expectations. Compare the first observable failure, output, persistent
state and grants. Normalize only declared variable fields such as
timings, addresses and incarnation IDs. Publish case counts and all
remaining linked objects. Generated C for app bodies must be zero.

The [restart tests](../tests/compiler/suite.py) qualify ordinary starts.
After `user_old` commits, `user_bad` must refuse the incompatible
schema and leave the old value intact. The [discard
test](../tests/compiler/discard.py) qualifies a [development
start](running.md#choose-a-run) against the [persistence
contract](lang.md#a-type-that-changed), with programs from both compilers
in either order. An exit without a commit leaves the original readable, a
commit retires the objects it replaces, and damage or owned fields still
end startup.

### What ordinary preparation can reuse

Both emitters consume the same checked executable reachability. Follow
[preparation and startup](system.md#preparing-and-starting-software).
Give the host build and Source [one definition of direct
requirements](lang_plan.md#where-to-compile) before either emitter runs.
A worker named in a reachable helper adds a static edge. An opener
supplied by a caller adds none. Moving or inlining either body leaves
the typed requirements unchanged.
For example, preparing Music Box for offline use must retain the encoder
even if the first song will be saved after the compiler has exited.

```mermaid
flowchart LR
    C[Check Music Box] -->|Reachable bodies| E[C or native emission]
    C -->|Direct encoder P or pinned B| D[Source build result]
    E -->|Executable bytes including interface| D
    D -->|Checked edges and bytes| S[Ordinary preparation]
    S -->|Retained selection including encoder| A[Admission]
    M[Music Box] -->|Encoder P and moved argument| A
    A -->|Child handle| W[Startup wait]
```

- [Source](../apps/source.c) checks the requested P and toolchain T
  after either path. It uses the checker's `named`, `binary` and
  `program_hash` to deduplicate direct requirements by kind and digest.
  [build_result](../cell/build_cache.h) carries the identity, version,
  executable length, SHA-256 B, Bedrock declaration and up to 64 edges.
  `BUILD_CODE` names a child P. `BUILD_CONTENT` pins exact bytes by B.
  `_build/lang check src tests.prog_spawn.main /dev/stdout` prints P and the
  boot hash followed by these direct references with diagnostic names.
- [Offline selection](system.md#booting-a-staged-system-offline) can
  retain the checked edges alongside each approved result. For each P
  follow the chosen child's own edges, deduplicate cycles and verify
  every content pin. Keep the entry source H separately. The
  [test walk](../tests/compiler/dependencies.py) checks the graph with
  supplied binaries. It does not persist a selection. A parent trailer
  alone cannot reconstruct this graph. Selected-runtime builds currently
  refuse dependencies and Bedrock declarations.
- The [flat image](../src/sys/compiler/linker.g) carries target and
  runtime information, namespace access, ordered asset digests and the
  same 140-byte [sys_program](../cell/sys.h) trailer as the C path.
  It includes P, the structural argument hash from `hash_boot_type`,
  the naming requirement, peer direction or value mode and default word.
  Check the bytes against B separately. A matching interface alone cannot
  identify which build the person selected.

For a development start by code identity, init [prepares declared
children](source-build.md#where-a8g-and-g2-meet) before launch.
The [native spawn helper](../lang/native/coro.c) issues one
`SYS_OP_CELL_SPAWN` and follows the ordinary startup wait on success.
For a bare identity it first asks Bedrock for the entry. An unselected
caller whose child is missing [waits for init to prepare it](source-build.md#where-a8g-and-g2-meet).
The helper copies the argument before that wait and moves its attachments
after it. It runs no compiler and never retries.

Keep `prog T` and `prog0` as copyable 32-byte identities. Today
[Bedrock](../bedrock/program.c) accepts a Program handle in
`sys_cell_spawn.binary`. The handle selects the exact entry. Leave
`key.code` zero and supply the argument hash in `key.boot`. A bare
child start still supplies both P and the argument hash.

For [`cap prog T` and `cap prog0`](lang_plan.md#starting-a-prepared-child),
the exporter emits a distinct checked spawn operation. The verifier
requires a handle and lowering preserves the borrow across a suspension
while evaluating the argument. Entry checks each Program grant against
`SYS_OBJ_PROGRAM` using its declared field position even when earlier
options are absent. Both backends use `hash_boot_type` and the same
names, bindings and argument transfers. The target survives refusal and
success. The argument moves once and the child gets its own hold.

The [mixed starts](../tests/compiler/catalog.py) cross C and native
callers and workers in all four combinations using ordinary identities.
They cover no argument, byte arrays, Channels, names, storage bindings,
refusal cleanup and two [OpenFile](../src/tests/compiler/open_file.g)
launches with separate grants. Sketch rejects the stale file revision
and accepts the current one. The [typed starts](../tests/compiler/linker.py)
use native callers and workers with borrowed Programs, including a
parameterless worker, a Channel received after suspension and two OpenFile
launches.
They check refusal, target reuse, cancellation and dropping the
last opener while a child runs.

### N7. Link flat binaries and qualify a guest build

Pass the G encoder's sections directly to the linker. Read only the
subset of relocatable ELF used by remaining pinned cell objects.
Inventory their sections, symbols and relocation kinds in N5–N6.
Reject every unsupported input. Remove the reader with the last
such object. Lay out reachable code and constants,
writable data, ordered assets, program trailer and zero-fill. Resolve
references after sizing. Handle out-of-range calls with a checked
sequence or reject them explicitly. Check entry, fault branch, flags,
ISA, runtime digest, shared prefix, RAM blocks and minimum pool against
[the binary contract](../cell/sys.h). Reproduce the separate
[standalone runtime checks](../tests/compiler/control.ld.S).

#### Keep placement separate from relocation

Keep one statically bound flat binary per program. Retain ordinary
calls and literal placement after the [sharing studies](shared-code.md#plan-after-n7).
Test [stable layout across edits](shared-code.md#reuse-between-revisions)
before relocation. Each build uses only its own inputs.
For example, moving a callee changes the displacement in
Sketch's direct call even if both function bodies are otherwise identical.

```mermaid
flowchart LR
    I[Checked concrete instance] -->|Job-local ID| F[Function body]
    F -->|Offset, size and instruction templates| L[Flat layout]
    F -->|Symbolic references| R[Resolve each site and target]
    L -->|Section placements| R
    R -->|Site PC, kind and target address| E[Encode relocation]
    E -->|Patch private copy| B[Validate flat image]
```

- The [exporter](../tests/compiler/export.c) maps body ID `i` to the
  definition and concrete graph instance at `entry[i-1]` and `graph[i-1]`.
  [G emission](../src/sys/compiler/program.g) uses the same ID for
  the checked function and its body symbol. `cell_main`, `g2`, `g3`
  and so on identify bodies only within this job. When a compiler-side
  census needs stable identities, report the namespace and instance code
  hash alongside each body in test output. Keep them out of the image.
- Keep the [unrelocated object](../src/sys/compiler/arm64/object.g)
  intact through layout. A single text section suffices. Preserve
  each body's offset and size, instruction templates, reference sites,
  targets and addends. A call names a symbol. Taking a function's
  address names a function ID. Literal and global addresses name
  offsets into different regions.
- In the [linker](../src/sys/compiler/linker.g), `mark` selects live
  sections and `layout` places them. Only the linker assumes that G
  bodies move together. `relocation` derives the site offset and target
  value from those placements. `fix` uses the resulting PC and target
  to encode a branch or address pair in the private output buffer.
  Validate templates, targets, alignment and range before publication.
  Retain the byte comparison with host LLD for all four reference kinds.

Compare experimental layouts against the qualified flat control. Check
all incoming and outgoing references against their intended targets.
Equal checked identities can still encode different stack slots. Only
identical final bytes can share backing. Keep each output independently
executable offline, with no new loader mode, provider table or ABI.

#### Smaller native functions

[Shared restores](measurements/native-epilogues.md) apply to app frames
larger than 16 bytes. Each return keeps its cleanup and result moves.
The first emits the restore and RET inline. Later returns branch to
its first restore instruction with the ordinary checked branch encoder.
Minimum frames, single exits, diagnostics and the runtime page keep
their previous sequences.

```mermaid
flowchart LR
    A[First exit] -->|Cleanup and result in x0 and x1| R[Restore saved registers, FP, LR and SP]
    B[Later exit] -->|Own cleanup and result in x0 and x1| J[Local B]
    J -->|Same frame| R
    R -->|RET| C[Caller]
```

[`std.wgpu`](../src/std/wgpu.g) shares padding and cursor advancement
after typed stores, strings and arrays. This [saves 11,056 bytes per
native desktop executable](measurements/native-wgpu.md) in Home and the
compositor. Defer general function merging.

#### Qualification

First compare the two layouts with the same native functions and
runtime inputs. Then exercise the [Source build protocol](source-build.md)
in an isolated test image with its own toolchain identity. The candidate
returns bytes to a test harness. Keep production admission and grants
unchanged. Require a separate review of the trusted integration before
selecting the new compiler for the installed system.

**Pass when** the entire N6 corpus links and runs without a guest
Clang, assembler, LLD or objcopy invocation. Validate each header
independently. Reject truncated, misaligned, overflowing and oversized
layouts without publishing a partial artifact. Repeat the
[Source runtime test](../tests/source-runtime.py), including collection
during build, rollback, cache hit and offline restart. Synchronize on
the actual build event when the worker log disappears. Preserve the
check against recursive memory helpers even if an inline initialization
no longer needs one.

Keep program hash P stable across target and runtime changes. Check
that the toolchain identity T changes with target or compiler, and the
[linked identity](source-build.md#selecting-a-runtime) binds the selected
runtime R. Require a miss on each relevant change, a hit with zero
compiler jobs on repetition and refusal of an incompatible artifact.
Run the Mac and web profiles, including the browser compiler test, and
record physical Pi results when available.

### N8. Rebuild in G

I edit the register allocator, build the compiler and try it on Home.
I can compare the generated code before choosing **Use this compiler**
on this installation. If the change breaks compilation I can return to
my working compiler offline, with the edit intact.

#### A native compiler seed

A build outside Garden starts from the [retained seed](source-build.md#the-retained-seed),
a pinned image with the native [`batch.main`](../tools/compiler/batch.g).
It owns the peer port and starts isolated jobs. Installed Garden starts
[`sys.compiler.guest.compile_job`](../src/sys/compiler/guest.g) directly
after [extracting it from Source](source-build.md#selecting-the-compiler).
These entries share the compiler and frozen input. Their boot arguments
differ. The installed worker alone cannot serve the batch port.

Next, build the installed worker from its own closure
before generating `sys.platform`. Keep the seed's
execution requirements separate from those target inputs.
Use the existing executable selection, cache and recovery mechanisms.
If a new foundation cannot run the installed compiler, use a retained compatible
[foundation](machines_plan.md#upgrading-a-foundation) to build across
the change. Exercise rollback before retiring the old inputs.

The seed and the images built from it [prepare source in G](source-build.md#preparing-source-in-g).
C runtime objects can remain while the compiler builds itself without
G-to-C translation.

#### Qualifying a compiler

Run the same rebuild experiment twice. At N8.0 the C checker supplies
the compiler's checked functions once. At N8.6 each native rebuild
starts from the same immutable G source and performs every check itself.

```mermaid
flowchart LR
    S["Frozen input per experiment"] --> A["Seed compiler"]
    S --> B["Native compiler 1"]
    S --> C["Native compiler 2"]
    A -->|builds| B
    B -->|rebuilds| C
    C -->|rebuilds| D["Native compiler 3"]
    C --> E{"Same executable bytes?"}
    D --> E
```

Pin the source closure, target features, options, layout, runtime and
ordered support objects. Run each stage in a fresh cell with a read-only
input and a reply Channel. Bypass executable reuse and record which
compiler actually ran. Compare the complete flat bytes of compilers 2
and 3, including the header and trailer. Keep the working compiler
and a compatible source reader available throughout. The candidate
has no cache writer, installation authority or access to the mutable
Source graph.

#### N8.0. Bootstrap the native backend

The [checked test driver](../src/tests/compiler/guest.g) runs as an
ordinary G program. Give the seed and
both rebuilds the same checked driver input, including the backend and
linker it reaches. Keep the C exporter outside the rebuild loop.

**Pass when** compilers 2 and 3 are byte-identical and all three native
compilers produce identical outputs or diagnostics for the stock and
edited runtime, Hello, Sketch, Home, representative services and N7's
malformed and over-limit inputs. Trace zero guest LLVM jobs during the
rebuilds. Record elapsed time, peak memory, executable size and every
prebuilt input. Account separately for Source and the C checker.

#### N8.1. Read and parse a frozen snapshot

Source supplies canonical definitions, their logical names and bound
references from one [immutable closure](source.md#sharing-source-by-hash).
Implement the reader, lexer and parser in G. Start with the three
`sys.runtime` functions and the existing byte-copy edit. Then add Hello,
a generic function and the remaining language fixtures. Exercise raw
source text as well as stored definitions so malformed edits reach the
parser. Use the C implementation as the comparison for each increment.

**Pass when** valid fixtures agree on syntax, source locations and
canonical round trips. Syntax errors agree on every diagnostic
and site. Reject truncated snapshots and inputs beyond the existing
size and nesting limits with a diagnostic and zero executable bytes.

#### N8.2. Resolve names and reproduce source identity

Resolve each reference against the supplied snapshot. Recompute
[text and source hashes](source.md#3-identity-text-code-and-source-hashes)
and check the supplied bindings as [the graph reader](../lang/graph.c)
does. Keep nominal declaration identity distinct from structural types.

**Pass when** bindings and hashes match the control across the pinned
tree, cycles, aliases and two revisions of the same name. Reject a
missing reference or a well-formed definition bound to the wrong
revision. A comment edit changes the referenced source identity.
Carry that case into N8.3 to check its effect on `sourceof`.

#### N8.3. Check types, specialize and derive requirements

Check the chosen root and its reachable definitions. Instantiate generic
functions and compare concrete instances by their bindings and code
hashes, allowing traversal IDs to differ. Derive direct requirements
before emission. Use [program_requirements](../lang/check.c) as the
reference for both the host and Source. Have the [native test
probe](../tests/compiler/export.c) use it too, so deduplication occurs
before the test driver sees the rows.

**Pass when** the G checker agrees on accepted programs, type errors and
sites, concrete instances, program hashes, structural boot hashes,
persistent schema identities and ordered assets. A comment on a bound
declaration changes a `sourceof` consumer's code hash while an ordinary
`prog` reference stays stable. A child named inside a reachable helper
adds one direct requirement. A received Program adds none. Deduplicate
by kind and digest, preserving the distinction between code P and
pinned content B even when their bytes coincide.

For [editor inspection](lang_plan.md#reading-checked-constants-as-data),
reuse the successful [frontend check](../src/sys/compiler/unit.g) before
reporting or lowering. Project folded values and resolved types with
ranges into the original bytes. Keep the ordinary diagnostics for cycles,
overflow and bad references. Test forward references, signed limits and
multiline sites against the compiler. The [placement comparison](measurements/checked-scalars.md)
is complete. Add no second expression walk or stack allowance for Home.

[`check_unit`](../src/sys/compiler/unit.g) does this when it is given a
list to fill. It checks each constant of the first file as a named root,
so one that fails leaves the others their values. The rest of the file
has to parse, but a mistake inside a function hides no constant, unless
the function binds more names than the compiler allows. It sees the one file. A constant that uses another namespace or
a unit of the prelude is refused with that name.
[`sys.compiler.constants`](../src/sys/compiler/constants.g) runs one such
check in a program that ends with it.

#### N8.4. Place values and check ownership and suspension

Move storage lifetime, borrow and move checks, cleanup and coroutine
analysis into G. [A value's data stack](stacks.md#5-which-stack-a-value-takes)
is taken when the program runs. Test compilation from source as well as
exported input so a shared C pass cannot hide a disagreement.
For [ordinary arguments and results](lang_plan.md#passing-and-returning-values),
check the interaction of [lending](../src/sys/compiler/lending.g) with
`copy_arguments` and `copy_parameters` in [SSA construction](../src/sys/compiler/ssa/source.g).
The caller makes one private snapshot for both an alias at the call and a
writable view in the body. `copy_parameters` runs only for tasks, the program
and functions that initializers call. Check the emitted copies as well as the
answers in [borrowed](../lang/test/build_borrowed_args.g) and
[written arguments](../lang/test/build_written_args.g). An inlined call has no
stack for its result: its value lies where the body named it. An argument, a
view parameter of another inlined call, a task's argument, printed text, a loop,
a record's slice field and a part of a tuple can be such a value, a slice of
one or a choice of several (`lending.places`). It is copied as soon as it is
evaluated (`settle_value`), before a view or a later operand can change the
original or take the stack it lies on. The values of the body's returns join its
last expression's first, all in one form (`join_form`), so one copy covers every
path. A record of a fixed size is copied when a slice of it is passed or its
text printed. What an inlined call's parameter borrows keeps its stack until the
statement that reads the call's result ends. Discovery notes a node's stack and
the use of its value once. `conflicts` refuses a program where a second note
would replace either. [Inlined views](../lang/test/build_inlined_views.g),
[values](../tests/compiler/inlined_values.g) and
[kept values](../tests/compiler/kept_values.g) check each, and
[random programs](../tests/compiler/values.py) mix them. Include a
later operand that writes, a suspending helper, inlined blocks, generic
instances, a moved handle and a function also used as a task entry.
Include the [last checks](../lang/program.c) of a program. Feed the
existing SSA builder
from G first for `sys.runtime`. Repeat the edited runtime and rollback
test before extending the path to applications.

**Pass when** both checkers agree on refusals, diagnostic sites,
stack limits and suspension points. Compare observable transfers,
cleanup, persistence and restart behavior against N6. Run the
[typed starts](../tests/start/typed.g) and
[explicit preparation](../tests/compiler/preparation.py). Cover a suspended argument,
refusal, cancellation, an abandoned reply and a delayed worker start
after collection. The target stays borrowed and each argument moves once.

#### N8.5. Compile the full corpus from G source

Pass checked functions and their concrete instance identities directly
to SSA construction in G. Reuse scratch storage between functions.
Keep `N0G2` private to differential tests during migration. Track peak
usage for the compiler and the largest applications, including Home
drawings. Avoid adding snapshot or syntax data to the bounded stream.
Delete the exchange and exporter with their last callers.

**Pass when** the candidate builds every positive case in the pinned
N6/N7 corpus from source with zero C checker, exporter, emitter or LLVM
invocations and zero unsupported operations. Preserve negative diagnostics,
run the recorded scenarios and report check-only, linked and executed
counts separately. Repeat Mac and web qualification. Preserve the
[flat link](#keep-placement-separate-from-relocation), unmodified
instruction templates, symbolic references and checked requirements.
Inventory the remaining C and assembly support objects separately.

#### N8.6. Rebuild the compiler from source

Exercise both native entries with the
[rebuild and replacement cases](measurements/compiler-replacement.md).
Repeat the N8.0 experiment from each frozen source closure. Include the reader,
checker and all analyses in every rebuild. Change one compiler function
and repeat with a test that observes the change, for example a different
instruction sequence for a constant with the same computed value.

**Pass when** for each revision compilers 2 and 3 have identical complete
executable bytes. Check the batch and installed entries against their
own previous builds. Each stage passes the same language and execution
suite with matching diagnostics. Verify the expected change in generated
code and restore the original inputs to reproduce the original bytes.
Publish build traces, stage sizes, times and memory peaks.

#### N8.7. Qualify the installed development compiler

The [development default switched](measurements/native-default.md).
Keep preparation, verification, cache lookup and installation outside
the compiler. Preserve the toolchain identity of the selected compiler
and support inputs. Exercise a miss on change and zero jobs on a
verified repeat. Apply the [same checks](#measurements-and-decision-to-switch)
when replacing the seed. Track [image assembly](#building-the-image-in-garden)
separately.

**Pass when** an installed development Garden can edit, build, run,
restart and roll back offline. Recover from a broken candidate compiler
using the previous compiler and source reader. Rebuild the edited program
and reopen saved work under the [stored-data contract](store.md).
Keep an appliance able to start its prepared selection without a compiler.

#### N8.8. Prove foundation recovery

Coordinate [Bedrock's G work](bedrock_plan.md#track-c-the-core-in-g)
with [D6](lang_plan.md#what-d5-and-d6-must-prove). On physical hardware
without a host or remote builder, rebuild the compiler, runtime, Bedrock
and installed system from source. Account for every prebuilt object.
Boot the trial, edit and run a program, then try a revision in which
neither the candidate compiler nor Bedrock works. Exercise the
[foundation recovery path](machines_plan.md#upgrading-a-foundation)
even when the candidate cannot start a cell.

**Pass when** the device restores the working foundation, reads the
sources, rebuilds locally and verifies the user's saved work. Account
for remaining host and kernel build dependencies separately.

## Measurements and decision to switch

Record the control at N0. Compare the runtime at N4, app builds at
N6 and the complete guest path at N7. At N8.0 establish a bootstrap
baseline. Repeat at N8.6 and N8.7 including snapshot loading, parsing,
resolution, checking and specialization. Report peak memory for the
whole build alongside the compiler child's own peak. Historical
[worker sizes](measurements/guest-compiler-size.md) and [browser
timings](measurements/web-compiler-wait.md) identify costs to measure.
They are from different builds and cannot establish a speedup here.

- Pin commit, graph hash, toolchain, host, kernel, page sizes, nesting,
  CPUs, memory and target features. Use the same machine and inputs
  within a pair. Alternate control and candidate. Use one warm-up and
  at least ten measured pairs per workload. Publish raw sample counts,
  median and range. Repeat a disputed result on an idle machine.
- Time the runtime build separately. For Hello and Home, measure a
  cold executable-cache miss separately from an authenticated hit.
  Time from request to verified
  bytes. Break out check, lowering, optimization, allocation, encoding,
  link and admission. Include any transport and startup in the total.
  Record peak resident memory, scratch peaks, output bytes, compiler
  payload and total image size. Include support code wherever it moved.
- Measure execution separately. Check the runtime loops, Hello sync
  and batch costs, and time from starting a prebuilt Home to the first
  usable frame. Report binary size and committed memory alongside time.
  Keep [the usual Hello procedure](measurements/README.md) for changes
  to the substrate. Run windowed tests with `background=1`.

**Proposed switch criteria.** Require zero semantic or reproducibility
failures, no new grants, no raised memory, binary or deadline limits,
and a smaller installed compiler payload. Target at least a 2× reduction
in median cold Home build time, no slower median cold Hello build,
and at most 10% regression on each execution workload versus its
paired control. These are proposed budgets. Record actual results
and review any budget change explicitly before switching the default.
If a criterion fails, keep the working compiler selected and isolate
the responsible pass or dependency.

**The execution budget is not met** for [Garden's own programs](measurements/native-optimizer.md).
Protecting packets takes 1.6 times as long as through C, a signature 1.5
times and opening a project with 500 saves 1.2 times. Put small functions in
their callers and keep small records in registers next. Packets and
signatures take longer than their instruction counts explain, so find out
what the CPU waits for there.
