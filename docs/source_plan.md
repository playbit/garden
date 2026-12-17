# Implementing the source graph and boot by hash

**Next in G4** — [move the remaining desktop launches to their callers](#remaining-work)
(step 5c). Keep the packaged desktop runnable until the switch in step 7.
[Source and boot contracts](source.md) · [Composition in G](system.md)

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

1. **Try the customized desktop.** Use the [G4 package checks](#remaining-work)
   below. Test a host upgrade separately from a ref change. A store can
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
data. Keep external CLI and MCP starts working. Retire the
[Home Run relay](../src/sys/gateway/home.g), Mac
[runner registration and replies](../host/macos/cli/agent.swift),
single outstanding run and label parsing as their last users move.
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

**Target for G4 and milestone 13.** Open [Sunday Morning](sharing_plan.md#opening-software-received-from-another-garden)
in an unchanged Home. Preparation makes the exact opener available to
an ordinary typed `spawn prog`. Keep the source selection alongside the
program value for inspection and saving. The value alone identifies code.

```mermaid
flowchart LR
    H["G launcher"] -->|"Entry source hash H and expected contract"| S["Source"]
    S -->|"Check declaration against H even on hits"| K["Build cache · code P and toolchain T"]
    K -->|"Miss"| C["Compile from the selected closure"]
    C -->|"Verified executable B"| A["Hold selected executable and dependencies"]
    K -->|"Verified hit"| A
    A -->|"Authorized reference for typed spawn"| H
    H -->|"OpenFile with selected revision and scoped access"| M["Music Box"]
```

1. **Ordinary startup works.** The [Home walkthrough](../tests/home-drawings.py)
   starts the named volume and the opener without preloads. Declaration
   probes have their own boot. [Measurements](measurements/retained-launch.md)
   separate a cold build, a repeat spawn and offline restarts with
   persistent and volatile cache keys.
2. **Keep the exact selection through a miss.** Today's [pinned hash
   query](source.md#sharing-source-by-hash) returns the argument
   declaration's source hash and the function's code hash P. A later
   [spawn miss](source-build.md#where-a8g-and-g2-meet)
   can ask for P alone. [Source](../apps/source.c) may then search pins,
   main, drafts and old commits. Compare reusing the [pinned build](source-build.md#selecting-a-runtime)
   while the closure is selected. Check the exact declaration the caller
   expects even when two revisions share P. Reuse the authenticated
   cache and keep executable bytes out of Home.
   A warm open should run no compiler jobs. Preserve callers that only know P.
3. **Prove the handoff.** Exercise collection between preparation and
   spawn. Keep the selected executable available or retry from H.
   Check executable admission separately from declaration identity.
   Preserve the current view on preparation failure. Try this in the
   ordinary desktop startup path without a special application boot list.

Preparation describes a result. First try composing existing operations
without adding a public API, a second executable store or a session-only
build path.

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
G4 steps 5c and 6. The first received file can open on today's path.
Keep the [current binding rules](source-build.md#where-a8g-and-g2-meet),
including refusal of conflicting bytes for a bound P. Account for the
cost of preserving that rule after eviction. Reconsider its duration
separately if it requires remembering every past launch.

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

## Choosing a system build

**G4 design experiment.** Separate preparing an offline build from
choosing the next boot. Today [staging](source.md#staging-and-boot)
writes trial, activation copies into current and confirmation copies
into good. A confirmed build can occupy all three slots.

Try retaining each [exact build binding](store.md#the-boot-space) and
its boot dependencies once. A prepared system must survive collection,
cache eviction and loss of the compiler and network. Its bootstrap
bytes must be readable before any cell runs. A source hash alone cannot
identify the build to recover.

Use this same preparation for [initial media](system.md#reusable-boot-media)
and later deployments. Resolve the configured entry once. Check the
installed Bedrock binding and available grants before switching. Try
a second program with an asset absent from the original image. Retain
that asset with the build and exercise a cold start without the original
asset bundle. Show that a missing dependency leaves the confirmed
system bootable. Keep device configuration and file initialization
out of the executable cache.

| Action | Confirmed | Previous | Requested for next boot | Also prepared |
|---|---|---|---|---|
| Prepare B while running A | A | — | — | B |
| Activate B | A | — | B | — |
| B becomes ready | B | A | — | — |
| Prepare C | B | A | — | C |
| Request A again | B | A | A | C |
| A becomes ready | A | B | — | C |

The table describes logical choices. Test first with today's
three slots. Compare retaining the previous build through ordinary pins
with keeping it independently bootable. Measure bytes rewritten, retained
space and recovery work before considering a format change. Preserve
existing slots, attempt accounting, atomic confirmation and offline fallback.

First let an authorized G caller stage one reviewed root from a live
desktop. Require approval to replace the observed trial. Use verified
Source content when staging. A running cell number can differ from
the index of its binary. Keep the boot writer with its trusted owner.
Then bind activation to the reviewed build and expected running system.
A changed selection invalidates approval, even for two builds of the
same source. Only the boot owner confirms after readiness. Retire the
extra management boot for routine updates once this works. Recovery
must remain possible without Home or a working gateway.

Interrupt preparation, activation and confirmation separately. Try a
failed start and an unconfirmed hang followed by a reboot. Return to A
with C still prepared after forced collection, with the compiler
endpoint and network absent. The installed boot owner must recognize
and restore the approved build without a host supplying a replacement
installer or the expected digest. Preserve a newer note, source edits
and an unfinished draft. Test incompatible data separately. Reuse this
transition for [remote deployment](machines_plan.md#deploy-a-facility-map).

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

Steps 1–4, 5a and 5b ship today. Keep the desktop `Services` record frozen.

| Step | Check before extending it |
|---|---|
| 1. Observe completion | [Await and select](lang.md#cells), [exit, fault, stop, startup, cancellation, moves and full queues](running.md#tests-by-subsystem) |
| 2. Lend Display and scene Memory | [Loan rules](lang.md#lending-memory-and-display), [isolated supervisor](../src/tests/display_lend.g) |
| 3. Fund an independent start | [Data and refusal rules](system.md#two-ways-to-start-a-program), [queued gift and distinct tables](../src/tests/funded.g) |
| 4a. Receive typed grants | [Order and rights](source.md#initial-grants-and-tests), [both configurations](../tests/funded/run.sh) |
| 4b–4d. [Offline G boot](system.md#booting-a-staged-system-offline) | [Reader and installation](running.md#read-a-staged-binary-from-g), [offline recovery](running.md#confirm-and-recover-offline), [reader costs](measurements/g4-cache-reader.md) |
| 5a. [Supervise Home and lend Display and scene Memory](source.md#desktop-recovery) | [Presentation, stale replies, replacement, data and exits](../tests/desktop-start.py), [refusal and cancellation](../src/tests/display_lend.g) |
| 5b. [Keep a shared drawing alive](sharing_plan.md#two-people-drawing-together) | [Two local views](running.md#sketch-with-two-local-views), [join, pause, replace, close and resume](../tests/sketch.py) |
| 5c. [Reopen wanted views](running.md#sketch-on-independent-displays) | [Independent displays, drawing, committed data, counter and clipboard](../tests/reopen.py) |

#### Remaining work

[Local recipe](running.md#boot-a-local-g-system),
[boot costs](measurements/g4-local-boot.md),
[gateway costs](measurements/g4-desktop-gateway.md)

5. **Recover a custom desktop.** Preserve the live counter, clipboard
   and client data through [display recovery](source.md#desktop-recovery).
   Boot a game directly with the same primitives. Keep restricted grants
   direct and remove C handoffs only with their last caller.

   - **5c. Finish moving desktop launches to their callers.** The
     [local draft run](#run-a-draft-locally) exercises a new program.
     The [two-display test](running.md#sketch-on-independent-displays) uses
     ordinary G launches. Apply [the same preparation](#preparing-the-selected-function)
     to clients supplied with the image and those received later.
     Packaged clients and `garden start … client`
     still depend on init for recovery. As those launches move, reuse
     each caller's [typed function](system.md#replace-a-view). Preserve
     independent budgets, data identities and writer exclusion.
     Delete the desktop snapshot, stop-all loop and per-client replay in
     [init](../apps/init.c) with their last callers. Keep shared filesystem
     recovery. Retire only this consumer of
     [global exits](cells_plan.md#23-retire-global-exit-reporting).
   - **5d. Try a [replaceable window manager](scene.md#who-manages-windows).**
     Compare Home inside the display owner with Home as a client of
     the standalone compositor. In the latter, replace only the shell.
     Preserve two clients and their rings. Measure before choosing a
     default. Try the [nested desktop](scene.md#a-desktop-in-a-window)
     independently of replacing the active shell.
6. **Move the remaining starter work to G.** Reuse the authenticated
   [cache](store.md#the-binary-cache) and existing data identities.
   [Retire executable publication](#retiring-the-executable-catalog)
   for managed and staged systems.
   Exercise a miss, a hit, replacement and retirement. Deliver restricted
   grants only to verified recipients. Preserve the replicator's writer
   exclusion until equivalent enforcement exists. When composing a
   [raw link](kvr.md#bind-an-owner-to-one-store), associate the actual
   store granted at launch with the owner's APPLY Channel. Exercise a
   replacement with an old reply outstanding. Keep cell enumeration
   and exit forwarding out of the G starter. Move session wiring into
   the desktop. Remove each superseded exchange with its last caller.
7. **Switch the package.** Pass the desktop, build, launch and recovery
   transcripts. Use the starter disk only for first installation. Retire
   the Mac [backup-and-replace prompt](vzrun.md#9-gardenapp-by-itself)
   for updates once the runner, loader, Bedrock, Source and stored data
   compatibility checks cover the existing profile. Refuse an unsupported
   combination without replacing the disk. Preserve a custom boot choice.
   Change a child, stage and try the merged root, activate it, then boot
   the previous compatible desktop offline. Exercise the
   [return with another build prepared](#choosing-a-system-build)
   and existing version 2 and 3 slots with their pinned binaries.
   Check Mac and web launches and bare tests.
8. **Delete C init.** Remove `apps/init.c`, role-line production and
   parsing for new boots, special desktop boot exchanges and obsolete
   fixtures. Keep the [stored data contract](store.md#the-boot-space).
   Move remaining facts into permanent docs and retire this plan.

Across steps 5 and 6 preserve the
[typed desktop argument](system.md#desktop-grants), the caller's
[constructor](system.md#what-a-program-needs), independent funding,
writer retirement and the installed grant ceiling. Check the root
interface at stage time and at boot. Reuse the destination's
[checked start](source-build.md#selecting-a-runtime) and cache for shared hashes.

## Not in this plan

Defer in-place replacement that preserves live capabilities. G4 tests
replacement of the root under a working Bedrock. [A9](lang_plan.md#a9-developing-garden-in-garden)
covers rebuilding the compiler and Bedrock on the device and recovering
when Bedrock itself fails. [Source design](source.md)
