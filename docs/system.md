# Composing a Garden in G

Imagine editing the function your Garden boots.

- **A desktop.** Start a clipboard and a shared drawing. Open a view.
  Replace Home with your own shell. If the display owner faults, your
  friend can keep drawing while you get a new window.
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
  let drawing = start_drawing grants.session
  let display = supervise_display grants.devices (prog my.display.main)
  run_desktop display (prog my.shell.main) clipboard drawing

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

For example, `start_game` passes a record containing the devices
and a writer for the reply directly to `spawn prog`.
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
The [receive contract](mailbox.md#explicit-demand) is part of the
runtime identity. Bedrock checks the v2 digest before starting a loose
binary and the v2 tag on a separately supplied runtime. A pinned slot
continues to use its own checks and binaries.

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
checks its expected argument type on spawn. For the root, independent start
borrows the same Memory with READ. The public asset catalog can serve both
calls. A private asset table requires a sole holder and cannot be shared
this way. [Copy and retention measurements](measurements/g4-install.md)

The fixed closure needs no eviction pool or inspection of capabilities.
Managed C init still makes the separate copy in
[`publish_object`](../apps/init.c) so catalog references cannot pin
objects that dynamic collection needs to evict.

### Two handoffs and one confirmation

The first cell requests the initial grants as ordinary typed messages. Tag each
attachment at the sender, including the Instance with its optional
second grant, ports and the boot Space. Preserve order and rights.
The selected-slot message ends this initial sequence on a source boot.
The first cell can use `recv` without interpreting untagged handles or
waiting for a quiet interval.

Staging selects the manifest’s G first cell for the structural boot
type `type Startup = rec ready wchan int`. The first cell checks the
same type in the root trailer. It starts `#system` with its own data,
a 64 MiB budget and this record as its argument. It keeps the
reply reader and owning Cell. The root sends 1 after its first useful
result. A `wchan int` parameter selects C init.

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
drops its initial grant reader. The last drop lets Bedrock
release queued exit reports and stop sending
instance-wide exits. [Worker churn measurements](measurements/g4-worker-churn.md)

A managed system must keep servicing that endpoint while it needs
program requests or global lifecycle reports. Keep building, staging,
collection and label management separately callable by authorized code.
The offline boot path needs none of those services running.

## What a program needs

**Design target.** Select a program dynamically. Construct its argument
with ordinary, statically typed G. The launcher knows how to make the
complete value. It can learn which program to run and which resources
to supply at run time.

Imagine opening a photo in an editor written after Home shipped. From
Home, I choose a photo. From Files, I select the photo first and choose
**Open with**. Both callers know how to supply a window and access to
one file. Neither needs to know how the editor makes brushes or keeps
an undo history.

Here is a sketch using a [direct argument](lang.md#cells).
The desktop and editor agree on `OpenFile`. The editor owns `Editor`.

```g
type OpenFile = rec window Window, file File

fn open request OpenFile = {
  edit Editor { request, default_brushes (), new_history () }
}
```

```mermaid
flowchart LR
  H["Home · choose photo"] -->|OpenFile| E["Editor entry"]
  F["Files · selected photo"] -->|OpenFile| E
  E -->|Ordinary G call| A["Edit with private brushes and history"]
```

Share the source hash of `open`. It is an ordinary G function. It runs
in the editor's cell with the grants the caller supplied. Calling
`edit` needs no second build, supervisor cell or transfer of those
grants. Preserve the [independent start](#two-ways-to-start-a-program)
and data identity of the application.

A program can expose another function for starting with a blank canvas.
Each entry has its own hash and can call the same implementation.
Another G program that can construct an `Editor` can call `edit`
directly. Which functions a person can open depends on what their
launcher knows how to call.

Start with a few conventions as real callers need them. A program can
take nothing, a window connection, an open-file request or an authorized
session connection. These are examples of library protocols. Each
desktop chooses which ones to support. Avoid a universal service port
and a record of every optional capability a desktop might offer.

### Supply an unfamiliar resource

A resource is an ordinary value. A provider is a function that constructs
one. [`std.fs.subtree`](../src/std/fs.g) opens a scoped session that a
caller can move to a client. [`std.ui.windowon`](../src/std/ui.g) turns
supplied scene endpoints into a window inside the client.

**A Sketch window is one view of a drawing.** Share a standalone entry
that takes a window connection. Home need never have seen Sketch's
`Drawing`, a writer for edits and a reader for ordered batches of
strokes. The [source graph](source.md#sharing-source-by-hash) brings
the drawing provider along because the entry calls it.

Choose the owner by how long the drawing must live. For a blank sheet
that can go away with the window, run the drawing loop as a coroutine
in the app's cell. The entry opens one subscription and calls the view
directly. Two launches give me two independent sheets.

```mermaid
flowchart LR
  H["Desktop"] -->|Scene connection| V
  subgraph P["Private Sketch cell"]
    V["View and pen"] -->|Edits| D["Drawing coroutine"]
    D -->|Ordered strokes| V
  end
```

For [two people drawing together](sharing_plan.md#two-people-drawing-together),
the session keeps the drawing alive outside both replaceable views.
The joining entry obtains its subscription through the authorized
session connection. The same view function takes the window and
subscription in either case. Only the owner needs the ability to issue
more subscriptions.

### Replace a view

The program that wants a view decides when to open or replace it. Pass
the [scene connection](scene.md#a-supplied-window) to the intended
client. It constructs its own ring and window. A mapped window belongs
to one running client. Cloning its endpoints would share the old queues
and leave the compositor expecting the old ring.

Prepare the selected revision and check its requirements while the old
client works. Use the [ordinary replacement rules](#two-ways-to-start-a-program)
for its incarnation and data. Retire its scene and supply a fresh
connection. The session supplies a fresh subscription to the same
drawing. The new view replays the strokes and starts with its own pen.
The desktop and session policy can be functions in one G program. Keep
restricted grants with their authorized recipients.

### Bind a shared program

1. **Resolve the entry.** Use the exact function source hash and its
   reachable types. An [app index entry](source.md#11-apps-what-a-person-or-an-agent-can-pick)
   points to the function. A recipient of the function alone may never
   see that entry. Keep display metadata in the index.
2. **Recognize a whole protocol.** Start with a small set of declared
   argument types the caller supports. Check [declared identity](source_plan.md#launching-an-unfamiliar-program)
   before offering a binding. An unfamiliar record stays opaque even
   if every field looks familiar. Explain which argument is missing
   and let the person [write a launch function](home.md#when-home-cannot-run-a-function).
3. **Choose where to run.** Keep [placement](machines_plan.md#22-choosing-a-machine-is-a-service)
   constraints such as GPU memory with the run. Construct the grants
   where the program runs. Local transferability implies nothing about
   transfer between machines.
4. **Start or replace.** Run the exact revision selected. Check the
   executable interface and actual attachment rights. A provider
   enforces the approved scope and rights. A familiar protocol grants
   no authority by itself.

An entry can use `opt` within its agreed contract. Ask only for missing
choices. An unattended launch reports an unsatisfied requirement. For
a later interactive choice, give the program a narrow file chooser
connection if authorized. Downloaded code has no right to install
itself as a provider inside Home.

Remember choices such as a [file reference](file_system.md) and access
mode. Reopen the file through an authorized provider on the next run.
The old program owns the handles it received. Reuse a private choice
only within the person's approved update policy. If access has expired
or the binding is ambiguous, resolve the choice again. Never silently
substitute another file, reuse a private grant by field position or
expand access on reload.

## Two ways to start a program

Use [ordinary spawn](lang.md#cells) whenever the child can share the
parent's budget and be named beneath it. The parent selects the program,
name, bindings and any typed argument. The same rules apply inside an
app and inside a root. Preserve both prefilled Channels and sending after
spawn. A refused spawn drops the moved argument. Some startup failures
end the spawner.

An independently funded app needs a starter with authority over its
budget and data. Keep the existing [independent start](source.md#8-init-and-the-root-function)
contract. The starter supplies the checked binary, heap and default store,
descendant key, limits and any argument. Grants move on success. A refusal
leaves them with the starter. Replace a running app by its incarnation
and wait for the old writer to end before reusing its data.

These starts can print the same name. Spawning `home` under `#system`
reopens that child table. Starting an independent app labelled
`#system.home` selects different data. Preserve the chain across updates,
recovery and rollback. Never use the printed name to reconstruct it.

## Who owns the argument

**G4 decision.** The program owns the argument its caller gave it. A
Channel end passed at startup follows the same rules as one received
later. The runtime registers it before global initializers run. Queued
messages wait for an explicit receive. Once the program takes it, the runtime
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

A program can take a reader for a live stream, a writer for a reply
or a record with several capabilities. A native duplex peer uses
`cap Mailbox`. The caller keeps its owning Cell independently of any
connection. [Program entry](lang.md#cells)

### Delivery and failure

The [spawn request](../cell/sys.h) carries the caller's payload address,
byte count and ordered attachments. A nonzero address with zero bytes
can represent an empty array. A zero address means no argument.
A separately compiled program uses the same Channel value encoding
and first completion event as a same-binary cell. The destination
checks lengths, option tags and the kinds and directions of the actual
attachments. No additional Channel is created to hold the value.

A refused independent admission leaves all supplied optionals in place.
A receiver fault after admission releases the transferred handles as
the cell ends. Even a fault before `CELL_READY` cannot return a gift
to its original owner. [Language contract](lang.md#independent-starts)
· [Startup costs](measurements/program-arguments.md)

### Desktop grants

[Init](../apps/init.c) constructs [`std.start.Grants`](../src/std/start.g)
for desktop clients. Each optional connection has a writer and a reader
in scene, clipboard and vault order. All three use six of the eight
[attachment slots](../cell/sys.h). Only scene ends retain DUPLICATE
and TRANSFER. The desktop caller supplies each connection according to
the launch request. The program's type cannot authorize a grant.

```mermaid
sequenceDiagram
  participant I as Init
  participant A as App
  participant V as Vault opener
  participant C as Clipboard opener
  I->>A: Start with Grants
  A->>V: Take vault pair from explicit grants
  A->>C: Take clipboard pair from explicit grants
  A->>A: Open window with remaining scene ends
```

Each opener takes a mutable reference and consumes only its own pair.
Either order works. On refusal init retains its scene end and can
retry the prepared argument. Abandoning the argument closes its ends.
The [clipboard](clipboard.md) returns its slot after retiring the
reader. Init holds the [vault](vault.md) peer until it can publish the
started incarnation, then orders retirement before the next grant.

Home's control protocol, the first cell's initial grants and the
desktop's `Services` exchange have separate recipients and lifetimes.

## One desktop recovery

**The lifetime of a program's work should be independent of the
lifetime of its presentation.** A display is one output device.
Changing speakers needn't restart a music library. Changing the display
needn't end a drawing session.

Here is the [G4 target](source_plan.md#g4-the-root-function-in-the-language).
Alice and Bob are drawing together. Alice's display owner faults. Bob
adds a line while her screen is blank. Alice's next window shows both
their lines exactly once. Her pen is lifted. The drawing service, its
connection to Bob, the clipboard and a headless counter kept running.

| Lifetime | Who decides | What it owns |
|---|---|---|
| Drawing session | The program hosting the drawing | The history and remote conversation. |
| Display | The G program supervising the device | One display owner, its device grants and presentation stream. |
| View | The G program that opened it | A scene connection, ring, local pen and subscription. |

Start the drawing outside the display recovery loop. Its launcher
remembers whether Alice still wants a window and how to open one.
When a display becomes available, call the same G function used on first
open. Source replacement can use it too. A close during an outage wins
over a pending reopen. A failed app stays failed unless its own caller
chooses to restart it. Keep these decisions in ordinary functions until
independent callers need a protocol.

```mermaid
sequenceDiagram
  participant R as Display supervisor
  participant D as Display owner
  participant L as Alice's launcher
  participant A as Alice's view
  participant S as Drawing
  participant B as Bob's view
  D-->>R: Fault after first presentation
  R-->>L: Display lost
  L->>A: Retire this view
  B->>S: Add a line
  Note over R,D: Collect Cell result and both loans in any order
  R->>D: Start again with returned loans and fresh connections
  R-->>L: New scene available
  L->>A: Open a fresh window if still wanted
  A->>S: Subscribe
  S-->>A: History including Bob's line, then live edits
  D-->>R: Replacement frame shown
```

On the [source desktop](../src/sys/desktop/root.g) the G root starts
and awaits its named Home child. Startup lasts until the root receives
init's first-frame acknowledgement. A completion that wins that race
fails the session, even if Home sent a frame report on its way out.
Initial boot has one further check. If init handles Home's exit before
accepting the root's readiness, it fails the boot even after acknowledging
the frame. Once boot and owner startup are complete, a normal exit ends
the root and a fault permits replacement.

The root owns the Display and writable scene Memory. It waits for the
Cell result and both loans, then clears the two inspection headers
before reuse. Its next offer can precede the previous owner's exit
notice at [init](../apps/init.c). Init still holds the GPU and clipboard
administration channels and the launch records of operator-started apps.
It checks the new holder and retires the previous connections before
delivering the Input reader and a fresh GPU stream. A G loan strips
delegation from Display and Memory. Input cannot be lent and an ordinary
G move would keep TRANSFER, so init sends it directly with READ alone.
[The acceptance run](running.md#boot-a-local-g-system) exercises this split.

[The isolated G supervisor](../src/tests/display_lend.g) exercises the
two loans and first presentation on the in-memory Display. It starts
three owners in turn. The first drops the grants before exiting. The
second faults with both grants. The replacement resumes from the scene
page and presents the next frame. [Run it](running.md#tests-by-subsystem).

### One display attempt

1. Start the display owner with a typed reader. In an ordinary
   [send](lang.md#lending-memory-and-display), lend the Display and
   writable scene inspection Memory. Only the owner can lend. If the
   first cell must retain ownership, it lends directly to the verified
   recipient. A borrower cannot lend again. Keep the gateway's view
   read-only. Supply a fresh, nontransferable Input reader, separate from
   injection, and a fresh presentation stream from the GPU service.
   Keep trusted delivery where G cannot yet narrow a grant that far.
2. Attach the views needed for the first frame. Service client requests
   while the display runs. Wait for the [shown frame](../src/sys/desktop.g)
   containing the intended presentation. A started cell or submitted
   frame is insufficient. Confirm the boot once, with the owner still
   live. An exit that wins the startup race fails that attempt even if
   a late frame arrives.
3. Observe the [Cell](mailbox.md#6-cell_fork-and-the-cell-object) once.
   Keep it while requesting a graceful quit or an authorized stop of
   that incarnation. Dropping it gives up the result. A scene Channel
   can close early or outlive its creator. Collect both loans even on
   failed delivery or cancellation. Retire any undelivered offer so
   the queue cannot hold a loan indefinitely. Retire the GPU stream and
   invalidate stale inspection data before reuse. Late input, frames
   and replies must never reach a new occupant of the same slot.
4. Only a fault after successful startup permits a replacement. A normal
   exit is final. A stop or failed startup, including a replacement that
   exits before first presentation, takes the [root failure path](source.md#9-the-binary-cache-boot-and-the-way-back).

An application that puts everything in its window can still reopen from
committed data. Its unsaved state ends with the cell. A private Sketch
coroutine deliberately has that lifetime. A shared drawing needs only a
new subscriber. Neither case requires copying a consumed grant, migrating
a running cell or teaching the display supervisor how each app starts.
