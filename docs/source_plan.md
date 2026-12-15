# Implementing the source graph and boot by hash

Garden builds graph revisions on a cache miss (G2) and replaces a running
app under its label (G3). A small system boots by G root source hash
(G4), including on a recipient that fetches its source. A local root
can start Home, Source, the gateway, vault, clipboard and GPU relay.
Packaged desktop conversion remains.

## Where it stands

| Shipped step | Contract |
|---|---|
| S1–S3 | Init assigns roles, caches binaries by hash and restarts into a staged boot slot with fallback. [Init](source.md#8-init-and-the-root-function) · [Cache and boot](source.md#9-the-binary-cache-boot-and-the-way-back) |
| L1–L3 (including L3c) | Namespaces and program hashes identify definitions. The graph stores them in trees, sessions and commits. [Identity](source.md#3-identity-text-code-and-source-hashes) · [Graph](source.md#4-the-graph) |
| L4–L5 | Three-way merge and the per-tree app index. [Merge](source.md#5-history-sync-and-merge) · [Apps](source.md#11-apps-what-a-person-or-an-agent-can-pick) |
| G1 | The source cell serves the graph with the shared compiler front end. [Operations](source.md#6-the-operations) |

## Sharing and boot from a source root

1. **Store direct source references (implemented).** Resolve each definition's references
   once for the edited tree and write their names and source hashes. Preserve
   existing immutable history. In the Pong acceptance test, walk from the hash
   of `main` alone into an empty store. Change only `handle_input`, repeat
   for the new hash, then build the old and new program using the copies.
   Both reach the same frame and system definitions. See the
   [Pong acceptance test](../lang/test/graph_test.c) and
   [object formats](store.md#the-source-graph).
2. **Publish and fetch (implemented).** The source owner fetches by main
   hash over a direct link or the Garden AP, resumes interrupted transfers,
   and pins verified closures for offline use. Clean-Mac release qualification
   is tracked in the [sharing plan](sharing_plan.md#first-acceptance-test).
   [Two-instance recipe](running.md#share-a-program-between-two-gardens)

3. **Publish a symbol.** Advance an owned name only after its target is
   available. Resolve it once for Add, and compare its head on a later pull.
4. **Boot by root hash (implemented) or symbol (planned).** The CLI selects a staged
   hash or prepares its verified closure on the target disk, using the compatible
   local Bedrock and trusted local builds. [Two-Garden acceptance](running.md#boot-a-shared-g-system)
   Once published names exist, resolve the selected name once and use its hash. Boot a root
   naming Home without supplying individual role arguments. Change Home,
   advance the symbol and show that the earlier root still boots by hash.

## Launching an unfamiliar program

**Experiment for G4 and milestone 13.** Give a launcher just a function
source hash. Open a photo in an editor, first from Home with a picker
and then with the photo already selected. The editor is the same in
both cases. Exercise the [binding rules](system.md#bind-a-shared-program)
without requiring the author's app index or running downloaded code
inside the launcher.

1. **Describe the checked entry.** Start from its verified closure.
   Recover the fields, declared type identities and optionality the
   caller needs. Try a single resource and a record of resources.
   Establish how the launcher knows which fields to offer without
   recursively exposing the internals of a protocol. Keep the result
   tied to the exact revision. [Code hashes](source.md#3-identity-text-code-and-source-hashes)
   erase names. A cache hit for the same code can still require a
   different choice of arguments. Move a ref during selection and
   verify that the approved revision runs or the launch stops.
2. **Try exact type identity.** Use known declarations from the
   provider's graph. Vary a comment, a field name, field order, a
   dependency and a same-shaped type from another namespace. Measure
   when exact source identity rejects a usable provider. Try a small
   explicit adapter before introducing another identity scheme.
3. **Construct the argument.** Compare constructing a checked value
   using the existing transfer layout with generating a typed G caller.
   First check how far [independent start](system.md#two-ways-to-start-a-program)
   already goes. Count required compiler and launcher code, extra
   builds, bytes and cold and warm turns against [checked START](source-build.md#selecting-a-runtime).
   Keep provider choices with the caller. No extra turn for a launch
   that already has all its arguments.

Cover no argument, a window, optional audio, a selected file, two
directories with different rights and an unknown required protocol.
Exercise refusal, cancelled selection, revoked access and replacement.
Check the file operations the recipient can perform. Verify that a
[standalone entry](system.md#supply-an-unfamiliar-resource) can supply
its own unfamiliar protocol. Decide what the compiler must expose
before adding general reflection, a new wire format or a manifest.

## Where they meet

### G2 Building inside Garden

On a trusted Mac boot, `garden src build <program> [<where>]` holds a
graph snapshot while the source cell checks the program and emits C.
Source uses the guest Linux worker on a miss and init admits the binary
to its authenticated cache. The CLI writes the verified bytes locally.
Home’s Run can export the same revision and start its binary by byte hash.
[Build protocol and authority](source-build.md) · [Measured builds](measurements/g2-build-workspace.md)

Init starts the requested P from the authenticated (P, T) cache or asks Source
to build it against a retained graph revision. Runtime A8g publication and
collection use the checked start identities. The build writes C binary leaves.
Run `python3 tests/build-cache.py --measure` on the Mac for a cold start, a
persistent hit, a changed source hash, collection, corruption and a boot
without a compiler. [Cache contract](store.md#the-binary-cache) ·
[Measured starts and builds](measurements/g2-init-cache.md)

### G3 The loop, end to end

An agent can list an instance’s app index, edit a definition, commit to
`main` and start the new hash at the same label. Init keeps the label’s
state and pins the last requested hash. Full names start unlisted G programs
and C binary entries. The Mac acceptance run exercised 100 edits, collection
and S3 trial, activation and return to the previous root with a graph-built
compositor. [Launch contract](source.md#9-the-binary-cache-boot-and-the-way-back) ·
[VM test](../tests/label-replacement.py) · [Measurements](measurements/g3-label-replacement.md)

### G4 The root function in the language

The packaged desktop still boots `apps/init.c` and its line of role
hashes, including `home=`. G can receive capabilities (A7) and name
a program in an app record (L5). The local G4 slice stages a G root,
selects its Bedrock and starts children with `spawn prog`. The
[desktop](../src/sys/desktop/root.g) selects Source, the gateway, vault,
clipboard, GPU relay and Home by program identity. Both boots share
session startup, grants and recovery. Home receives a fresh private port
on replacement and can paste from the surviving [clipboard](clipboard.md).
Home inspects live cells and reads the same source graph
as the CLI through the [gateway](source.md#8-init-and-the-root-function).
The gateway uses one entry for both desktops. A managed instance
with the verified gateway and Source can build, start and replace apps
by label. A matching vault supports retirement.
The root confirms an activated current after Home presents. The boot
runtime remains pinned to the selected Bedrock.
[Run the local acceptance](running.md#boot-a-local-g-system) ·
[Launch acceptance](../tests/desktop-start.py)
· [Local G boot measurements](measurements/g4-local-boot.md)
· [Desktop gateway measurements](measurements/g4-desktop-gateway.md)

The target is [composing a Garden in G](system.md). Freeze the desktop
`Services` record. A person should be able to change the shell, boot a game
or run headless by editing G alone. Keep each step runnable.

1. **Observe a child ending (implemented).** [Await a Cell](lang.md#cells)
   directly or in a `select` after spawn. [Acceptance tests](running.md#tests-by-subsystem)
   cover exit, fault, stop, startup failure, cancellation, moves and a full
   queue. Instance-wide exit reporting stays with init.
2. **Lend the Display (implemented).** [Lend Display and scene Memory](lang.md#lending-memory-and-display)
   under the same Channel and cancellation rules. The [isolated supervisor](../src/tests/display_lend.g)
   waits for both returns and the child’s end in either order, then starts
   a replacement with the same resources.
3. **Start an independently funded program from G.** Exercise one real
   start with explicit data, budget, binary and boot grants. Refusal must
   leave the starter's grants intact. Check replacement by incarnation,
   reopening a label and isolation of distinct labels. Also restart
   `home` beneath `#system` and verify the original child table reopens.
   [Start contracts](system.md#two-ways-to-start-a-program)
4. **[Boot a staged headless system offline](system.md#booting-a-staged-system-offline).**
   Keep the packaged path working. Prove each part on a disposable store.

   - **4a. Receive typed initial grants.** Tag attachments in the real
     sender. Test the Instance alone and with its second grant, ports
     and the boot Space. Receive through ordinary G Channels. Delete
     test-only retagging. Preserve counts, rights and restricted boots.
   - **4b. Read one cached executable (implemented).** The [G reader](../src/sys/bootstrap.g)
     uses the selected source slot, the populated plain KV index and a
     snapshot of the executable’s Space. The [test](running.md#read-a-staged-binary-from-g)
     checks length, digest and program interface, including refusals
     without building or changing the cache. [Measurements](measurements/g4-cache-reader.md)
   - **4c. Install the staged programs (implemented).** The
     [G first cell](../src/sys/bootstrap.g) checks C content leaves and
     public assets, publishes G programs and starts `#system` with the
     same frozen image. The [test](running.md#read-a-staged-binary-from-g)
     checks refused starts, image copies and retained Memory.
     [Measurements](measurements/g4-install.md)
   - **4d. Confirm and recover (implemented).** Stage the
     [headless root](../tests/fixtures/bootstrap/offline/system.g) with
     the trusted G first cell and pinned Bedrock. The
     [acceptance test](running.md#confirm-and-recover-offline) checks
     an immediate exit after readiness, explicit selection, changed
     build bindings, refused commits and fallback with child data intact.
     [Image sizes](measurements/g4-confirm.md)

5. **Recover a custom desktop.** Run the [counter example](system.md#one-desktop-recovery).
   Check continuity of the counter and clipboard, fresh connections,
   stable client data, first presentation, intentional exit and failed
   replacement. The G root holds Home's Cell and supervises it directly.
   Wait for both loans and the exit in any order. Retire old client and
   GPU connections before reusing their identities. Boot a game directly
   with the same primitives.
6. **Move the remaining starter work to G.** Reuse the authenticated
   [cache](store.md#the-binary-cache) and existing data identities.
   Exercise a miss, a hit, replacement and retirement. Deliver restricted
   grants only to verified recipients. Preserve the replicator's writer
   exclusion until equivalent enforcement exists. When composing a
   [raw link](kvr.md#bind-an-owner-to-one-store), associate the actual
   store granted at launch with the owner's APPLY Channel. Exercise a
   replacement with an old reply outstanding. Keep cell enumeration
   and exit forwarding out of the G starter. Move session wiring into
   the desktop. Remove each superseded exchange with its last caller.
7. **Switch the package.** Pass the desktop, build, launch and recovery
   transcripts. Change a child, stage and activate the new root, then boot
   the previous desktop offline. Exercise existing version 2 and 3 slots
   with their pinned binaries. Check Mac and web launches and bare tests.
8. **Delete C init.** Remove `apps/init.c`, role-line production and
   parsing for new boots, special desktop boot exchanges and obsolete
   fixtures. Keep the [stored data contract](store.md#the-boot-space).
   Move remaining facts into permanent docs and retire this plan.

Steps 1 and 2 share runtime machinery. Sequence those edits. Develop
4a alongside step 3. Start the cache reader in 4b independently with
a known digest, then use 4a for the real slot. Step 4c joins 3 and 4b.
Step 4d adds 1 and exercises the complete path. Display lending and
desktop recovery can proceed independently of the headless boot.

The first cell and ordinary programs [take the boot endpoint once](cells_plan.md#24-take-the-boot-endpoint-once).
Ordinary apps receive [one typed message](system.md#one-message-for-an-apps-service-grants).
The [grant tests](../tools/sharing/test-vault-clients.py) exercise each
service alone, both opening orders, concurrent and cancelled openers,
a direct scene start, refusal and replacement. Keep these checks when
moving the sender to G in step 6.

Compare [owned entry arguments](lang_plan.md#program-entry-parameters)
in parallel with G4. The existing record is a useful test of both
paths. In B, queue it and move the reader. In C, pass the value itself.
Keep the [resource bindings](system.md#what-a-program-needs) in the
launcher. Reuse the destination's [checked start](source-build.md)
and cache for a shared hash. Preserve independent funding, writer
retirement and the trusted first cell's grant ceiling. Check the
selected root's interface at stage time and again at boot.

Choose a single convention for new builds after comparing the two.
Remove superseded compiler, runtime, C adapter and library paths with
their last callers. Exercise offline fallback to older pinned systems
as units under the [stored data contract](store.md#the-boot-space).

## Not in this plan

Later work includes replacing a
cell in place while keeping its capabilities, and native code generation
in Garden. [Source design](source.md)
