# Implementing the source graph and boot by hash

**Next in G4** — [move the remaining desktop launches to their callers](#remaining-work)
(step 5c). Keep the packaged desktop runnable until the switch in step 7.
[Source and boot contracts](source.md) · [Composition in G](system.md)

In parallel, [save unfinished work](#structural-commits) and keep using
[Sketch](running.md#sketch) on the current desktop.

## Where it stands

| Shipped | Contract and evidence |
|---|---|
| S1–S3 | [Init and roles](source.md#8-init-and-the-root-function), [binary cache](store.md#the-binary-cache), [staged boot and fallback](store.md#the-boot-space) |
| L1–L3 including L3b and L3c | [Namespaces](source.md#2-the-language-namespaces-and-files), [identity](source.md#3-identity-text-code-and-source-hashes), [graph](source.md#4-the-graph) |
| L4–L5, G1 | [Merge](source.md#5-history-sync-and-merge), [app index](source.md#11-apps-what-a-person-or-an-agent-can-pick), [Source operations](source.md#6-the-operations), [Mac acceptance](source.md#12-acceptance-and-open-questions) |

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

The compiler can [read a retired namespaced declaration](source.md#when-the-language-changes)
and check the merged tree. An unfinished session keeps its original base.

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

**Next for milestone 12.** [Save the game, update Garden, run Sketch](source.md#structural-commits).
Use one disposable development profile. Draw a stroke, commit a type
error in an unrelated game, merge a reviewed release and restart.
Reopen Sketch at the same label with the drawing intact. Find the
error at the saved revision, fix it and run the game. Preserve a live
cell and the active boot selection throughout the source update.

1. **Separate discovery from commit.** Browse declarations at one
   revision. Let the launcher request a checked target when needed.
   Keep healthy entries usable beside a broken one. Show its name and
   diagnostic without a stale hash. Cover two records for one program,
   a target other than `main`, another schema and an unlisted program.
   Exercise CLI and MCP listing and launch across a moving ref.
   Compare cold and repeated listings with the [index](source.md#11-apps-what-a-person-or-an-agent-can-pick).
   Rechecking every record on every listing was [expensive](measurements/source-commit.md).
   Try ordinary Source queries and launcher-owned presentation first.
   Let Home choose what to show and ordinary G launchers supply arguments.
   Retire the compiler's special `App` handling
   only once its consumers have a simpler replacement.
2. **Remove work from ref advancement.** With discovery independent,
   remove eager index writes, repair and index limits from the commit
   path. Preserve the [store contract](store.md) and sharing's use of
   the same scratch memory. Remove semantic checks from commit, merge
   and fast-forward together. Update the [operations](source.md#6-the-operations),
   language reference, run guide and tests in that change. After removal
   of `std.mailbox.open`, merge the personal caller and require `E007`
   on check. A competing edit still gives status 3. Repeat across sync
   with two current readers and test refusal by an older reader.
3. **Expose source identity independently.** When a named definition
   fails to type-check, reuse the source hash in the graph listing.
   Exercise a broken shared dependency, an unaffected program and an
   older pin. Keep sharing editable history separate from publishing
   a runnable program.
4. **Then measure named builds.** Compare loading a whole tree with
   resolving the selected name once and using the existing
   [closure reader](../lang/share.c) for local and pinned source.
   Verify identical bindings, diagnostics and output before combining paths.

### Bringing a draft forward

First try ordinary commit and merge under the new rule. A draft adds
`fn title -> str = sheet.COLOR` on an integer base. The new head defines
a string. The intermediate commit can keep the type error and the merge
can resolve it without retyping. No refresh command is needed for this.

For a real conflict, change 7 to 8 in the draft and to 9 on the head.
Resolve to 11, restart and commit. Check both parents, a second head
move and preservation on refusal. Retrying against the unchanged base
can repeat the same conflict forever. Keep the existing merge session.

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
   protocol. Then launch [standalone Sketch](running.md#sketch)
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

## Finding programs

**Milestones 12–13.** [Open a program or a drawing](home.md#opening-work-and-programs)
without registering an application. A namespace's `main` is its default.
Allow explicit selection of another entry such as `paint.open`.
Resolve a moving name once, hold the chosen revision through launch
and [supply the argument in G](system.md#what-a-program-needs).

1. **Browse definitions.** Separate matching names from finding their
   callers. [Home](../src/sys/home/real.g) currently asks for every
   caller of every `main` and discards those lines. Try showing a
   namespace's default entry in its parent listing. Measure cold and
   repeated browsing in the guest. Keep reference search for inspection.
2. **Retire the special `App` type.** After decoupling discovery from
   commit, serve CLI and MCP from ordinary source queries. Check only
   the chosen target. Keep broken entries inspectable, multiple ways
   to open one function and explicit non-`main` choices. Remove the
   record adapter, advertisements and dedicated operation together.
   Read historical declarations as ordinary G. Preserve comment
   attachment and compare entry source hashes, code hashes and emitted C.
3. **Inspect without building.** List installed pins by stored identity
   and name without checking every program in [the list](../lang/share.c).
   Keep object validation and full checks at use. A broken pin must not
   hide the others. For running cells prefer the entry source hash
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
     ordinary G launches. Packaged clients and `garden start … client`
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
