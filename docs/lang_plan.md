# Implementing G

[A9](#a9-developing-garden-in-garden) covers the path to building the
whole system in G. The [G specification](lang.md) defines shipped behavior and the
[G primer](lang-primer.md) covers building and running an app.
The [syntax comparisons](historical/lang_research.md) record the original token counts.

## 1) Decisions the plan rests on

Settled here unless marked as open.

- **The host and Source share the C front end.** The Mac tool uses the host's libc.
  The Makefile builds `_build/lang` with `-Wall -Wextra -Werror`, no
  third-party code, one arena per compile released at exit, and trapping UBSan.
  The internal native unit tests also run with ASan. It is Tier B (AGENTS.md 2.6): plain code with
  bounded recursion. The source cell links the G compiler front end and
  graph library with the freestanding shim in `lang/cell/` for admission.
  For development builds it runs the [native G compiler](native_compiler_plan.md)
  in a separate cell. The repository build and the SDK use `lang mains src`
  to discover each namespace’s `main` function. [Source plan, G1 and G2](source_plan.md#where-they-meet)
- **Compile G programs in Garden.** The [image build](running.md#g-programs)
  uses the same G compiler. The host emits C11 only for
  [what the native plan lists](native_compiler_plan.md#3-keep-image-programs-native).
  Keep checked arithmetic, explicit wrapping, bounds checks and
  initialized values on both paths while those remain.
- **Every number stays in `cell/sys.h`.** The emitted C includes it. The
  compiler holds the `sys` surface (op name to signature) and parses no
  header.
- **One build mode.** Every check is on. A release mode with checks off
  comes with a measurement that says it is worth having.
- **Tests are programs.** Each `lang/test/<name>.g` fixture records its
  expectations in comments. `-- expect: ok` means the checker succeeds
  without diagnostics. A `-- expect: <diagnostic line>` records an expected
  error. On the Mac, `gmake _build/lang.ok` runs `lang/test.sh` to check
  diagnostics and formatting and compile the emitted C with the cell flags.
  `gmake _build/lang-link.ok` links the resulting objects with the cell
  runtime. A `-- run: <line>` records expected guest output. Checking that
  output requires a separate Garden boot. [Build and run guide](running.md#tests-by-subsystem)

## 2) The compiler

The host compiler follows this path. The image's programs stop at the last
checks here, and the [native compiler](source-build.md) makes their binaries.
A check, a review, an asset lookup and a source share stop there too, so the
C emitter's limits cannot refuse them.

```mermaid
flowchart LR
  T["text, .g files"] --> L["lex"] --> P["parse#59; nodes in one arena, indices not pointers"]
  P --> F["fmt#59; the canonical rendering"]
  P --> N["names#59; order-independent, content hashes"]
  N --> C["check#59; types, binding, narrowing, exhaustiveness, discard, no recursion"]
  C --> S["stacks and roots#59; lifetimes, root inference, flatness"]
  S --> CO["coroutines#59; suspension inference"]
  CO --> V["last checks#59; the entry, what crosses cells, layouts, persistent roots, blobs"]
  V --> E["C emitter#59; state machines, the sys surface, the scheduler"]
  E --> CL["clang and lld, the cell flags"] --> B["name.bin"]
```

The compiler indexes nodes in a shared arena. Each pass consumes the
previous pass's result. A whole-program build must emit identical C for
identical input. The [host driver](../lang/main.c) and the
[source cell](../apps/source.c) share the front end.

| Step cited in code | Implementation and contract |
|---|---|
| A1–A4 | Lexer, parser, canonical renderer, type checker, lifetimes and C emitter. [Syntax](lang.md#2-syntax) · [Compiler checks](lang.md#5-what-the-compiler-proves-and-says) |
| B1, A5 | Per-cell data stacks and growable values. [Runtime layout and grants](stacks.md) |
| A6, A6b | Coroutine frames, task handles, and local channels. [Coroutines](lang.md#coroutines) |
| A6c–A6e | Boot endpoints, flat messages, checked decoding, named construction and buffered printing. [Definitions](lang.md#definitions) · [Messages](lang.md#messages-are-flat) |
| B2, A7 | Mailbox channels, capability transfer and same-binary workers. [Bedrock protocol](mailbox.md) · [Cells](lang.md#cells) |
| A8a–A8c | Fixed and growable persistent roots, stored schemas and conversion. [Persistent roots](lang.md#persistent-roots) · [Schema changes](lang.md#a-type-that-changed) |
| A8e–A8g | Starter-bound reads, owned object fields, named workers and program spawn. [Bound roots](lang.md#persistent-roots) · [Owned fields](lang.md#owned-object-fields) · [Spawn](mailbox.md#6-cell_fork-and-the-cell-object) |
| A10 | Source operations live in the [source graph](source.md#6-the-operations). |
| A11, A12–A12c | Array types and slices in memory, in roots and across cells. [Types](lang.md#types) · [Slices](lang.md#slices) |

## 3) Remaining work

### Native waits and resource lifetime

**A6/A6b.** Follow the [cell plan](cells_plan.md#capacity-inside-one-cell)
for iterative cleanup, stable records and resource-specific waits. Keep
the existing Channel and task types, [selection rules](lang.md#channels)
and ordinary failure model. A service budgets for incoming work before
accepting it. No new fallible spawn or Channel constructors are needed.

### Data stacks for live values

Keep machine stack sizing separate from data stack ownership.
A direct call uses the current coroutine. Keep ordinary calls across
suspension in native G. [Retire the C expansion](native_compiler_plan.md#4-account-for-coroutine-memory)
with the backend. Do not design another coroutine representation for C.

Each independent owner [takes a stack when its storage is
made](stacks.md#5-which-stack-a-value-takes) and gives it back when its
statement, condition or scope ends, also when another part of the
function waits later. Check [all exits](../src/tests/live_lifetimes.g)
and [values held across a wait](../src/tests/held_stacks.g).

### Passing and returning values

**A5/A6b and N8.4 target.** Adding a forwarding function should cost
no payload copy. Preserve [G value semantics](lang.md#binding-and-references).
An ordinary value behaves as if independently copied. References still
alias and owned handles still move once. Use the same callee however
the caller supplies the bytes. Avoid new source annotations, runtime
ownership flags, reference counts and copy-on-write checks.

Both compilers [read stable arguments in place](measurements/borrowed-arguments.md).
Where a parameter needs a private value, the caller alone
[supplies it](measurements/one-argument-copy.md), once. That covers an alias
at the call and a write in the body. In this call both arguments name the
same buffer.

```mermaid
flowchart LR
    A["xs holds 7"] -->|"capture old"| B["Private snapshot holds 7"]
    B -->|"then write through dst"| C["Write 99 to xs"]
    C --> D["Read old and save 7"]
    D --> E["Write 42 to old"]
    E --> F["Return 7 · xs still holds 99"]
```

An ordinary call decides **once** how to supply each parameter,
[in C](../lang/roots.c) (`arg_copied`) and [in G](../src/sys/compiler/lending.g).
Keep the [capture point](lang.md#the-order-of-evaluation). Evaluate
operands left to right. A variable-size operand may still name a place
that a later operand changes. Take any required snapshot of that place
after the last operand runs and before the body starts.

| What the call needs | Where the bytes come from |
|---|---|
| Stable read throughout the call | Lend the existing address and keep its owner alive. |
| Private value produced here | Construct once in suitable argument storage. |
| Independence still needed or proof missing | Make a private copy of the live contents at capture. |

A task's function, the program and a function that an initializer calls
have no caller whose stacks outlive them or who can hold the copy. They
copy every variable-size parameter at entry, and a direct caller then
copies nothing. Giving a local's stack away at its last use would save nothing in
[today's programs](measurements/one-argument-copy.md#what-is-left). Their
copies protect against another argument that may write, and a value that is
dead after the call can still be written during it.

An incoming address can be borrowed. A forwarding function may pass
that loan along for stable reads, but cannot give away its backing.
The last use of a name alone cannot establish exclusive ownership.
Check surviving roots, writable views, other arguments, blocks, globals,
suspension and destinations such as `x = f x`. Never transfer a field's
enclosing stack just because the field is dead.

Keep the stack claimed throughout. A caller can remain
responsible for releasing its scratch storage. If ownership outlives
the caller's use, transfer that responsibility exactly once. Preserve
the cleanup of handles inside the value independently. Reuse the
existing copy operation when a value needs new backing or a new layout.

**Results.** In native G a fresh result
[reaches its consumer on one stack](measurements/native-results.md).
A return, each arm of a choice and a `let` leave the value where it lies.
[One free stack](../tests/compiler/one_stack.g) is enough for a loop over
several helpers. An assignment copies, since a `ref` to the variable must
see the new value. Three copies are left to remove. `if let`, `match` and
`try` copy the payload out of a returned option, a block copies the
variable it ends with, and a constructor copies a result into its field
or option. Preserve old borrows, self-assignment, option
tags and each tuple field.
An `await` already [takes over a same-cell task's
result](stacks.md#5-which-stack-a-value-takes). Keep spawn and cross-cell
transfer rules unchanged during the ordinary-call work.

Delete redundant copies, claims, moves between temporary
homes and matching cleanup as each case lands. Require the read-only
chain to stay copy-free and the alias example to need one snapshot.
Count bytes copied, peak live slots, binary size and time in both
compilers. Treat [Channel packing](file_system_plan.md#waiting-for-a-file-to-change)
as a separate cost.

### Zero initialization

Start with the [scene globals](scene.md#node-payloads) in ordinary G.
Consider a compiler change only if redundant writes persist elsewhere.
Omit a write only when the storage is still known zero at that point
and evaluating the initializer has no effects and cannot trap. An earlier
initializer may already have written the global. Preserve resets on
reuse. Check generated C and native code, the linked result and pages
touched at startup before generalizing.

### Stored syntax

Preserve canonical stored spellings when editable G changes.
A reader must reproduce stored bytes and bindings. Accepting an old
spelling in the parser alone can still change a definition's identity
when rendered. Test a common ancestor as well as both heads. A bridge
revision works only if the trees needed for merge remain readable.
Use a compatible reader and explicit conversion where necessary.
Keep the originals. Changing enum tags can also change persistent data.

### Channel boundaries

For [B2](cells_plan.md#independent-readers) and G4, pass typed ends
in ordinary G arguments. Keep [native adapters](../src/std/mailbox.g)
where a device or a foreign peer dictates the wire format. As each
caller moves, delete obsolete builtins, lowering, tests and docs together.

For each remaining operation record its caller and what ordinary
Channels cannot express. A pending submission can outlive the call.
A nonblocking `select` that declines leaves no pending value. Preserve
ownership, error reporting, batching and backpressure when comparing.

### Completion dispatch

Use the [native dispatch](../lang/native/coro.c) as the control. A
Channel completion can name a handle or sequence. Find its owner among the
relevant registrations, including accepted sends and deliveries still
owed after withdrawal. Validate the full identity before reusing a slot.
Finding aliases remains a [separate question](cells_plan.md#independent-readers).
Compare an early and a late target with many unrelated records. Count
lookup work, bytes per cell and doorbells. Exercise batching, close,
moves and stale events after reuse. Keep the Bedrock interface unchanged.

### A9 Developing Garden in Garden

Implement Garden in ordinary G wherever possible. Keep the native substrate
small enough to understand completely. Each program should depend only
on the implementation it uses. Share code when the saving is measurable
and sharing is invisible to the program.

For [D0](system.md#d0-one-change-through-garden-alone), let a small
program in a large project fit on a small machine. Move the working
limit from all the tokens in the project to the source needed to
[prepare the requested programs](source-build.md#load-namespaces-on-demand).
Keep full checks available for the language and repository suites.

I want to change how my window manager arranges windows. I edit its
source in Garden, build it and replace it while two clients keep running.
I can [extend the scene protocol](m4.md#outline-and-state-changes) in G
and keep using a client built before the extension. Neither edit should
require a new SDK or invalidate the build of an unrelated filesystem.
The same freedom should extend
to building my own filesystem, database, network protocol or editor.

#### Move the behavior to its owner

- First ask what can disappear. [G4](source_plan.md#g4-the-root-function-in-the-language)
  replaces the C starter's special cases with ordinary composition.
  Keep policy in the program that chooses it. For example, try enforcing
  vault quotas in G against the proposed merge before publication.
  Check refusal, retry after a budget increase and all-or-nothing visibility.
- Put reusable protocols and algorithms in `std`. Compile what each entry
  reaches from its pinned source. Remove redundant C definitions, generated
  glue, builtins and tests for superseded paths with their last callers.
  Preserve the actual Bedrock ABI in [sys.h](../cell/sys.h).
- For each remaining native operation, exhibit the smallest real program
  G cannot express. Compare changing the algorithm, a checked primitive
  and a language change. Entry, context switches, faults, memory ordering
  and exact layout each need their own evidence. Keep the existing
  [raw forms](lang.md#raw-code) at `E031`. Leave the choice of how to
  express machine operations open. Measure changes to the runtime
  with Hello and the affected workload.

#### Reading checked constants as data

**A9 decision.** Let an editor show what a constant means using the
same frontend that checks the program. Use ordinary G functions to
compute values and [typed arguments](system.md#what-a-program-needs)
to deliver them. In the [frontend comparison](measurements/checked-scalars.md)
the smaller reader saved code but introduced a second expression walk.
A shared checker saved memory with two callers but added a round trip.
Keep checking with the editor that already needs it. The editor starts
the check as a [program for each text](measurements/constant-check.md)
that ends with its answer and serves nobody else. A fault or a long
check then costs neither the draft nor the window. Compare it again in
a cell of the editor's binary once it [holds fewer data stacks](measurements/constant-check.md#the-same-check-beside-a-window).

- With the [first control](source_plan.md#editing-a-constant-in-one-file),
  expose only the checked facts it uses. Keep the resolved type, folded
  value, declaration and initializer ranges and literal form tied to
  the exact input. Start with `int` and `u32`. A printed type name or
  matching byte size cannot establish agreement.
- Inspect a selected definition and its dependencies without generating
  or running code. Report a located diagnostic if checking fails, beside
  the constant that failed. Others keep their values, so a control still
  works while a person is in the middle of an edit. For a
  preview of a whole document, bound the work and check every declaration,
  even an unused one, before returning a usable result. Unrelated
  broken work can still be saved and reviewed.
- Keep compiler tables private. Avoid a general `std.constants` reader,
  reflection, a checker service or an extra language subset. The
  [record trial](measurements/typed-palette.md) showed a dynamic entry
  can accept two swapped `u32` fields. Construct records using the shared G type.
  Applications still validate their own values.

#### Development milestones

Start with the [experience of developing Garden in Garden](system.md#developing-garden-in-garden).
Each demonstration should leave the current system usable.

| Step | Acceptance |
|---|---|
| D0 | [One change through Garden alone](system.md#d0-one-change-through-garden-alone). Give an agent a project branch and bounded compute. Fix, test and submit a real G change using only `garden` on the client. |
| D1 | [Run an edited draft](source_plan.md#run-a-draft-locally) inside Garden with the Mac agent disabled. |
| D2 | Debug and restart a [desktop inside a window](scene.md#a-desktop-in-a-window) from the surrounding desktop. |
| D3 | [Replace Home](scene.md#who-manages-windows) while the same two clients keep running. |
| D4 | Complete the [G4 desktop update and return](source_plan.md#g4-the-root-function-in-the-language) inside the installed Garden. |
| D5 | Do D1–D4 on physical hardware. In parallel, [switch single-purpose roots](machines_plan.md#single-purpose-hardware) on the same installation without requiring a resident compiler. |
| D6 | Rebuild the compiler and Bedrock locally, then recover without either candidate working. |

#### What D5 and D6 must prove

1. **Local development.** On physical hardware, edit, build, try and
   boot a system revision without another machine. Start with the
   [installed root](system.md#booting-a-staged-system-offline) and the
   existing Linux image and guest toolchain. Extend this to rebuilding
   the toolchain, runtime and Bedrock on the device.
2. **Compiler written in G.** Run an experimental compiler on an immutable
   source snapshot beside the working compiler. Compare diagnostics and
   output without giving it the trusted cache writer. Keep the previous
   compiler and a compatible source reader available for repairs.
   Use the [retained native compiler](native_compiler_plan.md#a-native-compiler-seed)
   to build its successor once for a trial. For a release, have the
   result rebuild itself twice from identical inputs. Compare complete
   binaries, diagnostics and guest behavior across the language suite.
   [Build the image in Garden](native_compiler_plan.md#building-the-image-in-garden)
   with a minimal VM on an external host. On hardware use the working
   Garden directly. Retire the G-to-C backend with its last fixture and
   comparison users. Builds outside Garden already
   [prepare source in G](source-build.md#preparing-source-in-g).
3. **System written in G.** Replace the remaining native implementations,
   including the [Bedrock core and shell](bedrock_plan.md#track-c-the-core-in-g).
   Establish the execution environment and failure behavior for each
   target. Compare against the existing models and measurements before
   retiring each implementation. The end goal includes the code that
   boots and builds Garden.

```mermaid
flowchart LR
  A["Working Garden"] -->|edit system source| B["Local build"]
  B -->|candidate revision| C["Isolated trial"]
  C -->|explicit approval| S["Choose next boot"]
  S -->|restart| D["Boot candidate locally"]
  C -->|failure| A
  D -->|failed boot| A
  D -->|confirmed| E["New working Garden"]
```

Running a compiler grants no authority to [publish trusted builds](source-build.md#verified-installations).
Keep the approved selection and cache authority with the installation.
Prove [foundation recovery](machines_plan.md#upgrading-a-foundation)
even if the candidate cannot start a cell.

#### Where to compile

An installed map can boot and run offline without a compiler. A
development machine must retain a working local compiler for repairs.
First measure loading a verified toolkit on demand from the existing
store. Keep its approved identity and grants with the foundation.
Share identical bytes across versions. Compare boot reads, memory,
retained bytes and cold build cost against the bundled toolkit.

**One set of direct requirements.** Have Source and the host build use
the same checked reachability before C or native emission. For each
entry deduplicate `prog` targets by P and `binary` content by B.
Pass those typed requirements to [preparation](system.md#retaining-a-selection).
Keep the direct indexes in the selection. The linker can inline, reorder
or share routines without changing these requirements. Test a worker
named inside a helper and a dynamic opener supplied by the caller.
Only the former creates a static program edge.

Keep the native linker's flat output. Preserve function boundaries,
checked instance identities and symbolic references through layout.
Resolve calls, address references and literals before publishing the
image. Leave [physical sharing](#share-physical-pages-where-it-pays)
to a separate experiment.

**Measure local compilation first.** Compare
the native G backend with loading and verifying a local build and with
fetching and verifying a shared one. Measure time to first use, peak
memory, stored and transferred bytes for a small edit, a desktop and
an appliance on the target hardware. Include cold and warm runs.
If rebuilding locally wins, skip shared cache lookup. Keep exact
[deployment and rollback choices](sharing_plan.md#reusing-a-build-from-another-machine)
regardless of how quickly the compiler runs.

**Optional preparation ahead of use.** A G program on Studio can watch selected
refs for RPi5-a and use [ordinary preparation](source_plan.md#preparing-the-selected-function)
after commit. An [on-demand request](spaces.md#follow-one-build) yields
the same [portable result](sharing_plan.md#reusing-a-build-from-another-machine).
Keep scheduling in the program. Bound CPU and storage, allow cancellation
and serve interactive requests first. Warming a cache grants no
permission to publish, install or run anything.

The [known-graph replay](measurements/background-compilation.md) found
974 eligible entries. Preparing deployed and previously used roots with
their static dependencies left five of 25 jobs on the launch path.
Preparing every entry saved those five at the cost of 2,007 additional
unused builds. Keep the source association for the selected revision
even on a code hit. A comment can change code through `sourceof`.
Measure contention and actual reuse on paired machines before enabling
automatic preparation.

#### Starting a prepared child

The checker and C backend support [typed program capabilities](system.md#program-capabilities-in-g).
The [guest test](../tests/start/typed.g) borrows a received entry,
moves fresh grants and checks cancellation and repeated starts.
Use the same checked argument type, structural hash and single handle
slot in the native backend.

Prove a common preparation service can return a typed reply without
knowing application declarations. Check the requested declaration at
preparation and the executable's structural interface at admission.
Run C and native backend callers against each other's workers. Cover
`prog0`, a moved Channel and [OpenFile](../src/std/open_file.g).
Keep the service boundary open until the experiment works end to end.

Extend the single admission used by prepared starts to bare identities. Evaluate the argument once, pack
and submit without a resolution wait. An absent P gives `None` and drops
the moved argument once. Retain the wait for child startup. Delete the
[generated resolution call](../lang/cco.c), `g_resolve_program`,
`G_WAIT_PROGRAM` and the [reply scan](../lang/crtbedrock/events.c)
with the [last implicit lookup](source_plan.md#retiring-the-executable-catalog).

Test literal and received values, self references and two programs
starting each other with a decreasing count. Replace the [build cache
test's](../tests/build-cache.py) timing assumption about compilation
during spawn with independent checks for progress during explicit
preparation and single evaluation of a variable-sized argument.

#### Share physical pages where it pays

Keep the [fixed runtime page](../cell/runtime/runtime.ld.S) small. Moving
code into `std` need not put it in every cell. Preserve the selected
[runtime and executable identities](source-build.md#where-a8g-and-g2-meet)
when different revisions run together.

Keep flat executables and reuse their immutable pages across starts.
The [N7 studies](shared-code.md#plan-after-n7) favor ordinary blob
constants for generated tables and [smaller functions](native_compiler_plan.md#smaller-native-functions).
Namespaces organize source without imposing placement boundaries.
Leave cross-program mappings out of the production plan. Measure
[reuse between revisions](shared-code.md#reuse-between-revisions)
with independent builds before considering any changes to Bedrock.

## Other deferred work

Read-only references and explicit `move` on send remain separate language
questions.
