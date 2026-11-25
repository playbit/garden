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

## Two parallel changes

| Effort | What it delivers | How it can start today |
| --- | --- | --- |
| [Bundled compiler](../tools/sharing/bundled-compiler.md) | Garden.app builds a verified source closure offline on a clean Mac. | Exercise the existing `garden run HASH client` and release SDK with a locally installed pin. |
| [Share and Add in Home](../tools/sharing/home-share-add.md) | The author copies a published hash. The friend pastes it, confirms and plays the pinned app. | Drive the existing source service and host build path on two development profiles. Integrate the optional sign-in work at its Home entry point. |

```mermaid
flowchart LR
    A["Author chooses Share"] --> P["Source owner publishes the function hash"]
    P -->|missing objects via Garden AP| I["Recipient verifies and pins the closure"]
    H["Friend pastes hash and chooses Add"] --> I
    I --> R["Run the installed hash as a compositor client"]
    C["Compiler bundled in Garden.app"] --> R
    R --> T["Friend clicks and sees the author's colour"]
```

**Compiler.** Keep the G frontend and build on the Mac for this milestone.
Package a small arm64 macOS helper for the AArch64 freestanding cell target,
matching Clang resource headers and Garden's existing runtime objects and
linker script. Pin the newest stable upstream LLVM release at implementation
start. On 2026-11-22 that is **23.1.6**. Use one release for Clang, LLVM and
LLD. The release build and bundled SDK must agree byte for byte on Home and
the persistent counter. Keep the existing entry-point and flat-binary checks.
Measure the helper, the zip delta and a cold Clicker build. The Linux guest
can keep its current image, authority and build interface.
[Upstream release](https://github.com/llvm/llvm-project/releases/tag/llvmorg-23.1.6) · [SDK packaging](../host/macos/package.sh) · [Longer-term G2 build port](source_plan.md#g2-building-through-the-host)

**Home.** Use the source owner's existing publish, add, status and pin
semantics. Ask Home's existing host Run service to build and start the
installed hash as a client. Keep useful progress visible while waiting for a
publisher, fetching or building. Show failures with a way to retry. A
locally installed hash should open offline. Keep clipboard access tied to
the person's Copy or Paste action. The optional sign-in effort owns account
admission integration, credentials and starting the AP and QUIC roles in
the packaged system. Reuse that work and coordinate package edits. The
Home agent owns the combined clean-Mac run once its dependencies land.
[Home](home.md) · [Source transfer](source-pack.md) · [Guest AP client](../ap/guest.md)

## What already works

- The source owner transfers a function and its immutable dependencies over
  `garden link` or over the Garden AP. It verifies objects, resumes an
  interrupted inventory, pins the completed closure and can export it for
  an offline build. The two-version Pong fixture checks return values and
  cache reuse. Clicker supplies the interactive test above.
  [Link fixture](../tools/sharing/test-pong.py) · [Frame contract](source-pack.md)
- Two independently enrolled Testing accounts have fetched and run pinned
  programs through the public AP endpoint with both QUIC providers. The AP
  holds no copy for an offline publisher. An instance currently selects one
  active source topic at a time. The separate sign-in branch reports an
  ordinary Playbit account signing in from a fresh Garden.app through the
  deployed relay. The remaining test here combines that flow with Share,
  Add and the bundled compiler in the same release.
  [AP fixture](../tools/sharing/test-ap.py)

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
