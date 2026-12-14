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

## Changing the first cell

Install the first cell with a trusted build. It must start from the
slot's inline binary and read the selected root from the existing
[binary cache](store.md#the-binary-cache) before a compiler is available.
Preserve the first cell's heap and default store identity. Bedrock
currently derives both from `/garden/_build/apps/init.bin` in
[`boot_root_cells`](../bedrock/main.c). Changing the implementation
must leave those spaces reachable.

Stage into trial and activate as current. Confirm only the running build
after the root reports success. A new first cell changes the build binding
even when the root source hash is unchanged. Keep good and its binaries
available offline through failed attempts. An old slot boots its own
Bedrock and first cell, including any role parsing they need.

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
