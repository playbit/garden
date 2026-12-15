# Composing a Garden in G

Imagine editing the function your Garden boots.

- **A desktop.** Start a clipboard, a display owner and two apps. Replace
  Home with your own shell by changing one program argument. If the display
  owner faults, keep the clipboard and reconnect the graphical programs.
- **A game.** Give the game the display and input directly. There is no
  shell to start. Confirm this boot when the game presents its first frame.
- **A server.** Start a worker with a store and a listening endpoint.
  Confirm when it can accept requests. The system never opens a GPU stream.

System composition should be ordinary G programming. The same functions,
program values, Channels and capabilities that build an app build a system.
Here are three possible root bodies in pseudocode. Each helper belongs to
the program that uses it. The examples sketch the [G4 target](source_plan.md#g4-the-root-function-in-the-language).
[Today's boot protocol](source.md#8-init-and-the-root-function) is different.

```text
desktop
  let clipboard = start_clipboard grants.clipboard
  let apps = [prog my.shell.main, prog my.editor.main]
  supervise_display grants.devices clipboard (prog my.display.main) apps

game
  let game = start_game grants.devices (prog my.game.main)
  try recv game.first_frame
  confirm_boot
  try await game.child

server
  let server = start_server grants.store grants.listener (prog my.web.main)
  try recv server.listening
  confirm_boot
  try await server.child
```

For example, `start_game` creates a typed Channel, passes the reader to
`spawn prog` and sends the game its devices and the writer for the reply.
The caller keeps the Cell and the reply reader. The game decides when to
reply. The runtime's `CELL_READY` means the entry can run. It says nothing
about a frame, a listener or any other useful result.

The [hosting plan](machines_plan.md#managing-an-instance) calls for
the same root to boot locally and remotely. A server can omit the agent
gateway. The host should still be able to start the VM and report its
state. Only the server knows when it can accept requests.

## Who chooses what runs

1. **Bedrock** selects a [boot slot](store.md#the-boot-space), runs its
   pinned Bedrock and starts the trusted first cell with the initial
   capabilities. It enforces rights, resource limits and object lifetimes.
2. **A small trusted G program** takes the place of C init. It keeps the
   Instance management rights and writable boot Space. The latter can
   replace Bedrock itself. It resolves the selected root against the
   checked build, starts it with explicit grants and records confirmation
   or handles failure. The installed system sets the ceiling on those
   grants. Changing the selected root cannot raise it.
3. **The selected G root** is the person's configuration. Its source hash
   identifies a function and its dependencies. It decides what to start,
   which of its grants to share and how to react when a child ends. A
   program reference identifies code. Possessing it grants no devices,
   management rights or access to another program's data.

Keep the first cell small by separating the work it must authorize from
the choices an ordinary program can make. For example, the desktop can
choose to run Source. Only the verified recipient may receive the
[private compiler endpoint](source-build.md#the-private-compiler-endpoint).
Deliver restricted grants straight from their owner to the final holder.
Apply the same rule to gateway management, vault access and the native
clipboard. Preserve offline and restricted boots. A name or a record field
cannot authorize any of these operations.

The desktop's current [`Services` exchange](../src/sys/desktop/root.g)
is a transition. Freeze its list of roles. A new shell, app or service
should require edits only to the programs that use it. Keep build and
cache operations reusable separately from desktop wiring.

## Booting a staged system offline

**A successful stage leaves everything needed for offline startup on the
instance.** Stage the [headless example](../tests/fixtures/bootstrap/offline/system.g),
disconnect the build port and network, then cold boot. The selected root
starts a [child](../tests/fixtures/bootstrap/offline/child.g) and checks that it replies
with 7. The root sends readiness and exits immediately.

```mermaid
sequenceDiagram
  participant B as Bedrock
  participant F as Trusted G first cell
  participant K as Binary cache
  participant R as Selected root
  participant C as Child
  B->>F: Inline first cell, selected slot and initial grants
  F->>K: Look up the slot's executable digests
  K-->>F: Checked entries naming private Spaces
  F->>B: Publish verified G images in the program catalog
  F->>B: Drop the initial grant reader
  F->>R: Start #system with a reader holding the readiness writer
  R->>C: Spawn program with report writer
  C-->>R: 7
  par Observe both
    R-->>F: Ready
  and
    B-->>F: Cell completion
  end
  opt Ready on eligible current with unchanged header
    F->>B: Commit current and good together with zero attempts
  end
```

### Resolve at stage time

Staging can use Source, the compiler and the network. Resolve the root's
dependencies, verify provenance and make the startup assets available
locally. Write trial only after its dependencies are durable. The
[version 3 slot](store.md#the-boot-space) already binds the source hash,
Bedrock and first-cell digests and up to sixteen code and executable
hash pairs, root first. Keep the listed binaries reachable through
collection. Old slots boot their own Bedrock and first cell.

On boot, Bedrock selects and checks the slot and starts its inline first
cell. The first cell reads that exact list. Publish the G programs so
ordinary `spawn prog` can find them. Preserve the separate checks for C
content leaves. The root decides which programs run. A missing or corrupt
required image fails the boot. Calling the build resolver here would make
even a cache hit depend on a running compiler service.

### Use the existing storage

Keep the first cell and its dependencies free of G `persist` declarations.
Its [binary cache](store.md#the-binary-cache) occupies root 0 of the
default store as a plain key-value map. The G persistent root loader
expects a tree and refuses that populated map before `main`. Keep the
checked map reader. Look up an executable by its byte digest, validate
its entry and read the private Space through the owning store. Check
length and digest. For G programs, also check the trailer against the
expected code and startup type and verify required assets before use.

Preserve both identities derived from `/garden/_build/apps/init.bin` by
[`boot_root_cells`](../bedrock/main.c). The heap also holds the
[original vault label and pending retirement](store.md#the-vaults-root).
Keep those records intact across an upgrade and a return to an older
system. The headless boot needs no new persistent state.

The [G bootstrap](../src/sys/bootstrap.g) uses one immutable Memory
object per executable. It verifies each C content leaf by digest and
drops it without publishing a program or granting service access.
For each G image it checks the trailer and the required public blobs
against the boot catalog. It publishes while still the sole holder with
READ and DUPLICATE. The catalog retains a reference and each new child
checks its expected boot type on spawn. For the root, independent start
borrows the same Memory with READ. The public asset catalog can serve both
calls. A private asset table requires a sole holder and cannot be shared
this way. [Copy and retention measurements](measurements/g4-install.md)

The fixed closure needs no eviction pool or inspection of capabilities.
Managed C init still makes the separate copy in
[`publish_object`](../apps/init.c) so catalog references cannot pin
objects that dynamic collection needs to evict.

### Two handoffs and one confirmation

Bedrock sends initial grants as ordinary typed messages. Tag each
attachment at the sender, including the Instance with its optional
second grant, ports and the boot Space. Preserve order and rights.
The selected-slot message ends this initial sequence on a source boot.
The first cell can use `recv` without interpreting untagged handles or
waiting for a quiet interval.

Staging selects the manifest’s G first cell for the structural boot
type `type Startup = rec ready wchan int`. The first cell checks the
same type in the root trailer. It starts `#system` with its own data,
a 64 MiB budget and a reader prefilled with this record. It keeps the
reply reader and owning Cell. The root sends 1 after its first useful
result. The earlier `endpoint int` handshake still selects C init.

Readiness and completion can arrive in either order. If completion wins,
poll the buffered reply once more to take an accepted message even after
immediate exit. Never wait for a writer that could have moved to another
cell. Only a readiness reply allows confirmation.

Bedrock sets `SYS_BOOT_WORDS_PROMOTE` on automatic selection of an
unconfirmed current. Selection by hash never promotes. The first cell
keeps the sole boot writer and compares the SHA-256 of the complete
1,280-byte current header with the one read before launch. This covers
the build binding, including both inline digests and the program list.
It clears attempts and writes two identical blocks in one synchronous
commit. On failure it exits and releases the writer. Bedrock can
[retry and recover](source.md#9-the-binary-cache-boot-and-the-way-back)
the previous good build even if both have the same source hash.
[Recovery measurements](measurements/g4-confirm.md)

Supervise the root with its Cell. With the complete catalog installed
and no further consumers, the [offline first cell](../src/sys/bootstrap.g)
drops its initial grant reader. It takes the pair once with `endpoint`
and drops the unused writer at entry. The last drop lets Bedrock
release queued exit reports and stop sending
instance-wide exits. [Worker churn measurements](measurements/g4-worker-churn.md)

A managed system must keep servicing that endpoint while it needs
program requests or global lifecycle reports. Keep building, staging,
collection and label management separately callable by authorized code.
The offline boot path needs none of those services running.

## What a program needs

**Design target.** The caller supplies the arguments. A resource is an
ordinary value. A provider is a function that constructs one. The
capabilities the caller supplies determine what the recipient can do
with the resource.

Imagine opening a photo in an editor. From Home, I pick a photo.
From Files, I select the photo first and choose **Open with**. Another
program can open the editor with an image it already holds. All three
callers supply the same kind of argument.

| Argument | How a caller might supply it |
|---|---|
| Window | Open a connection to the local compositor. |
| Image | Give access to the selected image with the approved rights. |
| Optional clipboard | Open a connection if allowed, otherwise supply `None`. |

Only ask for choices still missing. The CLI can accept those choices
explicitly. An unattended launch reports an unsatisfied requirement.
If the editor needs to ask for another file later, its caller could
give it a connection to a file chooser. That lets the person select
another file without giving the editor the whole directory.

There are examples of both sides today.
[`std.fs.subtree`](../src/std/fs.g) opens a scoped session that a
caller can move to a client. [`std.ui.windowon`](../src/std/ui.g)
turns two supplied scene endpoints into a window inside the client.
The caller can pass a connection and leave local setup to the receiver.

### Supply an unfamiliar resource

A separately built program takes no argument or one owned value that
can cross the cell boundary. A worker might take just a writer. Here
is a drawing client in the proposed [direct form](lang_plan.md#program-entry-parameters).

```g
type Resources = rec
  window Window,
  drawing Drawing,
  audio opt AudioOutput

fn main resources Resources = {
  run resources
}
```

Sketch defines `Drawing`. It can be a writer for edits and a reader
for strokes. Home has never seen it. How can a friend run Sketch from
a hash?

Share a G entry that needs only a window. It starts a drawing service,
opens a subscription and supplies the client with both connections.
The [source graph](source.md#sharing-source-by-hash) brings the provider
along because the entry calls it. The supervisor keeps the ability to
open new subscriptions. The client receives just its own subscription.
For [two people drawing together](sharing_plan.md#two-people-drawing-together),
the joining program connects to the existing drawing instead.

```mermaid
flowchart LR
  H["Home"] -->|Window connection| S["Sketch supervisor"]
  S -->|Subscribe client| D["Drawing service"]
  S -->|Window, drawing and no audio| C["Sketch client"]
  C <-->|Strokes| D
```

Keep the service alive while replacing a client. A new client needs
fresh endpoints. A provider can create a resource, reopen it or connect
to a running service. It needs only the authority supplied by its caller.
Code fetched with the program runs under those grants. It cannot install
itself as a provider inside Home.

### Bind a shared program

An ordinary G caller constructs a typed value directly. For an entry
unknown when the launcher was built, try the following rules in the
[Source experiment](source_plan.md#launching-an-unfamiliar-program).

1. **Resolve the entry.** Follow the exact source hash to its parameter
   and reachable types. An [app index entry](source.md#11-apps-what-a-person-or-an-agent-can-pick)
   points to the function. A recipient of the function alone may never
   see that entry. Keep display metadata in the index and avoid a second
   list of requirements there.
2. **Offer choices.** Start with a few provider functions in the
   desktop. Try recognizing known protocols by the exact source hash
   of their declared type. Field names help explain the choice. A
   match identifies a possible provider and grants no access. Treat a
   connection as a whole. If the launcher cannot supply a `Drawing`,
   ask for an explicit binding or explain what is missing. Assembling
   two unrelated Channels of the right types would be a mistake.
3. **Choose where to run.** Keep [placement](machines_plan.md#22-choosing-a-machine-is-a-service)
   constraints such as GPU memory with the run. Construct the grants
   where the program runs. Local transferability implies nothing about
   transfer between machines.
4. **Start or replace.** Run the exact revision selected. Check
   the executable interface and actual attachment rights. Two directory
   fields might have identical layouts while one should receive read
   access to training data and the other write access to results.
   Each provider must enforce the selected scope and rights.

Remember choices such as a [file reference](file_system.md) and access
mode. Reopen the file through an authorized provider on the next run.
The old program owns the handles it received. Reuse a private choice
only within the person's approved update policy. If access has expired
or the binding is ambiguous, resolve the choice again.
Never silently substitute another file, reuse a private grant by field
position or expand access on reload.

Keep ordinary configuration in the same value. Use `opt` for an
optional resource. Reject a launch with an unsatisfied required binding.
Keep the choice of protocols, providers and defaults in G. A custom
desktop can choose its own. Bedrock needs no inventory of services
and programs need no global provider registry.

## Two ways to start a program

Use [ordinary spawn](lang.md#cells) whenever the child can share the
parent's budget and be named beneath it. The parent selects the program,
name, bindings and typed boot endpoint. The same rules apply inside an
app and inside a root. Preserve both prefilled Channels and sending after
spawn. A refused spawn can drop the moved endpoint. Some startup failures
end the spawner.

An independently funded app needs a starter with authority over its
budget and data. Keep the existing [independent start](source.md#8-init-and-the-root-function)
contract. The starter supplies the checked binary, heap and default store,
descendant key, limits and boot grants. Grants move on success. A refusal
leaves them with the starter. Replace a running app by its incarnation
and wait for the old writer to end before reusing its data.

These starts can print the same name. Spawning `home` under `#system`
reopens that child table. Starting an independent app labelled
`#system.home` selects different data. Preserve the chain across updates,
recovery and rollback. Never use the printed name to reconstruct it.

## Who owns the boot endpoint

**G4 decision.** A program owns the arguments its caller gave it. A
Channel end passed at startup follows the same rules as one received
later. The runtime registers it before global initializers run so early
messages have a destination. Once the program takes it, the runtime
keeps no extra owner.

For example, a worker passes its only request reader to a helper.
The helper takes a batch and drops the reader. The parent can observe
closure while the worker computes. It keeps the Cell to learn how the
worker finished.

```mermaid
sequenceDiagram
  participant P as Parent
  participant Q as Request Channel
  participant W as Worker
  participant H as Helper in worker
  P->>W: Start with the only request reader
  W->>H: Move the reader
  H->>Q: Drop the last reader
  P->>Q: Send another request
  Q-->>P: false
  W->>W: Finish computing
  W-->>P: Cell completion
```

Today a reader can deliver a startup record containing grants and a reply
writer. A child that only reports a result can start with just the
writer. Keep genuine duplex protocols working. A program that wants
multiple users takes its endpoint once and passes or clones the handles.
The [Cell plan](cells_plan.md#24-take-the-boot-endpoint-once) gives the
transition and the checks for existing programs.

### One message for an app's service grants

For an ordinary app with clipboard or vault access,
[`program_boot`](../apps/init.c) queues one [`std.start.Grants`](../src/std/start.g)
before start. Each optional connection has a writer and a reader, in
scene, clipboard, vault order. All three use six of the eight
[attachment slots](../cell/sys.h). Only the scene ends carry DUPLICATE
and TRANSFER. Init marks the envelope with `SYS_CELL_GRANTS` and gives
the app RECV alone. A scene-only start still gets its Channel directly.

```mermaid
sequenceDiagram
  participant I as Init
  participant Q as Marked reader
  participant V as Vault opener
  participant C as Clipboard opener
  I->>Q: One record with three pairs
  V->>Q: Take reader and wait in select
  C->>C: Wait for the shared read
  Q-->>V: Grants
  V->>V: Store grants
  V-->>C: Close waiting Channel
  V->>V: Take vault pair
  C->>C: Take clipboard pair and clone scene ends
```

Either opener can go first. A single receive case can park before the
scheduler brings the queued message into G. Both waits use `select`,
which stays pending if the caller is cancelled. The first reader
stores the record before waking the others. Each opener takes its pair
once. The window can still take the scene after the clipboard opens.

A refused start leaves the caller's scene end intact. A retry can reuse
the prepared envelope. On abandonment, dropping it closes the session
ends. The [clipboard](clipboard.md) returns its slot after retiring the
reader. Init holds the [vault](vault.md) peer until it can publish the
started incarnation, then orders retirement before the next grant.

Home's control protocol, the first cell's initial grants and the
desktop's `Services` exchange have separate recipients and lifetimes.

## One desktop recovery

Run a headless counter alongside the desktop so that recovery is observable.
Here the trusted first cell can give the root ownership of the Display.
Only an owner can lend it. If a grant must stay with the first cell, it
lends directly to the final holder. A borrower cannot lend it again.

```mermaid
sequenceDiagram
  participant B as Trusted first cell
  participant R as Desktop root
  participant W as Counter
  participant D as Display owner
  participant A as Graphical apps
  B->>R: Selected program and allowed grants
  R->>W: Start once with its own data
  R->>D: Lend Display and scene Memory, give Input reader and GPU stream
  R->>A: Fresh connections to display and clipboard
  D-->>R: First frame presented
  R-->>B: Confirm this boot
  D-->>R: Cell ended unexpectedly
  R->>A: Stop attached clients
  Note over R,A: Wait for exits and both returned loans in any order
  R->>D: Restart with returned resources and a fresh GPU stream
  R->>A: Same data, fresh connections to display and retained clipboard
  D-->>R: First replacement frame presented
  W-->>R: Counter continued in the same cell
```

[The isolated G supervisor](../src/tests/display_lend.g) exercises the
two loans and first presentation on the in-memory Display. It starts
three owners in turn. The first drops the grants before exiting. The
second faults with both grants. The replacement resumes from the scene
page and presents the next frame. [Run it](running.md#tests-by-subsystem).

Observe termination through the unique [Cell](mailbox.md#6-cell_fork-and-the-cell-object).
Dropping it requests a stop and gives up the end notification. To wait
for shutdown, keep the handle while asking the child to quit or having
an authorized starter stop that incarnation. An endpoint can close early
or survive its creator. Neither event tells the supervisor how the child
ended. Keep the nontransferable Input read
clone separate from injection. Retire the old stream and target only the
attached incarnations. A normal exit stays final. Failure before the first
frame or during replacement takes the root failure path. Keep the existing
[way back](source.md#9-the-binary-cache-boot-and-the-way-back).
