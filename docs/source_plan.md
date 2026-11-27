# Implementing the source graph and boot by hash

S1–S3, L1–L5 and G1 have shipped. Home and the Mac tools can already
run a thread's source in the instance. The remaining steps connect the
source cell to the host compiler (G2), complete the edit-and-run loop
(G3), and boot from a G function (G4). [Source graph design](source.md)

A step that changes `cell/sys.h`, `sv` or a stored format settles its shapes
and numbers in a note in its pull request before any code, as docs/m1.md
did for M1. Like the specification, this file is here while its steps
land and goes with the last step, G4.

## Where it stands

| step | what | needs | state |
|---|---|---|---|
| S1 | init holds the roles | | done |
| S2 | the binary cache and start by hash | S1 | done |
| S3 | the boot space, restart and the way back | S2 | done |
| L1 | namespaces and files | | done |
| L2 | the two hashes | L1 | done |
| L3 | the graph on the Mac | L2 | done |
| L4 | merge | L3 | done |
| L5 | programs as values and the app index | L3 | done |
| G1 | the source cell | L3, S1 | done |
| G2 | building through the host | G1, S2 | Explicit source-cell build works on trusted Mac boots. Cache keys, build on miss and runtime publication remain open. |
| G3 | the loop, end to end | G2, S3, L4, L5 | Partial. App discovery, edits and runs work. Start by code hash or full name, replace the running build and verify the root and cache after edits. |
| G4 | the root function in the language | G3, language A7 | Open. The shipped root still uses C init and a line of role hashes. |

```mermaid
flowchart LR
  S1["S1 init"] --> S2["S2 binary cache"] --> S3["S3 boot space, restart"]
  L1["L1 namespaces"] --> L2["L2 hashes"] --> L3["L3 graph on the Mac"] --> L4["L4 merge"]
  L3 --> L5["L5 prog, apps"]
  L3 --> G1["G1 source cell"]
  S1 --> G1
  G1 --> G2["G2 build through the host"]
  S2 --> G2
  G2 --> G3["G3 the loop"]
  S3 --> G3
  L4 --> G3
  L5 --> G3
  G3 --> G4["G4 root in the language"]
  A["lang_plan.md A7"] --> G4
```

Two tracks run side by side. **S** is the system: `sv/`, `cell/sys.h`,
`apps/init.c`, `apps/gateway.c`, `tools/`. **L** is the language:
`lang/`, `src/`, the `Makefile`'s language part, and in L1 the one tool of
`host/macos/cli/mcp.swift` that names an app's source. They meet in
**G**. G3 is the edit loop of docs/source.md's goal, with a root that
is still a binary and a line; G4 makes the root a function, which is
the goal's second statement, and is the last step.

## Trials for S3, G1 and G2

