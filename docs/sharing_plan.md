# Implementing Garden sharing

The next milestone 13 acceptance test is **paste a hash on a clean Mac and play
Clicker**. The friend receives a zip and the source hash of one G function.
Garden supplies the compiler, the other Garden supplies missing source, and
Home takes the friend from that hash to a running compositor client.
[Sharing design](sharing.md) · [Project milestones](project.md#6-milestones-after-m0)

## First acceptance test

**Open on a clean physical Mac.** The public AP now negotiates
`garden-ap/2`. Two ordinary accounts completed the Clicker run through
offline replay on a physical recipient with developer tools. The clean
macOS guest passed Gatekeeper and lacked hardware virtualization. The
remaining run needs a supported physical recipient with stock tools.
[December 2 qualification](measurements/m13-clicker-release.md#2026-12-02-post-vault-release-on-the-public-ap) · [Post-cutover rerun recipe](measurements/m13-clicker-release.md#rerun-the-open-acceptance)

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
   builds the exact function with its bundled SDK and opens Clicker. Click a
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
objects and resource blobs before pinning the program. The Mac builds the
pin with the compiler in Garden.app and starts it as a compositor client.
[Home actions](home.md#share-a-function-and-play-a-pin) · [Transfer protocol](source-pack.md)

The Home fixture exercises Share, Add and offline replay. The compiler
measurements cover a physical Mac with developer tools denied and a
tool-free macOS guest using a forwarded Garden instance. The two-account
AP fixture covers the transport. Qualify the combined Finder-to-Home
workflow on the clean physical Mac specified above.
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

## Acceptance for one account store

These are proposed milestone 13 checks for the [account sync protocol](sharing.md#account-sync-for-one-selected-store).
Start with the [owner binding fixture](kvr.md#one-selected-replica), then
unpack the same Garden.app starter disk into two fresh profiles A and B.
Sign both into one disposable account and C into another. Record durable
roots and envelope counts per destination. Use
synthetic items and inspect their cleartext only at the calling endpoint.

| Case | Exercise | Pass condition |
| --- | --- | --- |
| Packaged boot | Stage, activate and boot the combined AP, vault and replicator root through Garden.app's packaging path. Also boot saved AP-only and raw-link roots. | Each role has a distinct slot. Source sharing and the selected store both work through AP. KVR has no System capability or id-only store access. Earlier roots boot with their original role slots and ports. |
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

## The quic cell and the G replacement

Both the temporary C provider and `sys.quic.main` speak the caller's stream
interface. Keep the RFC vectors, independent echo peer, certificate rejection,
backpressure, stream cleanup and reconnect tests usable during cutover. The
native measurements already meet the memory and throughput budgets. Repeat
those checks, the two-account AP transfer, interrupted fetch and offline
relaunch on the release candidate. After qualification, retire the guest C
provider, its TLS/crypto dependencies, build rules and the AGENTS.md exception
together.
[Stream interface and cutover criteria](quic.md) · [Native measurements](measurements/quic-native.md)
