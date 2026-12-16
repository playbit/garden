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

**G4 and milestone 13.** Compile a launcher first. Give it the source
hash of a function written later. It can [construct a whole argument](system.md#what-a-program-needs)
of a type it already knows. Keep that path independent of the spelling
and delivery of [entry parameters](lang_plan.md#program-entry-parameters).

### Establish what the caller can supply

- Resolve the selected immutable closure. Recover the entry's arity
  and declared protocol there, even on an executable cache hit.
  [Code hashes](source.md#3-identity-text-code-and-source-hashes) erase
  names. Two declarations can share a layout and speak different
  protocols. Keep the exact revision from selection through launch.
- Start with exact source identity of the agreed declaration, including
  the actual arguments of a generic type. Keep public declarations
  small. A change to an attached comment can change source identity.
  A change to an opcode defined outside the declaration can leave it
  unchanged. Exercise real message exchanges as well as type matching.
  Support a reviewed equivalent revision explicitly or write an adapter
  in G. Refuse an unsupported contract.
- Construct a known value with an ordinary typed call at the destination.
  Bind only authorized resources. Check the selected executable's
  structural interface and the rights and direction of each attachment.
  A decoded program hash alone establishes none of these properties.

### Acceptance

1. Open a photo from Home and from Files with the same editor. Test a
   cancelled selection, a revoked grant and a renamed file. Move the
   publisher's ref during selection. Run the approved revision or stop.
2. Give the unchanged launcher a second editor with private resource
   types and the same public entry protocol. Run both without the
   author's app index. Keep a prepared [checked START](source-build.md#selecting-a-runtime)
   to one turn and a warm hit to zero builds.
3. Try an unrelated same-shaped declaration and an incompatible
   executable. Check recognition and admission separately. A changed
   binding must never inherit a grant just because two fields fit.
4. Give the launcher an unfamiliar `Drawing`. Explain the missing
   protocol. Then launch [standalone Sketch](sharing_plan.md#two-people-drawing-together)
   by its own hash. Supply only a scene connection. Its verified
   closure brings the drawing code along. Check independent launches
   and offline replay without adding a second Sketch program to the
   catalog, a provider to Home or a special display role.
5. Exercise an empty entry, a live byte stream and a known request
   containing optional endpoints. Distinguish absence from a required
   empty message. Refuse unsupported transfer shapes explicitly.

**Scope.** Keep application-specific assembly in authored G. A generated
intermediate program can add a build, change the data identity of the
child and require delegation the original caller lacks. Keep it out
of the normal launch path. Defer field enumeration, an opt-in argument
wrapper and dynamic packing until a concrete use cannot be served by
a conventional entry or an ordinary G adapter. No parallel manifest,
provider registry or protocol identifier scheme is needed for this trial.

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
3. **Start an independently funded program from G (implemented).**
   The [funded start test](../src/tests/funded.g) exercises explicit
   data, budget, binary and grants. It recovers a queued gift on refusal,
   replaces by incarnation and reopens distinct tables for the independent
   label `#system.home` and the child `home` beneath `#system`.
   [Start contracts](system.md#two-ways-to-start-a-program)
4. **[Boot a staged headless system offline](system.md#booting-a-staged-system-offline).**
   Keep the packaged path working. Prove each part on a disposable store.

   - **4a. Receive typed initial grants (implemented).** [Bedrock](../bedrock/main.c)
     tags attachments at the sender. [Run both configurations](../tests/funded/run.sh)
     to check the Instance alone and with its second grant, ports and
     the boot Space through ordinary G Channels. Preserve counts,
     rights and restricted boots.

     **B2 follow-up.** Init must [request the grants](cells_plan.md#explicit-receive-demand).
     Today a test-line boot uses init's completion queue before init
     runs to free FIFO space for up to 11
     binaries. Compare a finite Channel carrying the binary grants
     (pass its reader with `WORDS`, then drain to close) with feeding
     unsent grants into the existing FIFO as init pulls. Measure
     temporary storage and compare cleanup on early exit. Keep the
     simpler bounded producer. Check the fullest grant set with all
     11 binaries and the ordinary source boot with none. Keep the
     existing queue bounds and avoid extra state on a source boot.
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

   - **5a. Manage [display resources](system.md#one-display-attempt) in G.**
     Move from the isolated loan test to real Home, input, inspection
     and GPU presentation. Preserve direct delivery of restricted grants.
     Test early exit, fault with both loans, stale replies, cancellation
     and a failed replacement. Keep existing funded clients working
     during the transition. Remove C loan tracking and the special Home
     handoff as each loses its last caller.
   - **5b. Keep a [shared drawing](sharing_plan.md#two-people-drawing-together)
     alive.** In parallel, replace one view under a live compositor.
     Hold it offline while the other draws. Reopen it with a fresh ring,
     subscription and pen. Require the same drawing service and second
     client throughout. Repeat with an explicit close and leave it closed.
   - **5c. Reopen wanted views after a display fault.** Combine 5a and
     5b. Keep the second view on an independent display. Check both
     the live drawing and an app reopening its committed data. Keep
     the counter running and clipboard contents intact throughout. Reuse
     each caller's [typed launch function](system.md#replace-a-view).
     Preserve independent budgets, data identities and writer exclusion.
     Delete the desktop snapshot, stop-all loop, Home-last ordering and
     per-client replay in [init](../apps/init.c). Keep shared filesystem
     restart paths until their callers move. Retire only this consumer
     of [global exits](cells_plan.md#23-retire-global-exit-reporting).
   - **5d. Try a [replaceable window manager](scene.md#who-manages-windows).**
     Compare Home inside the display owner with Home as a client of
     the standalone compositor. In the latter, replace only the shell.
     Preserve two clients and their rings. Measure before choosing a
     default. This experiment can run independently of 5a–5c.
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

Steps 1–4 establish the primitives and offline headless path. Step 5
must exercise a real display owner. The [local drawing example](sharing_plan.md#two-people-drawing-together)
and the isolated lending test cover parts of that path. Keep the
packaged boot until the G starter can also perform step 6.

The first cell and ordinary programs [take the boot endpoint once](cells_plan.md#24-take-the-boot-endpoint-once).
Ordinary apps receive [one typed message](system.md#one-message-for-an-apps-service-grants).
The [grant tests](../tools/sharing/test-vault-clients.py) exercise each
service alone, both opening orders, concurrent and cancelled openers,
a direct scene start, refusal and replacement. Keep these checks when
moving the sender to G in step 6.

Qualify [direct entry arguments](lang_plan.md#program-entry-parameters)
in parallel with G4. Use the existing record to test both delivery
paths. In B, queue it and move the reader. In C, pass the value itself.
Keep the [typed constructor](system.md#what-a-program-needs) in the
caller. Reuse the destination's [checked start](source-build.md#selecting-a-runtime)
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