- **Before S3:** `sv` executing itself as PID 1 with a display and the
  console ports open. On the memory display the devices reopen: the
  next life's first line comes 28 to 39 ms after the decision, its
  compositor's first frame 72 to 84 ms
  (docs/measurements/s3-boot-space.md). M7 subsequently exercised restart
  and fallback in a window. The runner releases the GPU ring before
  the next compositor takes the surface. [GPU restart runs](m7.md#4-the-gpu-cell)
- **Before G1:** the freestanding compiler ran on `tests.clicker`'s
  source in a cell about as fast as on the Mac. G1 shipped the shim
  in `lang/cell/libc.c` and keeps the graph's work in the source cell.
- **Before G2:** 200 KiB each way over the raw virtio-console peer port
  took 2.547 ms round trip (median of five boots). The existing one-app
  builds took 263 ms for Hello and 357 ms for Clicker.
  [Measurement and repeat command](measurements/g2-build-port.md)

## Sharing and boot from a source root

1. **Store direct source references (implemented).** Resolve each definition's references
   once for the edited tree and write their names and source hashes. Preserve
   existing immutable history. In the Pong acceptance test, walk from the hash
   of `main` alone into an empty store. Change only `handle_input`, repeat
   for the new hash, then build the old and new program using the copies.
   Both reach the same frame and system definitions. See the
   [Pong acceptance test](../lang/test/graph_test.c) and
   [object formats](store.md#the-source-graph).
2. **Publish and fetch.** [Pong over garden link](running.md#share-a-program-between-two-gardens)
   implements the direct path. The [sharing plan](sharing_plan.md) adds
   the AP client and the `quic` cell. Their joint acceptance
   is an interrupted fetch by main hash between two accounts, followed by
   an offline run in the recipient Garden.
3. **Publish a symbol.** Advance an owned name only after its target is
   available. Resolve it once for Add, and compare its head on a later pull.
4. **Boot by root hash or symbol.** With G2–G4, resolve the selected root,
   obtain compatible builds of its supervisor and reachable system programs,
   then try and activate it through the existing boot slots. Boot a root
   naming Home without supplying individual role arguments. Change Home,
   advance the symbol and show that the earlier root still boots by hash.

## The system track

### S1 Init holds the roles

Tier A, high blast radius: `cell/sys.h`, and one cell given every
capability. A note first.

- **Builds:** `first=<cell>` in `sv`. `sv` sends init every root
  capability as boot messages, loads the other binaries into Memory
  objects and sends those with the words of its line that name a role
  (`compositor=`, `gateway=`, `replicator=`, `peer=`).
  `SYS_OP_CELL_START` takes a struct: the binary, its size, the label,
  the boot endpoint, the sync endpoint, the slot, and flags for a
  client and the replicator. Frames, input records and the holder's
  priority follow the capability (`sv/input.c`, `sv/cell.c`,
  `sv/inspect.c`), as a port's bytes do since the mailbox;
  `sv_gateway_cell` goes and `sv_replicator_cell` is set by the flag
  (`sv/space.c`). Exits go to init. `apps/init.c` wires what
  `sv/main.c` wired before it: the compositor's `DISPLAY`, `INPUT`, `TREE`
  and `CLIENT` messages, the gateway's, the replicator's `PEER` and
  `OWNER`, and `GONE` and `EXITED` from the exits it hears. The gateway
  asks init to start, stop and halt (`cell/init.h`) and gives up the
  System's WRITE. Init exits when what it started has exited and no
  gateway can ask for more. `run.sh` and `garden boot` add init to a
  line that has a role word, so every recipe is typed as before.
  `fork=`, `snapshot=` and `discard=` stay `sv`'s and are refused beside
  `first=`.
- **Observable:** acceptance 5 of docs/source.md: every recipe of
  the run guide (docs/running.md) that names a role, each cell's lines and the `frames=`
  hashes as today, and the list of `sv`'s lines that changed. The bare
  form runs `tests/hello` as before.
- **Measured:** `tests/hello` alone and beside init, before and after; a
  load to its first frame against docs/measurements/m6-step-5-mcp.md.
- **Deletes:** the four role options, `sv_gateway_cell`,
  `sv_compositor_endpoint` and the wiring behind them in `sv/main.c`.
  `sv_display_holder` stays, set by the Display's moves and by no
  option.
- **The note settles:** the struct; the boot message kinds for a binary
  and for the words; the slot init runs in; who may stop init (nobody);
  every line of `sv`'s that changes.

### S2 The binary cache and start by hash

- **Builds:** the cache in init's default store (docs/source.md 9):
  the entry, the pins, mark and sweep with `kv_compact`. Records on the
  agent port for `push`, `start` by hash, `pin`, `unpin`, `binaries` and
  `collect`, which the gateway forwards to init as it forwards a load,
  a stop and a halt since S1. `garden push`, `start`, `binaries`,
  `collect` and their tools; `garden load` becomes push and start under
  a label. A binary past the entry's size is refused with its size.
  The current entry holds the binary bytes. S3 records the selected
  `sv` in the boot slot. A toolchain id and the list of programs a
  binary starts are still G2 work.
- **Observable:** ten rounds of load, stop and load; 100 distinct binaries
  pushed, then a collection that leaves the pinned and the running;
  `tests/counter` loaded under one label counts on across two binaries;
  `garden stop` and `garden halt` as today.
- **Measured:** a start on a hit against a load today; a collection;
  the cache's open at its cap.
- **Deletes:** the start of a binary by its bytes in init's requests,
  once a load is a push and a start by hash.
- **The note settles:** the cap in blocks; the key and entry bytes, into
  docs/store.md, since a person's Garden keeps this store; the records.

### S3 The boot space, restart and the way back

Tier A, high blast radius: `sv` executes a binary out of the store, and
parses a space a cell wrote. A note first, after the trial above.

- **Builds:** the boot space and its three slots; `sv` booting it when
  its line names no binary; `system=<hash>`; the attempts and the fall
  back to good; the restart of `SYS_OP_HALT`, which is `sv` executing
  the slot's `sv` or itself, and the same restart when init ends; the
  line of words in a slot, with programs named by hash, which
  `apps/init.c` reads in place of `sv`'s line; init's `stage`,
  `activate` and marking of good, which `garden activate` asks for
  after the restart's pong;
  `garden stage`, `activate` and `try`, and `garden boot system=<hash>`.
- **Observable:** a second root (the same init, a line naming another
  compositor binary) staged, tried in an incognito instance, activated:
  the instance restarts under it and `tests/counter` counts on. Acceptance
  6: an init that faults at start, tried twice, then the good root, with
  a line saying so and nobody's hand. Acceptance 9: a slot naming
  another `sv`, whose first line shows the other hash.
- **Measured:** from `HALT` to the compositor's first frame; the
  `execve` alone.
- **The note settles:** the slot's bytes, into docs/store.md; what `sv`
  checks before it trusts a slot (every length, the two hashes); the
  time after which init says good; the words of a root's line.

## The language track

### L1 Namespaces and files

- **Builds:** a directory as the compiler's input (`lang build src
  tests.hello.main`); the resolution rule and qualified names; a file
  per namespace, its definitions and free comments in the order
  written; the new
  refusal (a namespace and a definition of one name); the short and
  the full renderers. `apps/*.g` move to `src/apps/<name>.g`, the
  prelude to `src/prelude.g`. The whole build and the one-app build make the
  binary names they have today from there. `garden_build` and the server's
  instructions name programs.
- **Observable:** every `.g` app in the run guide prints what it prints
  today; `tests/clicker`'s frames hash the same; `lang fmt` of the tree
  changes nothing; a definition moved to another namespace and referred
  to qualified builds the same binary.
- **Measured:** the one-app build of a `.g` app against the 208 to
  255 ms of docs/measurements/m6-step-5-one-app-build.md.
- **Deletes:** `apps/*.g`; `lang/lib/prelude.g`;
  docs/lang.md 2 and docs/running.md give the current layout.
- **Built** as docs/lang.md 2, "Namespaces and files", states it; the
  numbers are in docs/measurements/l1-one-app-build.md.

### L2 The two hashes

- **Builds:** the text hash over the full form; the code hash with
  references as hashes and names erased, cycles of types included;
  `lang hash`. docs/source.md 3 is the rule.
- **Observable:** acceptance 2 of docs/source.md as tests in
  `lang/test.sh`: a type renamed across a tree, locals renamed, two
  types of one structure, a function changed under two programs of
  which one reaches it. Duplicate definitions with the same code hash
  can give distinct binaries, as described below.
- **Measured:** the hashes of every program in `src/`, in milliseconds.
- **Built** as docs/lang.md 6, "The two hashes", states it, the bytes
  in `lang/hash.c`; the numbers are in docs/measurements/l2-hashes.md.
  The full form marks every reference to a definition with `@`, which
  settles what L1 left open. For L3: a definition object's kind byte is
  1, since the text hash is over that byte and the full form; reading a
  full form back is one token in the lexer and one case where a name
  begins. For G2: a program that holds two definitions of one code hash
  has a copy of each in its binary, so the binary of a hash is one of
  several that behave the same until the emitter emits by code hash
  (docs/source.md 12).

### L3 The graph on the Mac

Three pull requests, each a concern of its own, in this order:

- **L3a, `@` in the language.** Built (docs/lang.md 2, "Namespaces and
  files"). The lexer, the parser and the resolver read
  `@scene.put`; the short form writes one where nothing shorter
  reads back, and the formatter shortens every other. `lang/test.sh`
  writes `src/` and every test tree with each file in its full form and
  holds the copy to two things: its full form is itself, and its short
  form is the tree's. `lang/test/tree_full/` has a root definition
  under a local and under a nearer definition of its name, a namespace
  whose word a nearer definition has, and full names of nothing.
- **L3b, the compiler without its command line.** Built. `lang/tree.c`
  makes a unit's namespaces and files from memory, and `lang/dir.c`
  reads a directory or a file into one through it; `lang/run.c` has the
  unit's memory and its layout, a program's checks and its C, the
  tree's check and a hash, which `lang/main.c` calls. No behaviour
  changed: the tests are the ones there were. The graph is the second
  caller of both, and the source cell of G1 the third. Diagnostics
  through a sink, which a cell needs and `lang` does not, came with G1
  (`lang/out.h`).
- **L3c, the graph.** Built (docs/lang.md 6, "The source graph"; the
  bytes are docs/store.md's, "The source graph"). `lang/graph.c` over
  `lib/kvt.c` holds the objects, namespaces, commits, refs and sessions
  and the operations of docs/source.md 6 but `apps`, `build` and a
  merge, on a store the embedder gives; `lang/mirror.c` exports to and
  imports from a directory; `lang graph <store> <operation>`
  (`lang/cmdgraph.c`) is the store in a file. `_build/graphtest`
  (`lang/test/graph_test.c`) is the model test: random puts, replaces,
  deletes, moves, places and commits against a model of names and
  texts, every old commit read back equal to the model's copy, its
  order included, and after every write the export imported into an
  empty store for the same root. Acceptance 1 is `lang/roundtrip.sh
  src` in every build. The numbers are in
  docs/measurements/l3c-source-graph.md. The note held but in one
  place: a namespace that holds nothing and has namespaces under it is
  a directory with no file (docs/source.md 7), since `src/tests/` is
  one and an export writing a file for it would not be `src/`.
- **The note settled:** the objects' bytes and the keys, the limits,
  how a write is made and what it refuses, what a bare name means in
  stored text, where an operation reads, the mirror's rules without a
  merge: docs/source.md 2, 4, 6 and 7, decisions 32 and 36 to 38.
- **Not in L3:** the graph through `garden mcp`, which wants L4 first:
  without a merge the second of two sessions on one ref cannot commit.
- **Built ahead of it:** the check `check` and `commit` run, on a
  directory: `lang check src` (docs/lang.md 6, "Reading and checking"),
  which `make` holds `src/` to in every build; and three of the
  operations that read, `list`, `show` and `find`, on a directory:
  `lang list`, `lang show` and `lang find`.

### L4 Merge

Built (docs/source.md 5; the bytes are docs/store.md's, "The source
graph"). `lang/merge.c` walks from the two heads to their base by the
commits' generations, which a commit now holds, merges the three trees
by namespace object into the compiler's model, `lang/order.c` merging a
namespace's order as a list, and reads the result: nothing to do, a
fast-forward, the automatic commit of a clean merge that checks, or a
merge session whose conflicts are entries of root 1, each cleared by a
write that names it. `merge` and `conflicts` are operations and
commands; a `commit` whose ref moved and an `import` of a directory on
another base are merges. `_build/graphtest`'s second phase is acceptance
3: refs branched by merges, random writes on each, the merge one way and
the other one commit when clean, its tree and its conflicts the model's,
a merge that does not check committed by nothing, a commit into a moved
ref; and the directed cases, each side's three definitions added at the
end together, a move and an edit, the note's price, a conflict by name,
a rebound name. The numbers are in docs/measurements/l4-merge.md: a
clean merge of a tree of 2,000 definitions is its check and 2.6 ms at
10 definitions apart, 3.8 at 1,000, at `-O2`.

- **The note settled** (PR 134): the walk by generation over two whole
  histories, whose bound would have stopped every merge into a long
  history; the list merge's skeleton and gaps and its ties; a rebound
  bare name as a conflict; ours as the side the session's work is on;
  the session entry's version 2 and the conflict entry: docs/source.md
  5, decisions 39 to 42.

### L5 Programs as values and the app index

Built on the Mac (docs/source.md 11; docs/lang.md 2 states the
language's part, and the index's bytes are docs/store.md's, "The source
graph"). G1 serves the index in the instance, and G3 describes the
remaining work to start a listed hash. Named types, `type Msg = arr
byte`, whose values fit across the name at the top only and which the
code sees as their structure; `std.scene.Msg` in `src/std/scene.g`, which
`tests.clicker` names, its binary the same bytes. `prog T` and `prog f`
(`lang/call.c`): `T` read from the endpoint calls of what `f` reaches
before any body is checked, `arr byte` for none, a function a `prog`
names a program of the tree's check. A8g subsequently enabled executable
`prog f` and spawn of that value. Constants of a record
whose fields are scalars, `buffer n byte` and `prog T`, laid out by the
front end (`lang/layout.c`) and held to the C compiler's layout by
static assertions; `App` in `src/prelude.g` and `tests.clicker.APP`.
The app index (`lang/apps.c`, `lang/index.c`): folded after step 1 of
the tree's check of every advance of a ref and written right after the
ref moves, rebuilt by the scan where its header does not name the head;
`apps` as an operation, `lang apps` of a directory. `_build/graphtest`
puts apps into its random trees and compares the index with the scan
after every commit, fast-forward and merge. On an import of `src/`,
`lang/test.sh` checks the `tests.clicker.APP` entry alongside the other
apps. Editing `tests.clicker.main` changes its listed hash. Editing
Clicker's description preserves the hash. The numbers
are in docs/measurements/l5-app-index.md: at `-O2` the index costs a
commit of one definition 4.4 ms on a tree of 1,000 apps, 3 per cent,
and nothing the rounds resolve on `src/`, and `apps` from the index
takes 4.1 ms with a thousand.

- **The note settled** (PR 145): `T` `arr byte` for a program that
  names no `endpoint`; `scene.Msg` as a named type with Go's rule over
  a record of one field; `App`'s three fixed-size fields; constants of
  a record, folded and refused in a program until one reads them; the
  index's header for each ref, the full name hashed in the key, and the
  schema in each entry, which `make` holds `lang`'s reader to;
  `decode` for a hash that arrived as data: docs/source.md 11,
  docs/store.md, decisions 43 to 47.

## Where they meet

### G1 The source cell

Built (docs/source.md 4 to 7; the records are `cell/source.h`).
`apps/source.c` holds the graph in its default store, `lang/graph.c`
and the compiler linked with `lang/cell/libc.c`, the few functions of a
C library lang calls, and none of the Mac's command line. Init starts
it under the label `source` when requested, at the index given by
`source=<cell>` on a test line or in slot 3 for `source=<hash>` in a root. The
gateway forwards the agent port's `AGENT_SOURCE` to it on a Channel of
their own and its answers back as records. `garden src <operation>` is
`lang graph`'s operations and words on an instance's graph, `garden src
import` and `export` the mirror as loops over them, and `garden_src`
the one tool. lang's library says everything through sinks its embedder
gives (`lang/out.h`), and reads a decimal literal and writes a float
constant's C by its own code (`lang/num.c`, tested by `_build/numtest`
against the host's C library), so that what `0.5` means does not
depend on which C library read it. The refs meet on the replicator's
notice (`graph_meet`, lang/merge.c), and `_build/graphtest` has a case
of it: two stores of one tree pulled both ways, a commit on each, one
head. The observable passes: `src/` imported into an empty Garden has
the root `lang graph` gives it on the Mac, and after a put, a check, a
commit, a delete and its commit the export is `src/` byte for byte. So
does acceptance 4. The numbers are in
docs/measurements/g1-source-cell.md: through the port, `garden`'s start
included, a put of one definition takes 30 to 36 ms, the tree's check of
`src/` 48 to 55 and the import of `src/` 163 to 168; the cell holds 71
to 87 MiB after that work, most of it its RAM backed in blocks of 2
MiB; and two linked Gardens that each commit are on one head within 32
ms.

The graph is canonical from G1. The checked-in `src/` is its mirror.
[Import and export commands](running.md#source-graph-and-boot-roots)

- **The note settled** (PR 148): one request struct of 1,376 bytes on
  the agent port and on the Channel, which the gateway forwards and the
  cell checks; a text in the gateway's transfer object, and the answers
  in the cell's reply object, a PART at a time; output and diagnostics
  through lang's sinks, and a cell's one log (Rasmus); the label
  `source` in every run and slot 3 of a root; the graph's work in the
  cell's `.bss`, on a cell's RAM of 1 GiB (PR 159); `lang/cell/` for
  the C library and lang's own decimal conversions; the Mac's
  compaction rule and a commit with `SYNC` before the answer ends; the
  meet's session `merge-<ref>` and a ref's name of 1 to 58 bytes; the
  mirror as loops over the operations, and one tool: docs/source.md 4
  to 7 and 12, decisions 48 to 53.

### G2 Building through the host

`garden build tests.hello.main main` already exports the instance's tree
and invokes the Mac SDK. `garden run tests.hello.main main` also pushes
the result into init's cache and starts it by the SHA-256 of the binary
bytes. Home's Run uses this same path through the agent service.
[Mac build and run implementation](../host/macos/cli/mcp.swift)

G2 gives the source cell a dedicated build port. The new authority is
the source cell's Channel to a compiler service on the Mac. The
[design note](source-build.md) specifies the records, SDK inputs,
cache lookup and the handoff to cross-binary spawn.

- **Shipped in the first increment.** `garden src build <program> [<where>]`
  holds a graph snapshot, checks and emits the named program in the source
  cell, and returns the SDK-built flat binary to the Mac. The CLI prints
  the path named by its SHA-256. The repository and installed SDKs share
  their backend with the port worker. [Measured builds](measurements/g2-build-workspace.md)
- **Still open.** Bind the source and SDK identities into the active
  toolchain key, record checked start edges and authenticated cache entries,
  build on init's cache miss, and publish verified targets for A8g.
  The remaining criteria below cover that complete loop.

- **Builds:** the build port in `vzrun` and its service, which runs the
  C compiler with what `make` wrote for it, `_build/app.env`, the record
  `tools/build-app.sh` builds one app with on the Mac; `sv` finding the port
  and init handing its Channel to the source cell alone; `build` in the
  source cell; the toolchain id; the binary and its list of started
  programs into the cache; init asking for a build on a miss.
  `make` writes the `binary` entries of `src/c/`.
- **Observable:** `garden src build tests.hello.main`, then a start by
  the hash it printed, prints `tests.hello`'s lines. A definition put
  and committed gives a new hash, a miss, a build and the changed
  behaviour. With the C compiler taken away the start fails, naming the
  hash and why.
- **Measured:** a build of `tests/hello` and of `tests/clicker` through
  the port, in bytes each way and milliseconds, against the one-app
  build on the Mac.
- **The note settles:** the port's records; what the service may read
  on the Mac; the one place the flags live.

### G3 The loop, end to end

- **Available today.** `garden src apps <ref>` reads the instance's app
  index. In standalone and graph-only MCP sessions, `garden_apps` reads
  the index at `main`. In ordinary repository sessions it lists the
  checkout. A thread can edit, check and commit a definition, run a G
  program at its session or ref under `<program>@<where>`, and merge.
  [Home's threads](home.md#3-threads)
- **Remaining.** Resolve an app-index code hash or full name in
  `garden start` and `garden_start`, including C binary entries. Replace
  the running build under its label and pin its hash as `app/<label>`.
  In the repository MCP server, let `garden_apps` with an explicit
  `instance` select that graph. Update the server instructions for the
  completed workflow. S3 already supplies try, activate and fallback.
  Exercise them with the graph-built compositor, then verify collection
  after 100 edits and measure the full loop.
- **Observable:** acceptance 7, 8 and 11, by an agent editing the graph
  through `garden mcp`: a definition of
  an app found in `garden_apps`' list of the instance, started by the
  hash listed, changed, listed with its new hash and running under its
  label; a program with no record and a C program started by their
  full names (acceptance 11); a root whose line names a
  rebuilt compositor tried, activated, and the root before it staged
  and activated again; the cache after 100 such edits and a collection.
- **Measured:** acceptance 10's numbers that the steps above did not
  give, and the whole loop for a one-line change.

### G4 The root function in the language

The packaged desktop still boots `apps/init.c` and its line of role
hashes, including `home=`. G can receive capabilities (A7) and name
a program in an app record (L5). Executable `prog f`, `start` and
`supervisor` are still needed for a root written in G.

- **Builds:** `start` and `supervisor` (docs/source.md 8), over the
  `prog` of L5, and `prog` of an entry of the kind `binary`, which a
  root names its C programs by; the desktop's root as a function in
  `src/`; the words root of the tests as its twin; a slot without a
  line.
- **Observable:** a boot from a function's hash. A root that names
  another program: the root's hash changed with it, the new root tried
  and activated.
- **Deletes:** `apps/init.c`, once the twin prints its transcripts; the
  line of words in a slot; the specification and this plan, their
  content lifted into the permanent documents.

## Not in this plan

What docs/source.md's scope leaves out. Of those, three are the next
steps the design already leans toward: dropping a space, which lets a
binary outgrow its entry; a cell replaced in place with its capabilities
kept, which lets a new root restart only what changed; and a code
generator of our own, which ends the build port.
