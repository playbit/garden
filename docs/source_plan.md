# Implementing the source graph and boot by hash

**G4.** [Install the editable desktop](running.md#boot-home-from-a-local-g-root)
on a disposable profile. [Next steps](#the-installed-development-garden)
[Shipped boot contract](source.md#staging-and-boot)

## Where it stands

| Shipped | Contract and evidence |
|---|---|
| S1–S3 | [Init and roles](source.md#8-init-and-the-root-function), [binary cache](store.md#the-binary-cache), [staged boot and fallback](store.md#the-boot-space) |
| L1–L3 including L3b and L3c | [Namespaces](source.md#2-the-language-namespaces-and-files), [identity](source.md#3-identity-text-code-and-source-hashes), [graph](source.md#4-the-graph) |
| L4–L5, G1 | [Merge](source.md#5-history-sync-and-merge), [finding programs](source.md#11-finding-programs), [Source operations](source.md#6-the-operations), [Mac acceptance](source.md#12-acceptance-and-open-questions) |

## Sharing and boot from a source root

Shipped by hash. See [direct references and retrieval](source.md#sharing-source-by-hash),
the [Pong test](../lang/test/graph_test.c), [two-instance transfer](running.md#share-a-program-between-two-gardens)
and [shared boot](running.md#boot-a-shared-g-system).
[Clean-Mac qualification](sharing_plan.md#first-acceptance-test) remains.

- **Publish a symbol.** Advance an owned name only after its target is
  available. Resolve it once for Add and compare its head on a later pull.
- **Boot by symbol.** Resolve the selected name once and use its hash.
  Boot a root naming Home without individual role arguments. Change Home,
  advance the symbol and show that the earlier root still boots by hash.

## Keeping personal work across updates

**Milestone 12.** [Walk through an update](source.md#updating-garden).
The [development profile](running.md#keep-a-development-garden-on-this-mac)
and [checkout import](running.md#update-development-source) work locally
without an account. Keep the mirror and its `.base` separate. The
[guest test](../tests/source-update.py) exercises interruption and
recovery with compatible source.

[Structural commits](source.md#structural-commits) let a personal caller of a
[retired builtin](source.md#when-the-language-changes) merge with an update.
Check the saved revision to find the missing target. The guest test also
covers a draft that the new head fixes and a resolution across restart.

1. **Try the customized desktop.** Use the [G4 acceptance test](#g4-the-root-function-in-the-language).
   Test a host upgrade separately from a ref change. A store can
   open even when the new compiler rejects old source. Do not assume a
   previous build can read data after an incompatible write.
2. **Obtain published history.** Replace checkout import with an owned
   [published name](#sharing-and-boot-from-a-source-root). Fetch the
   reviewed commit and the history needed to find the common base.
   Check identical commit identities on two machines, a moving name,
   missing ancestry and [independent activation](machines_plan.md#one-account-across-instances).
   Stop on missing history before merging unrelated trees.

### Structural commits

[Discovery](source.md#11-finding-programs) checks only the chosen function.
[Measurements](measurements/source-programs.md)

1. **Expose source identity independently.** When a named definition
   fails to type-check, reuse the source hash in the graph listing.
   Exercise a broken shared dependency, an unaffected program and an
   older pin. Keep sharing editable history separate from publishing
   a runnable program.
2. **Then measure named builds.** Compare loading a whole tree with
   resolving the selected name once and using the existing
   [closure reader](../lang/share.c) for local and pinned source.
   Verify identical bindings, diagnostics and output before combining paths.

## Run a draft locally

**G4 acceptance.** Boot Home with `service=0` and the guest compiler.
Edit a graphical program, save the draft and run it alongside the
original without committing. Select the entry from the exact draft
tree or report that it changed. Move the ref while preparation is
in flight. Verify [Show Source](system.md#developing-garden-in-garden)
opens the selected revision. Introduce a compile error, show the
diagnostic in Home, fix it, run again and reopen the draft after restart.

Reuse [checked preparation](#preparing-the-selected-function) and the
caller's typed launch. Preserve existing funding, permissions, data
identity and completion for managed clients. A preview gets separate
data. Keep external CLI and MCP starts working. [Home’s Run](m6.md#3-the-gateway)
now uses a checked guest START. Keep the exact tree for a draft preview.
Named starts still use labels for navigation and targeted runtime restarts.
Compare the [runtime editor](home.md#editing-the-shared-runtime) with
the same selection and targeted restart before keeping a separate workflow.

## Launching an unfamiliar program

**G4 and milestone 13.** Compile a launcher first. Give it the source
hash of a function written later. It can [construct a whole argument](system.md#what-a-program-needs)
of a type it already knows. Keep that path independent of the spelling
and delivery of [entry parameters](lang.md#cells).

### Establish what the caller can supply

Follow [the binding rules](system.md#bind-a-shared-program). Exercise
real messages as well as type matching. An attached comment can change source
identity while an opcode defined elsewhere can change without affecting
it. Support a reviewed equivalent explicitly or write an adapter in G.
Refuse an unsupported contract.

### Preparing the selected function

**G4 and milestone 13.** Open [Sunday Morning](sharing_plan.md#opening-software-received-from-another-garden)
in an unchanged Home. Resolve the source once and keep the
[prepared program](system.md#prepared-programs) through ordinary typed
spawn. Retain the same result longer to boot it or start it offline.

```mermaid
flowchart LR
    H["Entry H and expected declaration"] --> S["Check selected source or reuse verified evidence"]
    S -->|"Code P and toolchain T"| K["Reuse or build from this snapshot"]
    K -->|"Exact bindings and dependencies"| A["Hold prepared program"]
    A -->|"For an opener"| M["Start Music Box with scoped OpenFile"]
    A -->|"For a root"| B["Retain for boot on this instance"]
```

**Today.** The [Home walkthrough](../tests/home-drawings.py) starts
the named volume and opener without preloads. The [pinned query](source.md#sharing-source-by-hash)
returns the argument declaration's source hash and P. On a later
[spawn miss](source-build.md#where-a8g-and-g2-meet) only P may reach
[Source](../apps/source.c), which can search pins, main, drafts and
old commits to rediscover the function Home just chose.

### Three parallel experiments

Use disposable prototypes. Agree on what stays fixed through a start.
Defer a public API, new stored format and changes to the boot ABI.

1. **What must persist?** Start with a flat table of reachable P to B
   bindings and an entry. Compare retaining immutable versions of the
   [authenticated rows](store.md#the-binary-cache) and linking immutable
   child results. Reuse existing dependency and content information.
   If hashing a selection, include the format, entry, unambiguous
   bindings and required content in canonical order. Change one worker
   in a desktop and a small map. Count bytes read, written, shared,
   transferred and held by one surviving child, including unrelated
   siblings. Measure cold boot. Replace cache rows, collect, remove
   access to the build service and its cache key and boot both retained
   choices. Reject incomplete or conflicting selections.
2. **What must stay live?** Give Bedrock an already verified choice
   and run the [catalog removal tests](#retiring-the-executable-catalog).
   Use existing builds in memory. Establish ownership across spawn,
   abandonment, parent exit and delayed child start independently of
   the durable encoding.
3. **What can a warm open skip?** Keep the verified relation from H to
   declaration, P and prepared result. On a miss try the [pinned build](source-build.md#selecting-a-runtime)
   from that same snapshot. On reuse still check the live pin, caller's
   authority, expected declaration and target. Aim for zero full graph
   walks and compiler jobs on warm reopen. Compare [cold, warm and
   offline launches](measurements/retained-launch.md) under both key
   policies. Move main, change only a comment, drop the pin, supply
   the wrong declaration and collect between preparation and start.
   Keep the old view on refusal. Preserve callers that know only P.

### Acceptance

1. Open a photo from Home and from Files with the same editor. Test a
   cancelled selection, a revoked grant and a renamed file. Move the
   publisher's ref during selection. Run the approved revision or stop.
2. Give the unchanged launcher a second editor with private resource
   types and the same public entry protocol. Run both by source hash.
   Keep a prepared [checked START](source-build.md#selecting-a-runtime)
   to one turn and a warm hit to zero builds.
3. Try an unrelated same-shaped declaration and an incompatible
   executable. Check recognition and admission separately. A changed
   binding must never inherit a grant just because two fields fit.
4. Give the launcher an unfamiliar `Drawing`. Explain the missing
   protocol. Then launch [standalone Sketch](running.md#sketch)
   by its own hash. Supply only a scene connection. Its verified
   closure brings the drawing code along. Check independent launches
   and offline replay without preloading another Sketch program,
   adding a provider to Home or introducing a special display role.
5. Exercise an empty entry, a live byte stream and a known request
   containing optional endpoints. Distinguish absence from a required
   empty message. Refuse unsupported transfer shapes explicitly.
6. Run the [two-Garden opening test](sharing_plan.md#opening-software-received-from-another-garden).
   Change the file during preparation and refuse a mixed revision.

**Scope.** Keep application-specific assembly in authored G. A generated
intermediate program can add a build, change the data identity of the
child and require delegation the original caller lacks. Keep it out
of the normal launch path. Defer field enumeration, an opt-in argument
wrapper and dynamic packing until a concrete use cannot be served by
a conventional entry or an ordinary G adapter. No parallel manifest,
provider registry or protocol identifier scheme is needed for this trial.

## Retiring the executable catalog

Implement [executable lifetime](system.md#executable-lifetime) alongside
[G4 desktop launches](#remaining-work).
Baseline the [current one-binding rule](source-build.md#where-a8g-and-g2-meet).
Always refuse conflicting bytes for P within one selection. Test whether
separately approved selections can coexist with different B for the same
P. Audit every lookup by P alone, including a program received as data,
before narrowing the rule. Never substitute one selection for another.

**Correctness test.** Keep a parent alive with a prepared child it
has yet to start. Run 30 distinct other revisions in succession, collect
and start the child. Repeat from a fresh profile with 40 revisions to
cross the 32-entry catalog limit. Check each launch and the delayed
child's actual result. A cache listing and a successful harness exit can
both hide a refused start. With sufficient live resources, both runs
must succeed regardless of how many earlier revisions have exited.

1. **Start from a reference.** Compare reclaiming catalog entries with
   passing a verified reference directly from preparation to child
   admission. Reuse independent start's immutable image checks where
   possible. Try restricted use of Memory before adding an object kind.
   Keep the representation internal. Prove a fabricated trailer, wrong
   runtime, wrong type or substituted asset table cannot authorize a
   start. Exercise a dropped reply, caller exit and concurrent starts.
2. **Keep delayed starts possible.** Prebuild a worker, start its
   parent, discard the edit session, collect and start the worker late.
   Repeat with collection between preparation and admission and with
   a surviving child. Compare marking from live references with holding
   the existing build closure for its users. Preserve content and runtime
   edges, private asset charges and filesystem recovery. Avoid a second
   dependency graph in Bedrock.
3. **Remove managed publication.** Return the reference instead of
   acknowledging publication and [looking up P again](../bedrock/cell.c).
   Retire [init's](../apps/init.c) publication copy and the
   [collector's mirror](../apps/init_build.h) once live roots replace it.
   Move dynamic resolution to a supplied service. Remove the privileged
   program request and its [queue reservation](cells_plan.md#23-retire-global-exit-reporting)
   with their last users.
4. **Remove boot publication.** Supply the [staged closure](system.md#booting-a-staged-system-offline)
   to the root and descendants. Boot and start a late child without
   Source, a compiler, network or a serving first cell. Preserve offline
   rollback and existing pinned systems. Replace bare test enrolment,
   then delete the program table, publish, resolve and per-index asset
   operations, masks and retries. Keep the [public blob catalog](source-build.md#executables-with-blob-constants).
5. **Measure reuse.** Compare no resident cache with a bounded cache
   that can drop its own references while cells run. Check shared code
   pages on concurrent starts. Remove [pool inspection](../apps/init.c)
   where no remaining consumer needs it.

Run 1,000 distinct revisions sequentially while retaining two early
cells, then exceed the current 16 resident image slots concurrently with
adequate resources. Isolate unrelated limits. Track peak and final live
bytes, charges, handles, copies, lock time, cold and repeated start cost,
retirement and compiler jobs. Explain any growth with launch history.
Compare against the existing 32-entry limit and [offline baseline](measurements/g4-install.md).

## Finding programs

**Milestones 12–13.** [Open a program or a drawing](home.md#opening-work-and-programs)
without registering an application. A namespace's `main` is its default.
Allow explicit selection of another entry such as `paint.open`.
Resolve a moving name once, hold the chosen revision through launch
and [supply the argument in G](system.md#what-a-program-needs).

1. **Browse definitions.** [Home](../src/sys/home/real.g) uses
   `find` for names and `--refs` for incoming references on inspection.
   [Guest measurements](measurements/source-find.md). Try showing a
   namespace's default entry in its parent listing.
2. **Inspect without building.** List installed pins by stored identity
   and name without checking every program in [the list](../lang/share.c).
   [Installed browsing](source.md#sharing-source-by-hash) now does this
   even beside a broken pin. [Measurements](measurements/source-installed.md)
   For running cells prefer the entry source hash
   captured at launch. Retire path guesses and Home's global list of
   program names as their last consumers move. Show unknown provenance
   honestly.

## Where they meet

### G2 Building inside Garden

Shipped. [Build protocol](source-build.md) · [Cache test and measurement mode](../tests/build-cache.py)
· [Workspace](measurements/g2-build-workspace.md) · [Cold and warm starts](measurements/g2-init-cache.md)

### G3 The loop, end to end

Shipped. [Label replacement](source.md#replacing-an-app) ·
[100-edit MCP test](../tests/label-replacement.py) · [Results](measurements/g3-label-replacement.md)

### G4 The root function in the language

**Milestone 12, toward milestone 14.** In Home I change
`sys.home.frame.BAR` from 24 to 36 and [run the draft](#run-a-draft-locally).
Only the preview changes. I commit, choose **Use this system on…**
and select **This instance**. I keep working. After restart the real
desktop has the taller bar. I can return offline to the previous
compatible desktop and reopen my newer document, source edits and
unfinished draft.
Drive the UI on one store without host commands between steps.

Choosing **RPi5-a** instead changes only [that installation](machines_plan.md#managing-an-instance).
Sharing source or advancing my personal branch leaves every boot choice alone.
If I already prepared the reviewed root for RPi5-a, send its
[exact result](sharing_plan.md#reusing-a-build-from-another-machine)
with the request. The Pi must be able to return to it offline after
the builder and all its cache entries disappear.

**Today.** The [development profile](running.md#keep-a-development-garden-on-this-mac)
boots checkout binaries and bypasses the slots. A [verified desktop](running.md#boot-a-local-g-system)
on confirmed current can [stage and choose a reviewed build](../tests/live-stage.py)
while applications run. Home can [request local review](running.md#boot-a-local-g-system)
of a commit on main. Today the operator approves preparation and selection
through the CLI. An independent on-device approval surface is still needed
for the whole interaction without host commands. First installation uses management.

#### The installed development Garden

1. **Ship a real root.** [`sys.garden.main`](../src/sys/garden.g) is editable
   source in the distributed graph. The build supplies [two native
   identities](source.md#c-content-leaves). Desktop fixtures call the same entry.
2. **Seed once.** [The installation test](../tests/installed-garden.py)
   imports the full graph, starts `main` and `upstream` together and confirms
   Home. It reopens a personal choice after a compatible rebuild and checks
   that personal source and drafts survive.
   Keep the foundation and [compiler grants](source-build.md#the-private-compiler-endpoint)
   compatible for this test. Retain the reviewed source revision for Show Source.
3. **Run from that desktop.** [The Home walkthrough](running.md#running-a-draft-in-home)
   changes `sys.home.frame.BAR` on a confirmed G desktop. Home commits
   the edit and requests local review. After the operator approves and
   restarts, the test checks the taller bar and returns offline with a
   newer conversation and unfinished draft on the same store. The
   [checked draft preview](m6.md#3-the-gateway) has a window, a budget
   and fresh data. The operator retains named starts and boot selection.
4. **Make `./run.sh dev` reopen the installed choice.** The
   [installation and drawing tests](running.md#boot-home-from-a-local-g-root)
   exercise the original independent starts and data grants on a
   disposable profile. Before switching, verify the selected programs,
   their grants and data compatibility before any mutation. Account for
   earlier named-child data. Keep a supported way back to the checkout.
   Test the configured [local model](../src/sys/llm.g) and its absence.
   A direct `prog` edge would make its 33.5 GB weights mandatory at
   staging. Prepare it separately when configured, check the mounted
   blob, then start it independently. Have a long-lived supervisor
   [mint a GPU stream](../src/tests/reopen.g) and replace the client
   Channel on Home recovery using `sys.llm.Grant`. Keep the outside
   agent available when the weights are absent.
   Retire the checkout's desktop role list and
   separate packaging recipe as each adopts the installed root. Keep
   explicit binary boots for tests and platform development. Test
   [target-specific media](machines_plan.md#boot-media-by-target)
   independently of switching the development profile.

#### Choosing a system build

Keep G4 choices within the running foundation. In this example the
[boot Space](store.md#the-boot-space) holds two builds of the root.
A is running and confirmed. After the choice, `current`
names B for the next boot while `good` still protects A. Report the
running build from the launch itself, even after `current` changes.

```mermaid
flowchart LR
  A[Running A] -->|Prepare B| P[A running, B retained]
  P -->|Choose B and commit| N[A running, B next]
  N -->|Restart now or later| T[Boot B with A as fallback]
  T -->|First useful result| B[B confirmed, A retained]
  T -->|Attempts spent| F[Boot A]
```

1. **Prepare.** Resolve the reviewed entry once. Use [ordinary preparation](#preparing-the-selected-function)
   and retain the exact root and dependencies through collection.
   Verify any native Source dependency independently. Keep the
   foundation's first cell and boot content readable before any
   service starts. Require approval to replace the observed trial.
   A ref move cannot change the candidate. Leave the next boot alone.
2. **Choose.** Only the installed boot owner writes the selection.
   Check authority and compare the running build, next selection and
   prepared candidate with what the caller reviewed. Refuse stale
   approval even for two builds of the same source. Check completeness,
   Bedrock compatibility and grants before atomically writing `current`. Keep `good`
   intact. Acknowledge the durable choice while A still runs. Never let A
   confirm B. Home can present the choice without holding the boot writer.
3. **Restart separately.** Use the existing restart or the next power-on.
   After a lost reply inspect running, requested and confirmed builds
   before acting. Never replay a selection or restart automatically.
4. **Confirm or recover.** The owner confirms only the eligible running
   build after [readiness](system.md#two-handoffs-and-one-confirmation).
   Preserve atomic confirmation, bounded attempts, offline fallback and
   non-promoting explicit trials. Keep the previous compatible build for
   intentional return after confirmation. [Returning leaves data in place](source.md#updating-garden).

Interrupt each transition. Lose the reply after commit, keep using A,
then verify the next power-on boots B. Try a missing dependency, a
failed start and a hang followed by reboot. With B confirmed and C prepared, collect,
disconnect the network and compiler endpoint and return to A. Preserve
C and the newer work. Exercise recovery without Home, a gateway or
a host-supplied installer. Test incompatible data on an isolated copy.

#### Separating the root from the foundation

**Target.** The [foundation](system.md#reusable-boot-media) supplies
Bedrock and the trusted first cell. Choosing a root cannot replace
either or expand its grants. Keep today's [generated platform inputs](source.md#c-content-leaves)
and [same-owner checks](../apps/init.c) until the transition is proven.
[Foundation upgrades](machines_plan.md#upgrading-a-foundation) require
separate approval.

1. Prepare the same map source on two compatible foundations. Move the
   Bedrock dependency from the G declaration into checked preparation.
   Bind the result to the exact entry, programs, runtime and assets.
   Keep the native Source pin in the desktop during this experiment.
   Check privileged recipients independently.
   Show that each launch keeps the intended Bedrock through readiness.
2. Retain H and the [ordinary prepared program](system.md#prepared-programs)
   for each root. Keep the first cell with its foundation. Compare
   today's three blocks and separate previous header with small
   references to selected, confirmed and previous builds plus the attempt
   count per retained foundation. Keep a prepared but unselected build
   alive through review, collection and offline return. Release abandoned
   preparations. Refuse stale approval, including reuse of a boot location.
3. Measure boot reads, bytes written per choice, retained bytes and
   failure behavior. Keep the boot path independent of the compiler.
   Prove how existing v2 and v3 installations can still start and return
   under the [stored data contract](store.md). No format change is implied
   by this experiment.

#### Remaining work

Remove each path with its last caller. Keep the [packaged desktop](vzrun.md#9-gardenapp-by-itself)
working during the switch. Freeze the desktop `Services` record.

| When this works | Delete |
|---|---|
| Both foundations start their own verified bootstrap and the same G source | Ordinary roots' `bedrock` declarations and generated Bedrock constants, inline foundation copies and [slot-driven Bedrock replacement](../bedrock/boot.c) as their last callers retire |
| Retained builds cover preparation, selection, confirmation and return | Whole-slot copies, special header-only writes, the separate previous-header index and fixed trial storage |
| A second installation [starts the exact result offline](sharing_plan.md#two-installation-experiment) | Rediscovery and recompilation of an already approved build on the destination. Keep explicit binary export for its own callers. |
| The running owner chooses the reviewed build and acknowledges it before restart | Routine activation boots, activation-specific receipt and retry logic, and gateway polling for confirmation as each caller moves |
| The installed Garden can [prepare a missing root](system.md#reusable-boot-media) on demand and cold boot with an asset absent from the image | [Mac composition of preparation VMs](../host/macos/cli/sourceboot.swift) and the requirement to ship the full compiler and asset bundle in ordinary boot. Keep first setup and independent recovery reachable. |
| G callers [launch and reopen](system.md#replace-a-view) packaged clients and `garden start … client` across display loss | C init's desktop snapshot, stop-all loop, client replay and dependence on [global exits](cells_plan.md#23-retire-global-exit-reporting) for these clients. Keep shared filesystem recovery. |
| The launcher keeps the checked H through admission | Repeated closure walks and history searches for an already selected function |
| Managed and offline starts hold [verified program references](#retiring-the-executable-catalog) | Publication copies, privileged resolution and the boot-wide executable table |
| The installed G first cell delivers restricted grants directly and the desktop wires its own services | Special desktop handoffs, role lines for new boots, obsolete fixtures and finally [C init](../apps/init.c) |

- **Desktop.** Repeat [draft launch](#run-a-draft-locally) and
  [display recovery](source.md#desktop-recovery). Keep the counter,
  clipboard and client data. [Replace Home](scene.md#who-manages-windows)
  with two clients alive. Boot a game or [map](machines_plan.md#deploy-a-facility-map)
  directly with only the grants it needs.
- **Ownership.** Verify [typed arguments](system.md#desktop-grants) at
  preparation and boot. Preserve independent funding, labels, the grant
  ceiling and writer retirement. Keep [raw APPLY](kvr.md#bind-an-owner-to-one-store)
  bound to the granted store through replacement with a reply outstanding.
  Keep cell enumeration and exit forwarding out of the G starter.
- **Package.** Start the installed selection on reopen. Seed only on
  first use. Test version 2 and 3 slots with pinned binaries, custom
  choices, Mac and web launches and bare tests. Retire the Mac profile
  replacement prompt once runner, loader, Bedrock, Source and store
  compatibility are checked. Refuse unsupported combinations without
  replacing the disk.

G4 uses a working Bedrock. [A9](lang_plan.md#a9-developing-garden-in-garden)
covers rebuilding and recovering the foundation itself.
