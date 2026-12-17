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
    C -->|"Verified executable B"| A["Make available to spawn"]
    K -->|"Verified hit"| A
    A -->|"Ready for typed spawn by P"| H
    H -->|"OpenFile with selected revision and scoped access"| M["Music Box"]
```

1. **Measure today's path first.** Remove just the Sketch opener preload
   from the [Home test](../tests/home-drawings.py) as a control. Check
   that the compiler is actually available. The [Mac runner](../host/macos/compilerboot.swift)
   excludes even the volume helper's `prog0` option from compiler boots.
   Exercise a normal compiler boot with the same storage and no preloads.
   With retained source and an empty executable cache, try cold open,
   then repeat in the same boot. Restart offline with a persistent
   profile and separately with a [volatile cache key](source-build.md#from-clicker-to-an-executable).
   Count compiler jobs, closure walks, candidate functions examined
   and time to first presentation. Distinguish an already admitted
   program, a verified disk hit and a rebuild.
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

**Independent lifetime experiment.** The [catalog](source-build.md#where-a8g-and-g2-meet)
keeps up to 32 programs until shutdown. Launch more than 32 distinct
revisions, retaining some cells and starting a child late. Compare
reclaiming idle entries with holding verified executable objects through
ordinary references. Measure memory, admission cost and which bookkeeping
each removes. Preserve live dependencies, asset holds and the active
toolchain binding. This need not block opening the first received file.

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
   and offline replay without adding a second Sketch program to the
   catalog, a provider to Home or a special display role.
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

## Checking source identity

**Prototype.** Use [`sourceof`](lang_plan.md#source-identity-in-g) in a
small creator of [session files](sessions_plan.md#opening-a-session-file).
Compare directory builds, an imported graph and a shared closure with
no original tree available. All three must produce the first digest
from `lang graph STORE hash WHERE NAME`. The first digest from
`lang hash DIR NAME` covers the definition's text alone.

| Change | Expected result |
|---|---|
| Edit an attached comment on a helper reached by the opener | The creator embeds a new `sourceof open_file` digest. Its code hash must change before cache lookup. The opener's code hash and ordinary `prog` value stay the same. |
| Edit an unrelated definition | Reuse the consumer. |
| Reference self or name two functions that refer to each other through `sourceof` | Match the stored identity of each member. |
| Move the ref after launch | A running creator keeps its bound choice. Reopening an existing file uses its recorded choice. |

Reuse the [source graph algorithm](../lang/source.c) for directory
builds without a persistent store. Keep structural commits independent
of code generation. Compare clean and warm build times, peak scratch
space and emitted bytes with and without the expression. Check for
extra whole-tree passes and fixed per-definition storage even in
programs that never ask for source identity.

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
     [two-display test](running.md#sketch-on-independent-displays) uses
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
   transcripts. Use the starter disk only for first installation. Retire
   the Mac [backup-and-replace prompt](vzrun.md#9-gardenapp-by-itself)
   for updates once the runner, loader, Bedrock, Source and stored data
   compatibility checks cover the existing profile. Refuse an unsupported
   combination without replacing the disk. Preserve a custom boot choice.
   Change a child, stage and try the merged root, activate it, then boot
   the previous compatible desktop offline. Verify a note saved under
   the new desktop remains. Exercise existing version 2 and 3 slots with
   their pinned binaries. Check Mac and web launches and bare tests.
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

Defer in-place replacement that preserves live capabilities and native
code generation in Garden. [Source design](source.md)
