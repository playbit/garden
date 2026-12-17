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

**Target.** My Mac [prepares the map ahead of time](lang_plan.md#where-to-compile)
and publishes the result to storage I authorize. I close the laptop.
RPi5-a starts that revision without a local compiler or a call to the Mac.

```mermaid
flowchart LR
    M[Authorized Mac] -->|Upload missing content| S[Retained storage]
    M -->|Publish checked result last| S
    P[RPi5-a] -->|Entry H, target and recipe| S
    S -->|Build evidence and missing bytes| P
    P -->|Verify, admit and retain locally| R[Available offline]
```

1. **Find a candidate.** A device that knows only the entry source
   hash H need not compute P first. Look up H for the requested target
   and build recipe. A caller already holding an approved exact result
   can skip discovery. The result names the [same prepared program](system.md#prepared-programs)
   used locally. Retain the result and all promised content somewhere
   reachable while the builder sleeps.
2. **Check the association.** Require local approval of the exact
   result or verifiable evidence from a builder authorized for this job.
   Cover H, the checked declaration and P, target ABI, toolchain, runtime
   and the complete selection. Check against the actual request. A
   payload hash verifies bytes. It cannot establish what source was built.
   Keep the [private cache](store.md#the-binary-cache), its authentication
   key, grants and boot choice local.
3. **Fetch only what is missing.** Try the [source transfer](source-pack.md)
   inventory pattern. Today's source protocol does not distribute builds.
   For content approved for public storage, B and length determine the
   [public Blob ID](../tools/blobid.py) by hashing the v1 descriptor with
   zero times. B itself hashes the payload. Keep private content within
   its authorized storage and access policy.
4. **Admit locally.** Verify received bytes and bindings, check the
   installed foundation and use ordinary typed admission. Retain the
   complete result before promising offline use without a compiler.
   Keep source for inspection and rebuilding. An interrupted transfer,
   stale answer, missing worker or incompatible runtime leaves the
   working selection alone. Retry or build from approved inputs.

Compare local build, remote build on demand and a prebuilt hit. Stop
the Mac before the first hit, then disconnect storage before reboot.
Start a delayed worker. Change just that worker and count transfers of
unchanged dependencies. Refuse an unapproved result even with valid
content hashes.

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
