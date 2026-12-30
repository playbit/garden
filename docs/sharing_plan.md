# Implementing Garden sharing

Milestone 13 covers [running a shared function](#first-acceptance-test)
and [opening shared work](#opening-software-received-from-another-garden).
Garden supplies the compiler. A peer can supply missing source.
[Sharing design](sharing.md) · [Project milestones](project.md#6-milestones-after-m0)

## First acceptance test

**Physical Mac qualification.** On December 4 two ordinary accounts completed
the public `garden-ap/3` journey on an in-use M4 Pro Mac mini with a fresh
Garden profile. Gatekeeper opened the notarized app. The recipient recovered
an interrupted fetch, built Clicker and replayed the pin offline. A separate
build with access to Xcode, Command Line Tools, Homebrew and the network denied
produced the same binary. This satisfies the agreed M13 in-use Mac gate.
The full journey on a physical Mac with only stock tools remains untested.
The clean macOS VM could open the distribution through Gatekeeper but lacked
the hardware virtualization needed to start Garden.
[M13 release record](https://github.com/playbit/garden/pull/40) · [Stock-tools rerun recipe](measurements/m13-clicker-release.md#rerun-the-open-acceptance)

1. Build the release zip. On the author's Garden, change Clicker's on-colour
   to a distinctive value **after** packaging. Commit the edit, select
   `tests.clicker.main` in Home and choose Share. Home publishes that exact
   revision and copies its complete base58 **source hash** to the macOS clipboard.
   Keep the author online and publishing it. The AP relays between peers.
2. Give a friend that hash and the signed, notarized, stapled Garden app in
   `Garden.zip`. Use a physical Apple silicon Mac running a supported macOS
   with a fresh Garden profile, stock system tools and no developer checkout,
   external SDK, Xcode, Command Line Tools or Homebrew. Open the downloaded
   app normally through Gatekeeper. Home must work while signed out.
3. From the macOS clipboard, paste the raw hash into **Add by hash**. Show
   the hash and offer **Cancel** or **Add**. On confirmation, use the optional
   Playbit sign-in flow if the fetch needs it and resume the same request.
   Use a distinct recipient account admitted by the public Garden AP. An
   operator-provisioned profile can exercise the transport during development.
   The friend must be able to use their ordinary account through Home.
4. Show progress while Garden fetches, verifies and pins the missing source,
   builds the exact function through Source and the guest compiler and opens Clicker. Click a
   rectangle and see the author's colour and the updated “clicked” line.
   Stock Clicker runs for about four seconds. Let the friend reopen the pin.
5. Record the pasted hash, the recipient's initial cache miss, a nonzero
   verified transfer, the local build and the visible result. Disconnect the
   author, reboot the recipient offline and play that same version again.
   Adding the same hash twice should leave one pin. The recipient's existing
   source ref must still point to its original revision.

Use the same zip on the sender and recipient when qualifying the release.
The starter disk already imports `src/`, including Clicker. The sender-only
edit and a fresh binary cache exercise both the network and the compiler.
The friend's steps are Finder and Home actions. The test operator may use
the CLI to observe transfer counts and inspect pins.
[Clicker](../src/tests/clicker.g) · [Transfer status and pinned builds](running.md#share-a-program-between-two-gardens)

## Implemented paths

Home publishes the selected revision, copies its full hash and confirms a
pasted hash before adding it. It can resume after sign-in, show progress
and reopen an installed pin offline. The source owner verifies transferred
objects and blobs before pinning the program. The Mac builds the
pin with the compiler in Garden.app and starts it as a compositor client.
[Home actions](home.md#share-a-function-and-play-a-pin) · [Transfer protocol](source-pack.md)

The Home fixture exercises Share, Add and offline replay. The compiler
measurements cover a physical Mac with developer tools denied and a
tool-free macOS guest using a forwarded Garden instance. The two-account
AP fixture covers the transport. Step 2 describes the remaining stock-tools
check for the complete Finder-to-Home journey.
[Home fixture](../tools/sharing/test-home-share.py) · [Compiler measurements](measurements/bundled-compiler.md) · [AP fixture](../tools/sharing/test-ap.py)

The AP relays source from an online publisher. A first fetch needs an
available peer. An installed pin can be used after every publisher
disconnects. [Source availability](sharing.md#follow-one-hash)

## Share an editable directory

**M12–13 target.** Rasmus keeps Weather station under Projects. Anna
accepts an invitation and calls the same collection Weather under Work.
Each person can rename, move or remove their own reference independently.
Membership includes retained history and saved branches. Explain that
before inviting someone. A [branch link](home.md#3-threads) follows work
within that audience. Sending it gives no additional access.

If Weather lives inside a private filesystem, offer **Create and Share**
from a pinned revision. Use the [copy rules](file_system.md#copy) to
populate a new filesystem with fresh identities, internal links remapped
and bodies sealed for the destination. Refuse outside links before
publication. Check the selection, including stored alias bodies, before
inviting anyone. Preserve the original, its history and offline edits.
Test interrupted creation, the transfer size limit and idempotent retry.
An independent copy has no implicit merge ancestry. Defer proposals
between audiences until the base and disclosure rules are explicit.

## Share a function or namespace

**M13 target.** I send my friend a hash. It identifies public immutable
source everywhere, even in a Garden where the same symbolic name means
something else. No global index lists the objects. Project and branch
names stay local to their collection.
Publishing a function exposes its exact reachable definitions and assets.
Publishing a namespace also exposes its members and their dependencies.
Show the extent before publication. Exclude unrelated files, history,
drafts and grants. Refuse an unavailable or private dependency until its
owner explicitly makes a shareable version available.

Use the [verified transfer](source-pack.md) as the function control.
Test namespace roots separately. The recipient can inspect a read-only
snapshot without merging it into their own project. Editing starts a
copy-on-write branch in their project. Only changed definitions and
their dependents need new source identities. Branch names belong to
the recipient's collection.
Anyone with a public node's hash can read it. Both parties can keep the
original by hash. Initial retrieval still needs a provider
and offline use needs retained objects and assets. Sharing an editable
[project](source_plan.md#versioned-project-directories) instead uses
filesystem membership for ongoing collaboration. Check
[independent history](file_system_plan.md#sharing-one-directory) with a
recipient who has no other part of the author's Garden.

Test a recipient with a conflicting local name. Retain the selection,
disconnect the author, reboot, edit one definition and verify that the
original still opens and the recipient's existing binding never moved.
Check exactly which objects crossed the link. In
[Weather station](source_plan.md#acceptance-and-retirement), sharing
`display.main` includes the icon and `FOO` but omits the unused definition.
Sharing `display` includes that member too. Neither carries the private
sibling. Drop the sender's project and rebuild from the recipient's pins.
Qualify namespace transfer separately from the existing program pack.

[Weather station](running.md#build-weather-station) checks both transfers
on the development peer link with a disposable public Blob origin. A
separate constant transfer keeps the exact `ACCENT` behind `HIGHLIGHT`
and excludes the remaining private entry. The test covers flat namespaces.
Directory collaboration and Home selection are separate work.

## After paste works

Deliver `https://garden.playbit.app/s#HASH` as a macOS universal link. Configure
the app entitlement and the domain association, then route both cold launch
and an already-running Garden into the same Add confirmation. Check Cancel,
sign-in/resume and successful launch with an actual link delivered to a
friend. The raw hash remains usable from the clipboard.

Published symbols, boot by a system root and range-readable blobs have their
own acceptance criteria.
[Source milestones](source_plan.md#sharing-and-boot-from-a-source-root) · [Blobs](blobs.md)

## Opening software received from another Garden

I receive **Sunday Morning**, a composition made with Music Box. I open
it, change a note and save my copy. Tomorrow I can open it offline and
choose **Show Source**. I never had to find Music Box separately.

**Design.** On explicit open, look for the exact entry locally and
[obtain missing objects](sharing.md#follow-one-hash) from an available
publisher. Show progress and allow cancellation. If the publisher is
unavailable, keep the file and offer retry. Never substitute the latest
version. A program link selects an entry. A file adds saved state. An
invitation can instead supply access to live work.

- **Try** can use on-demand assets. Explain when reopening needs a peer.
- **Keep** is the default when I save my own copy. Retain the verified
  source closure and required assets using one installed pin per distinct
  opener hash on this Garden. Finish retention before promising offline
  use. A file copy cannot transfer the local pin to another Garden.
  Deleting a shortcut or drawing leaves the pin intact for other files.

**Two-Garden acceptance.** Build the recipient's image and Home first.
Write Music Box afterward. Send a composition and make its exact opener
available. Start with neither the opener nor its binary on the recipient.
Use the [ordinary launcher](source_plan.md#preparing-the-selected-function)
without an edited boot recipe, source import into the recipient's main
or host build. Verify a visible first frame and an edit. Keep a private
copy, move the author's ref, disconnect the author and restart the
recipient with a cold executable cache. Reopen the saved edit. **Show
Source** and **Open** must still select the same function. Repeat warm.

## Reusing a build from another machine

**Target.** I choose **Deploy to Lobby** on my Mac. It has
[prepared the map](lang_plan.md#where-to-compile) for the Pi. I close
the laptop. Lobby can receive the exact result without a compiler, a
build service or a search for the right binary.

```mermaid
flowchart LR
    M[Mac] -->|Retain missing content first| S[Authorized storage]
    M -->|Publish entry H and exact result reference| D[Deployment]
    D -->|Reviewed revision and result| P[Lobby]
    S -->|Result and missing bytes| P
    P -->|Verify and retain locally| R[Offline start and return]
```

**Send the choice you already have.** A deployment, a remote start
and prefilled media can all carry a reference to an immutable
[build result](system.md#prepared-programs). Publish it after the
promised dependencies are reachable. The receiving machine makes
its own live references. Keep serving source links by H so someone
receiving a game can inspect it or build it for another target.

**Treat a shared binary cache as optional.** Deployment of a selected
result needs no searchable index. Given H alone, prefer local preparation
where available. [Measure the new backend](lang_plan.md#where-to-compile)
before investing in automatic discovery or background builds. If useful,
an explicit preparation request can consult an approved builder's
collection by H, target and recipe. A compiler-free reader need not derive P first.
Several builders can offer different valid results. There is no global
winner. Dropping a listing must leave running, installed and rollback
choices intact. Once a particular result is approved, an unavailable
copy calls for retry or a new decision. Never silently substitute a
different build of H.

**Check who vouches for the build.** Check H, entry declaration, P,
target ABI, toolchain, recipe, runtime and the [complete selection](system.md#retaining-a-selection)
against the request. Carry the ordered rows, kinds and direct indexes
with their exact digests. The receiver can reuse every image and still
need to check a different graph. Keep local handles and grants on the
receiving instance. The owner can retain approval of an exact result received
through an authenticated operation. For later independent recipients,
try evidence from an authorized builder using [Space authority](spaces.md#membership-and-removal).
A byte digest alone cannot establish the source association. Permission
to read inputs, vouch for a result, deploy and start are independent.
Keep the installation key and [approval](system.md#approving-a-system-on-one-instance)
local. A Mac can send one checked selection to two Pis. Each Pi verifies
the result and makes its own choice of recipient and resources. Transfer
no tag or live grant from the builder. Test reopening both choices
offline after eviction of compiler rows. A restored volume under a
different key requires a new local decision before privileged use.

**Fetch missing content.** Apply the [inventory idea](source-pack.md#inventory-limits)
to the selected dependencies. Transfer missing executable bytes as [blobs](blobs.md)
outside the source pack. Verify each complete executable against B.
Reuse installed runtimes and assets by verified identity. The
[revision layout study](shared-code.md#reuse-between-revisions)
leaves the transfer format unchanged. For public content, B and
length determine the [v1 Blob ID](../tools/blobid.py)
using zero times. Private builds inherit the inputs' restrictions.
The current public provider exposes the bytes. Keep drafts local by
default and use [private storage](file_system.md#what-leaves-an-endpoint)
or an authorized direct transfer for private work.

**Start locally.** Verify the actual bytes, bindings, platform and
argument contract. Apply ordinary admission and local grants. Retain
the complete selection before promising offline use. Inspecting and
rebuilding source require their own retention. Only the [installed
owner](source_plan.md#choosing-a-system-build) can change the boot choice.

### Two installation experiment

The [offscreen fixture](../tools/share-study/README.md) runs this sequence
on independent Garden disks using ordinary public blobs and an operator
standing in for the approved handoff. [Measurements](measurements/shared-prepared.md)
cover the cost of a changed leaf and two exact results for one source.

**Next check.** Open both results concurrently on one receiver using
[selection-local admission](source_plan.md#retiring-the-executable-catalog).
The entry bytes, all P values and toolchain agree. Verify each worker's
actual digest since both can return the same answer. Change just one
index under the original approval and require refusal before admission.
Collect, stop the sender and storage, reopen locally without compiler
rows and start a delayed export. Release one choice and
repeat on the survivor. Interrupt an update and refuse an incomplete
or stale choice without disturbing either running version.

Bind approval to the checked direct indexes as well as the images.
Keep [transfer hints](measurements/prepared-programs.md) such as lengths
separate from that decision. Check required range chunks before claiming
full offline availability. Reaching Home with descriptors alone proves
only that the desktop started.

## Two people drawing together

The first [shared session](project.md#the-vision) should let a friend
join a drawing already in progress. Sharing a program gives someone
its source. An invitation also connects them to this drawing. Keep
those actions separate even when they resolve to the same source hash.
Start with [two local drawings](sessions_plan.md#smallest-useful-steps-and-checks)
and [offline reopening](#opening-software-received-from-another-garden).
An invitation may select a different function that joins a live drawing
with no access to the owner's file.

**Implemented locally.** The [Sketch fixture](running.md#sketch-with-two-local-views)
hosts a desktop for two separately started clients. A G service owns
one ordered history. Keep [the graphical test](../tests/sketch.py) and
[the stream test](../src/tests/sketch_stream.g) as coverage for late
join, simultaneous edits, a slow reader, replacement, leave and rejoin.
The two names, second tile, join and replacement controls belong in
the demonstration.

1. **Share program.** [Standalone Sketch](running.md#sketch) takes a
   [window connection](scene.md#a-supplied-window) through today's desktop
   grants. Its [entry](../src/sketch.g) starts a private drawing and calls
   the view in the same cell. The [pin test](../tools/sharing/test-sketch.py)
   opens the [entry hash](source_plan.md#launching-an-unfamiliar-program)
   offline in Home. The graphical test checks independent sheets, input
   after resize and replacing one window while the other keeps its drawing.
2. **Keep a drawing across replacements.** Open a named drawing with
   one G owner for its resolved FileRef. Exercise the same
   view with a subscription to this drawing. Replace either client
   through its ordinary launcher. Draw in the second client during the
   gap. Verify a fresh scene and pen, the complete drawing exactly once
   and an uninterrupted second client. Keep replay and live delivery
   on one ordered stream per subscriber. Repeat across a [display
   fault](system.md#one-desktop-recovery) with independent displays.
3. **Draw on an isolated LAN.** After the [two strangers test](spaces.md#acceptance-test-for-two-strangers),
   use the same preinstalled revision of Sketch on both hosts. Pair for
   this session only. Each Garden supplies its own window. Only drawing
   traffic crosses the link. Draw before and after joining and check
   both histories. Declining leaves the drawing private. This requires
   neither an account nor a filesystem grant.
4. **Invite by link.** Draw first, then issue an invitation.
   Open it in another Garden. Resolve the session's exact joining
   revision, fetch and build it there and supply a local window and an
   authorized session connection. [Sketch obtains the subscription](system.md#supply-an-unfamiliar-resource).
   Home and the invitation mechanism need no knowledge of strokes.
   Keep the leader online. Use two accounts to exercise today's AP
   source fetch. Installing a program alone cannot join a drawing.
5. **Add a brush.** [Try it privately while June draws](sessions_plan.md#change-sketch-while-june-draws).
   Adopt the selected code with the latest live strokes. Keep the
   trial marks private. Let each Garden [replace its view](system.md#replace-a-view)
   or keep a compatible client. Leave, rejoin and check both histories.

```mermaid
sequenceDiagram
  participant A as Leader
  participant D as Drawing service
  participant B as Friend
  A->>D: Draw first line
  A->>B: Invite to this drawing at revision A
  B->>D: Join
  D-->>B: Recorded strokes and live edits in order
  B->>D: Draw a second line
  D-->>A: Second line
  A->>D: Adopt B with both lines
  A->>B: Offer revision B with a new brush
  B->>D: Accept and rejoin from the replacement client
  D-->>B: Both lines
```

Automatic reload in the first trial is limited to session resources
and the participant's own window. Keep session state separate from
personal app data. The inviter cannot choose a local storage label.
Test an unavailable revision, a failed build and a request for private
files. Keep the working client during preparation and refuse additional
access by default. Later, offer an **Ask before reloading** switch,
off by default. Leave session policy with the supervising G program.

For this trial, invite from an owner of a named drawing. A standalone
window grants no right to publish. Defer inviting from a temporary
sheet until the person can choose where to save it.

## Acceptance for one account store

These are proposed milestone 13 checks for the [account sync protocol](sharing.md#account-sync-for-one-selected-store).
Start with the [owner binding fixture](kvr.md#one-selected-replica), then
unpack the same Garden.app starter disk into two fresh profiles A and B.
Sign both into one disposable account and C into another. Record durable
roots and envelope counts per destination. Use
synthetic items and inspect their cleartext only at the calling endpoint.

| Case | Exercise | Pass condition |
| --- | --- | --- |
| Packaged boot | Stage, activate and boot the combined AP, vault and replicator root through Garden.app's packaging path. Also boot saved AP-only and raw-link roots. | Each role has a distinct slot. Source sharing and the selected store both work through AP. KVR has no Instance capability or id-only store access. Earlier roots boot with their original role slots and ports. |
| A and B select the same logical store | Check A and B have identical starter disk identities. Start B with an empty account tree. On A mark a data item and a signing key. Commit another item during the first pull. | Distinct AP peer IDs elect one leader. Each independently created tree has a persistent replica ID. B reads both data items and signs a challenge verifiable with the original public key. Both durable roots agree. A repeated pull applies zero leaves. |
| Another account | In the test fixture give C the topic and the disposable store's transport secret. Join C first, then A. Send a correctly tagged, directed store frame from C, whose real AP membership names the other account. Join B and write a fresh marked item on A while C stays. Separately give C a saved ciphertext row. | Verify the fixture tag independently. A never selects C even when it is the only candidate. Neither A nor B sends inventory, hints or rows to C or applies C's frame. B receives the new item while C is present. C cannot open the supplied row. |
| Local-only item and unselected tree | Put an unmarked item on A. Put a sentinel in another root-0 tree present on both disks. Try opening that tree over the selected session. | The item works only on A. Neither it nor its name enters the selected inventory. The other store gets no hint or successful open, and B's sentinel tree keeps its original root. The vault refuses an account mark while signed out or in the account compartment. |
| Disconnect and rejoin | Disconnect only B with an owner batch pending on A. Keep A's subscription alive and release the old ACK during B's rejoin. Repeat with a full relay restart and concurrent offline edits, including a tombstone. | A retires the old endpoint and sends a fresh HELLO for B's new peer ID. The old ACK cannot complete a new request. Both pulls run without a new write. Disjoint edits survive, the shared row has the same clock/hash winner, and both durable roots include the tombstone. |
| Compartment quota | With one free item slot, A and B each put a different marked item offline. Rejoin, then forget A's item on A. Repeat with disjoint values that together exceed the byte limit. | Both successful offline writes remain on their originating disks. Both sides report incomplete sync with `Full` and stay within quota. They wait without a reconnect loop. The forget propagates, B's item fits on A, and both durable roots agree. |
| Receiver power loss | Pause B's flush after its final APPLY ACK. Cut B's power before the flush. Repeat, this time letting both peers report the matching durable root before signing A out and cutting B's power. | In the first run the item is still pending on A and catch-up can retry. In the second B reboots with the item readable and the signing key usable. |
| Sign-out | With a batch pending, sign A out offline. Reboot A, try a late batch or retry, then sign into C's account. Finally sign A back into the original account. | Before re-enrollment A has no old replica and cannot open a saved row. Its local-only item survives. B can still read and use every previously synced item with its original clocks and root. No tombstone was sent. The replacement account receives no old row. Re-enrollment fetches a fresh replica from B. |

Vault step 5 also checks that a client cannot derive the tier key and that
the production authority retains only a public verifier as key material.
[Authority gate](sharing.md#sign-out-and-the-authority-gate) ·
[Vault acceptance](vault_plan.md#5-add-the-account-tier-and-sync)

## QUIC release qualification

Repeat the RFC vectors, independent quic-go peer, bulk and four-connection
memory checks on the candidate. With the same provider, exercise two-account
source sharing, an interrupted fetch, offline relaunch and an interrupted
retained upload followed by a signed-out HTTP/3 read.
[Stream interface and budgets](quic.md) · [Native measurements](measurements/quic-native.md)
