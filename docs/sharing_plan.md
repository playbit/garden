# Implementing Garden sharing

The next milestone 13 acceptance test is **paste a hash on a clean Mac and play
Clicker**. The friend receives a zip and the source hash of one G function.
Garden supplies the compiler, the other Garden supplies missing source, and
Home takes the friend from that hash to a running compositor client.
[Sharing design](sharing.md) · [Project milestones](project.md#6-milestones-after-m0)

## First acceptance test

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

Later milestones cover per-store subscriptions, live records and snapshot
catch-up through KV merge. Exercise subscription during a write, duplicates,
gaps and concurrent offline edits, then compare final roots on reconnect.
Published symbols, boot by a system root and range-readable blobs have their
own acceptance criteria.
[Source milestones](source_plan.md#sharing-and-boot-from-a-source-root) · [Blobs](blobs.md)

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
