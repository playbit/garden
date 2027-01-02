# Composing a Garden in G

The [boot contract](source.md#8-init-and-the-root-function) identifies
which first cell runs today. This document covers the G implementation
for [offline boot](#booting-a-staged-system-offline) and [program starts](#two-ways-to-start-a-program),
then the design for [dynamic binding](#what-a-program-needs) and
[desktop recovery](#one-desktop-recovery). [Open G4 criteria](source_plan.md#g4-the-root-function-in-the-language)

## Who chooses what runs

**Design goal.** The Garden image supplies the ability to run software.
The software a person runs belongs to their Garden. A distribution can
seed ordinary files, source and cached builds. Once the system is up,
opening one of those programs should take the same path as opening a
program written after the image shipped. Keep the [trusted bootstrap](#booting-a-staged-system-offline)
and its recovery requirements separate.

Bedrock enforces rights, budgets and lifetimes. The installed first
cell controls the grant ceiling. A selected root chooses programs and
can share only authority it received. A program reference identifies
code. It grants no device, management right or access to another
program's data.

The [G4 target](source_plan.md#g4-the-root-function-in-the-language)
moves the remaining starter work into G. Deliver [restricted grants](source.md#desktop-services-and-authority)
directly to verified recipients. Keep building and caching independent
of desktop policy. A new shell, app or service should require edits
only to the programs that use it.

| Example root | When to signal readiness |
|---|---|
| Desktop | The display owner has shown its first frame. |
| [Facility map](machines_plan.md#deploy-a-facility-map) | The map is visible and accepts touch input. |
| Game | The game presents directly using the granted devices and replies on the supplied writer. No shell needed. |
| Server | The worker can accept requests on its listener. No GPU stream needed. |

`CELL_READY` only means the entry can run. A parent can keep both the
Cell and the result reader. A [remote host](machines_plan.md#managing-an-instance)
should be able to start the same VM and report its state even when
the root omits the gateway.

**Start with one program.** Its G launcher supplies the resources for
this use. Start a service only when the composition needs it. A direct
display client can omit the compositor. A headless program with no GPU
work can omit the GPU cell. An offline machine can omit networking.
Keep the desktop's [service list](../src/sys/desktop/root.g) local to
that desktop. A smaller system should require less code, without a
parallel set of feature flags or a second edition of Garden.

## Reusable boot media

Use the same composition for [a hosted test machine](machines_plan.md#hosted-garden-for-development)
and a physical installation. A boot should cost only what its selected
system needs. Keep the test corpus and optional shared downloads out
of the foundation. Changing the root on a compatible target reuses it.

**Design.** Write an SD card once. Power on [Lobby](machines_plan.md#deploy-a-facility-map)
and the facility map appears. Later, turn that same Pi into a ticket
display by selecting a different G root. Keep the machine identity
and files across boots. Give the ticket display only its own inputs.

| What goes on the medium | What changes it |
|---|---|
| **Foundation** for the hardware target. Include the board boot files, kernel and drivers, initramfs with Bedrock and the cell launcher, and the trusted bootstrap. | A [foundation upgrade](machines_plan.md#upgrading-a-foundation). Keep the same foundation for compatible roots on that board. |
| **Boot configuration** for this installation. Choose a root by source or follow an authorized ref and entry. Specify which resources the owner can supply. | The owner selects another root or changes the grants. Advancing the ref can change the program within those grants. |
| **Optional initial content.** Seed source, checked builds, assets, prefetched blobs and an initial filesystem. | Preparation fills any gaps. Later edits and synchronization update the live files independently of the boot selection. |

```mermaid
flowchart LR
  F[Board foundation] -->|Boot and recovery| B[Local boot owner]
  C[Boot configuration] -->|Selected source and entry| P[Prepare]
  S[Optional seed] -->|Reusable content| P
  S -->|Initialize once| D[Instance files]
  P -->|Retain exact build and dependencies| B
  B -->|Start with approved grants| M[Map root]
  D -->|Read-only map subtree| M
  M -->|Visible and accepting touch| B
```

The trusted first cell implements startup for the foundation. The
selected root is the person's program. Changing the Pi's USB driver
should leave the map's source hash alone. Prepare that source for the
target and check the actual ABI, runtime, required services and grants.
Reuse an executable only when compatible. [G4](source_plan.md#separating-the-root-from-the-foundation)
describes the transition from today's slots with embedded binaries.

[Tailor the medium to the hardware](machines_plan.md#boot-media-by-target).
It must suffice to set up the instance. With an empty cache,
include a working way to obtain and check the chosen software during
setup. For an offline first start, prepare everything locally before
shipping, including the first cell, root, children, assets and required
file contents. Reject incomplete media before promising offline use.
Once selected, [boot from retained bytes](#resolve-at-stage-time).
Keep recovery reachable even when the selected program fails or
provides no management service. [Compilation](lang_plan.md#where-to-compile)
can run on demand. The prepared map boots without a compiler or network.

Only replaceable content is cache. Retain boot dependencies through
collection. Initialize files once, resume interrupted setup safely and
never replay the seed over a person's changes. Give each installation
its own machine identity. Reusing a card template must never copy a
machine's private credentials. [Set up hardware unlock](vault_plan.md#4-unlock-with-a-password-on-hardware)
on the installation.

**Today.** The [packaged loader](../Makefile) also carries preparation
tools and system assets. [Both first cells](source.md#staging-and-boot)
can start a root and its children from the store without those image files.
The [offline G path](#booting-a-staged-system-offline) starts a prepared
headless root with just a readiness writer. C init also supports a
[return with different assets](measurements/retained-boot-assets.md).
[Two roots and a return](measurements/reusable-boot.md) used the same
408,064-byte boot archive on a Mac VM after separate management boots.
Supplying display, touch and file access to a staged G root remains
work for [G4](source_plan.md#g4-the-root-function-in-the-language).

## Developing Garden in Garden

**Design for milestones 12–14.** To try a change, run another revision
with resources of your choosing. To install it, choose which revision
should run in its place. Editing, committing and deploying are independent.
Two machines in one Garden can run different revisions of the same root.

I choose **Show Source** on a Sketch window, change a brush and press
**Run**. A second window opens on a copy of my drawing. The original
stays usable, even if the new program fails. I can commit later.

```mermaid
flowchart LR
  S["Running entry, draft, ref or shared link"] -->|resolve once| H["Exact entry source"]
  H -->|check and reuse or build| P["Prepared program"]
  P -->|window and disposable data| T["Try alongside the original"]
  P -->|approved resources| R["Replace an app or a view"]
  P -->|retain complete boot dependencies| B["Candidate system"]
  B -->|authorized choice on one machine| A["Selected for next boot"]
```

Show the running source, editable draft and branch head separately.
Keep entry provenance through launch. Identical executable code can
come from different source revisions. A label, code hash or moving ref
cannot recover the exact source. If unavailable, say so. Holding a
hash alone does not keep its bytes.

Use the [same preparation](source_plan.md#preparing-the-selected-function)
for a local draft and a received entry. The caller checks the declared
argument and supplies it in G. A test can be another launcher with a
fresh directory, a test peer or a [desktop in a window](scene.md#a-desktop-in-a-window).
Use disposable resources by default. Explicitly choose any real data
or external connections. A second cell alone cannot isolate writes
through a shared grant. Test a whole boot on a disposable instance.

Choose the smallest replacement that serves the edit.

- **View.** Attach a new view to the [same session](#replace-a-view).
  Keep work and long-lived resources with their owner.
- **Program.** Prepare before retiring the old writer. Start the
  replacement on [compatible committed data](source.md#replacing-an-app)
  with fresh grants. A failed start after retirement can leave it stopped.
- **System.** [Choose the next boot](source_plan.md#choosing-a-system-build)
  and keep working. Restart now or later. Only the installed owner can
  confirm the running build. Returning leaves source and data in place.

None requires moving a live stack, patching instructions or transferring
arbitrary capabilities between revisions.

### D0. One change through Garden alone

**First daily use, toward [M14](project.md#6-milestones-after-m0).**
Start in [Home's project window](home.md#daily-work-in-a-project) on the
[installed Garden](source_plan.md#the-installed-development-garden).
Keep the conversation, change, run and decision together. The Mac may
still host the VM and an agent process. A person should be able to finish
this work without a separate chat app.

I give an agent a branch of Garden and ask it to fix a bug in `std.fs`.
It reads the design, writes a failing regression test, fixes the bug,
runs the affected tests and submits the change for review. I can open
the revision it tested and repeat the failure on the earlier one.
Another agent can work on Home at the same time.

After provisioning, the agent needs only `garden` over CLI or MCP.
On a Mac the VM runs Garden. No checkout, Make, Python, host language
tools or build daemon on the agent's machine. No hidden shell build
behind an MCP call. On hardware the same work runs locally. The
development program takes the same inputs from an editor inside Garden.

```mermaid
flowchart LR
  A[Agent] -->|garden MCP| B[Assigned project branch]
  E[Editor in Garden] -->|Save| B
  B -->|Pin directory revision| P[Load namespaces for selected roots]
  G[Owner] -->|Bounded execution grant| T[G supervisor]
  P -->|Prepared programs| T
  T -->|Fresh resources per test| C[Test group]
  C -->|One completion and required evidence| T
  B -->|Base and proposed revision| R[Review]
  T -->|Results for that revision| R
  R -->|Person accepts exact result| M[Project Main]
  R -.->|While GitHub holds upstream| X[Integration checkout]
```

Preparing Hello should still fit after I add a game too large to
compile on this machine. [Load only the namespaces needed to resolve
the request](source-build.md#load-namespaces-on-demand) at the pinned
revision. Keep the tested revision with the result.

Keep one warm development Garden for compatible work. Give each agent
its own branch and bound total CPU and memory across agents. Keep the
installation, project and review history through shutdown. Prepared
state is disposable. Run each compiler job and test in a fresh cell.
Give a test private mutable resources, including any writable directory.
Contain descendants in [one group per test](cells_plan.md#24-completing-a-test-group).
Release temporary grants even on cancellation.
Only a test explicitly exercising retained state gets it across runs.

Start with a versioned foundation, working compiler, target inputs and
runtime already installed. An ordinary G edit must leave them alone.
Try a new compiler beside the working one with isolated results.
Boot and recovery tests need disposable instances. Test a changed
foundation on the candidate itself. Keep native builds and host
integration checks with their owners while those dependencies remain.
An external builder can bridge this period. [Full self-hosting](lang_plan.md#what-d5-and-d6-must-prove)
still requires rebuilding and recovering locally on physical hardware.

**Switch when proven.** Start with one real change, then concurrent
branches, then a representative suite. Record the fraction of G changes
completed entirely through Garden, including review submission, and every
reason for leaving it. Once repeatable, change the default G workflow
in [AGENTS.md](../AGENTS.md) and retire each superseded host driver
with its last caller. Keep foundation build, Hello and integration
qualification in CI and on their target machines.

### Judging a test

**D0 design.** I run [actors](../src/tests/actors.g) while another branch
is testing Home in the same Garden. The workers return three correct answers,
then one faults. The sum is still 60. I want a failure on my revision and
the other branch to keep running.

The program checks its work. Keep each required worker's Cell, finish
sending jobs, then check its exit with `assert try await worker == 0`.
Closing the results Channel proves only that no sender remains. A helper
whose purpose is to wait can be stopped deliberately. Each worker applies
the same rule to its own children. The [group](cells_plan.md#24-completing-a-test-group)
also catches unexpected failures whose results the program discarded.
Even if the root ignores that last fault and exits zero, the group
reports one abnormal descendant and the supervisor fails the test.

**Two checks for intentional failures.** The supervisor compares the
group total with the exact expectation declared by the pinned test
(default zero). The test must also assert the specific outcome on each
Cell it expects to fail. A bare await says nothing about intent.

| Test | Expected abnormal descendants | What the owner checks |
|---|---:|---|
| [actors](../src/tests/actors.g) | 0 | Both workers succeeded. The idle helper can be stopped. |
| [cell_wait](../src/tests/cell_wait.g) | 8 | One fault and seven particular positive exits on the intended Cells. |
| [lend](../src/tests/lend.g) | 1 | In `clone_denied`, check the duplicate's fault as well as the loan return and value 7. |

An extra fault changes the total. If the wrong child faults instead,
only the owner's assertion catches the swap. Stops vary with scheduling.
Require success explicitly where a stopped worker would leave work undone.
Keep expectations in test data and G, with no name-based exemptions.
Leave cases without a checkable expectation out of this runner.

The G supervisor judges one run at a pinned revision. Use the same rules
in Home, on a local worker and [on a hosted worker](machines_plan.md#hosted-garden-for-development).

| Outcome | Evidence |
|---|---|
| Passed | The group finished, the root succeeded, the exact abnormal count matched and all required comparisons matched. |
| Failed | An assertion failed, the root faulted or exited unsuccessfully, the abnormal count differed, the test exceeded its deadline or a required comparison failed. |
| Incomplete | A requested start was refused, the run was cancelled, completion is unknown, the count overflowed or required evidence was lost. Keep the reason. |

Keep each test's result. An incomplete batch takes precedence over a failed
one. A clean VM shutdown proves nothing about a test. Recover an uncertain
result by its original job and boot identity. Never repeat a start to find
out what happened.

Use a bare `-- run` to opt into assertion checks without required text.
Reserve `-- run: ...` for genuine output checks. Keep all other required
comparisons. For output, compare the
declared bytes or patterns from the chosen producer. Wrong output with
exit zero fails, including a known empty answer when text was required.
Loss of required output makes the result incomplete. Other logs are
diagnostics and may be truncated. Preserve [today's checks](home.md#agents-in-a-projects-branch)
until each test has equivalent coverage. An arbitrary program that exits
zero with no declared test still just ended with code zero.

## Booting a staged system offline

**G bootstrap, v4.** A successful stage leaves everything needed for
offline startup on the instance. Stage the [headless example](../tests/fixtures/bootstrap/offline/system.g),
boot without the installation key and network from cold. The selected root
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
  F->>K: Look up the slot's executable and asset catalog digests
  K-->>F: Checked entries naming private Spaces
  F->>B: Select verified Images with manifest assets and direct masks
  F->>B: Drop the initial grant reader
  F->>R: Borrow the Program and start #system with the readiness writer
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

[Stage the closure](source.md#staging-and-boot) while Source, the
compiler and network are available. At boot use exactly the selected
[slot](store.md#the-boot-space) and local bytes. Fail on a missing or
corrupt required image. Calling the build resolver here would make
even a hit depend on a running compiler.

### Managed boot, v4

C init [opens the approved selection](../apps/init.c) for a `wchan int`
root. It checks the runtime, trailer and manifest against the retained
catalog and supplies the exact frozen bytes and asset handles to
Bedrock. It drops the temporary Images after selecting the Program
and the Program after independent admission. For installed ranges,
init binds the scoped page channels before sealing the service Image.
An early read sees an empty slice. The filesystem takes over the same
inboxes on mount and restart.

```mermaid
flowchart LR
  S[Approved graph] -->|ordered pairs and masks| I[Init]
  I -->|verified Images| R[System Program]
  R -->|borrow| C[Running supervisor]
  C -->|service P| I
  I -->|reachable rows remapped root first| D[Service Program]
  D -->|borrow and move fresh grants| A[Independent service]
```

Each service gets only its subgraph. Its Images must already be held
by the running selection. Init keeps restart handles for the display
and filesystem. The native Source leaf remains separate. Its measured
identity and the installation's manifest still control the build
port. Privileged gateway, clipboard and vault grants additionally need
the owner's [approval of the whole selection](#approving-a-system-on-one-instance)
and the image's own service P. An ordinary child consults only its
selection.

An archived v3 owner runs its original list without reconstructing
edges. Both new paths use the v4 selection, which v5 keeps and approves.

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

Both first cells [open the same graph](../cell/binary_cache.c).
The [G bootstrap](../src/sys/bootstrap.g) reads the selected catalog
by digest from the committed store. It verifies the Blob IDs, binds
only the entries in each executable's manifest and releases the
temporary catalog. Missing or corrupt bytes refuse the boot even
when the loader has a copy. Bedrock checks each G trailer and exact
binary digest. A native content leaf is checked and retained as data. It
cannot start a program or confer a service grant. Selecting the root
checks its structural startup type. The first cell borrows that
`cap prog Startup` for admission, then drops its handle. The running
root holds its selection for future children.

The fixed closure needs no eviction pool or inspection of capabilities.
C init seals the verified Memory directly as an Image, separately from
the pool used by explicit starts. The collector marks retained digests
and the identities of privileged service recipients.

### Two handoffs and one confirmation

On source boots the selected-slot message ends the
[typed grant sequence](source.md#initial-grants-and-tests). The first
cell can use `recv` without waiting for a quiet interval.

The [receive contract](mailbox.md#explicit-demand) is part of the runtime
identity. Bedrock checks the v3 digest before starting a loose binary and
the v3 tag on a separately supplied runtime. A pinned slot continues to
use its own checks and binaries.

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

Supervise the root with its Cell. With the complete selection open
and no further consumers, the [offline first cell](../src/sys/bootstrap.g)
drops its initial grant reader. The last drop lets Bedrock
release queued exit reports and stop sending
instance-wide exits. [Worker churn measurements](measurements/g4-worker-churn.md)

Today the managed system services that endpoint for program requests
and global lifecycle reports. [Explicit preparation](#preparing-and-starting-software)
removes the first dependency. [Targeted completion](cells_plan.md#23-retire-global-exit-reporting)
retires the second independently. Offline boot needs neither service.

## Two ways to start a program

| Call | Funding and identity | Refusal |
|---|---|---|
| [Spawn](lang.md#cells) | Share the parent's budget. A named child opens a table beneath its parent. | Drops the moved argument. Some startup failures end the spawner. |
| [Independent start](lang.md#independent-starts) | An authorized starter supplies the checked binary, budget, heap, default store and descendant key. | The starter retains all supplied optionals. |

Both support typed arguments, prefilled Channels and sending after spawn.
A named child of `#system` uses its parent's key even if an independent
start prints the same name. Preserve the original start and grants across
[replacement](source.md#replacing-an-app), recovery and rollback.

For example, the checkout starts Home under `/garden/_build/apps/home.g.bin`.
The [installed desktop](source.md#desktop-services-and-authority)
selects `sys.home.session` with the same Home grant. Both entries are
in `sys.home`, so both read `data.threads` in the same store. The
installed entry opens Personal using `drawings.disk` and the named
child `files`. A desktop explicitly selecting `sys.home.drawings.session`
and the Drawings grant keeps the packaged drawing launcher's separate
store, `disk` key and child table.
The program selects an executable in the installed build. A workspace
request names a grant on this installation. Moving a source ref changes
neither choice. A copy of the build carries no access to either store.

```mermaid
flowchart LR
  C[Checkout] -->|Original label| I[Independent start]
  G[Installed desktop] -->|Selected program and data grant| I
  I -->|Home grant| H[Conversations]
  H -->|Installed session opens files| F[Personal]
  I -->|Drawings grant| D[Separate drawing workspace]
```

## Prepared programs

**G4 design.** I prepare Music Box today. Tomorrow its author changes
the export worker and my compiler changes. When I open the saved build
and export for the first time, I get the worker I prepared yesterday.
The same rule applies to a root chosen for the next boot.

A **prepared program** is a selection and an entry within it. Resolve
declared dependencies once during preparation. Preserve those choices
for every start, including the first start after a cold boot.

Each reachable code identity P has exactly one executable B in the
selection. Two approved selections may share an identical entry image
and choose different worker images. The [Music Box study](measurements/shared-prepared.md)
produced this case with the same H, P and toolchain. Keep child bindings
on the selection so both versions can share the entry's immutable bytes.

| Question | Answer |
|---|---|
| What did I choose? | Keep the exact entry source hash H alongside the prepared result for **Show Source**, declaration checks and repeat selection. |
| What can G name? | A typed `prog` carries the 32-byte code hash P. Two source revisions may share P. |
| What can I reuse? | The [default build cache](source-build.md#selecting-a-runtime) looks up P and toolchain T. A hit is a candidate for preparation. |
| What will run? | The selected binding of each P to B, the SHA-256 of its executable bytes. [Equal P can yield different bytes](lang.md#the-two-hashes). Rebuilding or evicting a cache row cannot change a retained choice. |

**A build result** associates the checked entry H, declaration and P
with the target, recipe, toolchain and exact prepared program. A single
prepared program can serve several source revisions or compatible
foundations. Bind approval to the exact result, including dependencies.
Keep the evidence of who vouches for it separate from reusable bytes.
Arguments, grants, data names, placement and boot attempts belong to
the caller or installation.

Prepare wherever the tools are available, retain wherever the owner
permits and start wherever the requirements can be satisfied. Sharing
the result grants no right to start it. An ordinary launch,
[offline boot](#booting-a-staged-system-offline) and
[transfer](sharing_plan.md#reusing-a-build-from-another-machine)
use the same selection. Only a local owner can hold a live reference.

### Retaining a selection

I choose the map system for RPi5-a. The next morning I edit Decoder
on my Mac. After a power cut the Pi boots offline. By the time I open
a floor for the first time, Sync has exited and the build cache is empty.
Map starts yesterday's Decoder, exactly as I chose it for the Pi.

```mermaid
flowchart LR
    R["0 · Map system"] -->|start| M["1 · Map"]
    R -->|start| S["2 · Sync"]
    M -->|start| D["3 · Decoder"]
    S -->|start| D
    M -.->|call| G[Geometry routine]
    D -.->|call| G
```

**Prepare.** Build one immutable table in discovery order. Row zero is
the root. Each row records its kind, exact image or content digest and
direct indexes into this table. The root names rows 1 and 2. Each names
row 3. Decoder has no children. Assign each index before following
its edges so shared workers and cycles reuse a row.
A checked `prog` names a program by P. A checked `binary` names exact
content by B. Content leaves have no outgoing edges and cannot be
spawned by P.

Verify the complete table against the checked requirements before
approval. Bind the order, kinds, direct sets and exact choices together.
Changing just one edge can change what a child may start. A digest
supplied alongside a table cannot establish that the edges are genuine.
Use the [approved build result](sharing_plan.md#reusing-a-build-from-another-machine).

**Retain.** A saved choice keeps every row's bytes through collection
and restart. Mark the listed digests directly, follow image headers to
runtimes and manifests to assets, and retain the packed public catalog
where needed. Make the backing durable before publishing the choice.
The [live owner](#executable-lifetime) of one entry holds only what
that entry reaches. Neither kind of owner needs a history of cache rows.

**Open.** Verify the approved selection and its local bytes, interfaces,
runtime and asset bindings. Use the recorded indexes to open the same
live entries as ordinary preparation. If a dependency is missing,
preserve the working choice and follow the installation's recovery
policy. Never walk Source, recompile or substitute another build on
reopen. A fresh preparation requires a separate request.

**Calls within a cell.** Geometry runs in the caller. Inlining it,
linking it privately or sharing its instructions leaves each program's
child set unchanged. If Geometry itself names a decoder with `prog`,
the checker includes that requirement for each program reaching the
reference. A code mapping gives no additional right to start a cell.

B identifies the complete statically linked executable. A layout change
that alters its bytes changes B. Repeated starts can map eligible
immutable pages from the same Image. Different builds
can reuse [declared blobs](shared-code.md#generated-data) by identity.
Keep physical backing choices out of the selection, approval and boot
records. Spawn uses the verified Image without resolving calls or
searching for other users.

### Keeping software independently of the compiler cache

**G4 target.** I run a draft of Music Box, keep yesterday's
release for a trip and choose a different program as the system on my
Pi. After evicting compiler results and restarting, the draft may
need a build. Music Box can still start yesterday's encoder offline. The Pi
boots the system I chose with exactly the resources I approved.

Keep what the owner chose. Cache work that is expensive to repeat.
Decide authority independently of both.

| Decision | What survives |
|---|---|
| Compile | Keep a private persistent lookup by checked program P and toolchain T. A hit is a candidate for preparation. |
| Run | A live reference holds that entry's reachable content. A preview can end with its last user. |
| Keep offline | A durable reference holds the [exact selection](#retaining-a-selection), runtimes and assets until released. |
| Deploy | The target owner approves the exact result for a purpose and bounds which resources may be supplied. Actual grants are local to each launch. |

```mermaid
flowchart LR
    Build["Checked build"] -->|prepare| S["Exact selection"]
    Build -.->|optional reuse| Cache["Private compiler cache"]
    S -->|keep offline| R["Retained content"]
    S -->|review on target| A["Owner approval for this use"]
    R -->|verified bytes and edges| V["Open selected system"]
    A -->|authorized choice and bindings| V
    V -->|local grants| Run["Start"]
```

**An ordinary start grants no installation authority.** Keep existing
promises such as the [named app pin](source.md#replacing-an-app).
Treat the label's successful replacement as a retention decision. Move
its hold only after successful wiring. A saved choice can keep bytes
without giving them a service role. A new request by source still needs
the checked association between that source and the result. A supplied
binary B identifies only its bytes. Losing a disposable lookup may
require a rebuild. Losing a retained dependency is a recovery error.
Never turn the latter into a request for a different build.

### Approving a system on one instance

A system is a prepared program with resources. Choosing a system
authorizes that exact program to receive those resources on one instance. I choose the new Facility Map on Lobby. It may use Lobby's
display and touch input and read the Maps directory. My laptop stays
as it was. Editing the map program tomorrow does not update either
machine. Revoking access to Maps takes effect even if Lobby falls back.

The installation owner records **what may be supplied to whom**.
Bind the installation, the permitted foundation, the exact selection
and each authorized recipient, resource identity and rights. Use the
[slot binding](../cell/boot.h) for what it already covers, including
the source root, Bedrock, first cell, ordered programs, catalog flag and
direct edges. Bind any required inputs outside that digest separately.
Verify the declared entry, bytes, runtimes and assets. Two builds with
the same entry can choose different children.

Resolve resources locally at each start. Supply only what the owner
approved, the running foundation permits and the caller still holds.
Omit unavailable optional grants. Report a missing required resource
without substituting another directory or broadening access. Persist
no live handles. The root can delegate its ordinary arguments. Keep
installation credentials, recovery and reserved service endpoints with
their owners. A new recipient needs a new decision.

**Today** this covers the three manifest roles for gateway, clipboard and
vault. Their exact code checks and the independent checks on Source remain.
No general resource description language is needed. Init writes a keyed
[approval](store.md#the-boot-space) into the slot, in the slot's own commit.
It covers the whole selection under the installation key.

| Evidence | Who can create it | What it permits |
|---|---|---|
| Prepared | Init at `STAGE`, after checking the complete result | Review, and services in a trial that the boot line names. It never promotes |
| Chosen | Init at the owner's `CHOOSE` or `ACTIVATE` of that exact build | Reopening that choice with its services, including after fallback |

```mermaid
flowchart LR
  S["STAGE<br/>a source hash"] -->|prepared| T[Trial slot]
  T -->|"CHOOSE or ACTIVATE<br/>writes chosen"| C[Current]
  C -->|"readiness copies it"| G[Good]
  G -->|"next confirmation<br/>keeps the header"| P[Previous]
  P -->|"system=previous<br/>copies it back"| C
  C -->|"chosen, and the image's own service"| V["Gateway, clipboard, vault"]
```

| Boot | Services | Becomes good |
|---|---|---|
| Current or good, chosen | yes | yes |
| Explicit trial, prepared | yes | no |
| Current without a valid approval, good approved for another build | no | no. After two attempts good runs |
| No approved good under this key, or no key | no | as before, since nothing approved is at risk or can be checked |

Recovery and a return copy the approval a slot already has. They never
make one. A disk outside a persistent profile gets a
[new key at every boot](source-build.md#verified-installations).
A choice there lasts until that VM ends, and the last row applies afterwards.

The approval names a build, so activating the build that current already
holds keeps its approval, with or without the key. It also restores
current's bytes from another slot that holds the build. If only
current's approval is damaged, that build runs without services until it is
activated again with the key.

**The approval guards source selections alone.** A packaged root
(v2) is wired from its own role line: its gateway can ask init to stage
and activate, and its vault program gets the device secret. Garden.app
ships one before the installation has a key, so no approval can cover it.
The app names that root instead. Its runner puts `packaged=<root hash>`
on the kernel's line, from the `disk.version` its signature covers, and
Bedrock refuses any other packaged root in any slot. The root's hash
covers Bedrock, init and every binary on the line. A boot whose current
is refused runs good, and powers off if good is refused too.

| Boot on a Mac | `packaged=` | Packaged roots that run |
|---|---|---|
| Garden.app by itself, with or without `buildport=0` | the root it ships | that one |
| A development runner on a profile's own disk, with its lasting key | `none` | none |
| Any other disk, or that profile with `buildport=0` | absent | any |

The last row gets neither the installation's key nor the Keychain's
device secret. Source roots are never refused by this word. In a boot
without the key, after `buildport=0` or with a damaged `build-cache.key`,
a source slot still runs its own Bedrock. So Garden.app offers the
device secret only in a start with the key, when Bedrock is the app's
own. The [vault stays locked](vault.md#unlocking) in any other. An installed
Pi adds no such word, so a packaged root on its store still runs unchecked.
`garden activate` of a refused root commits, and the restart then falls
back to good.

Without services the desktop and its files still open. Its gateway can
still list cells and halt, but not inspect slots, stage or choose.
Approve a store that lost its key by staging and activating again on a
management boot.

**Limits.** An editable slot's own checksum proves no owner decision. The
approval authorizes a choice previously made under this key. It cannot
distinguish an old genuine disk from an intentional return. A whole profile copied with its key carries that
trust with it. A disk alone conveys no such authority to a new installation.
Protecting against replacement of the key or foundation, or requiring
freshness across restores, needs trust outside the replaced state.
Do not add a second mutable boot record just to reopen a choice.

The [approval study](measurements/approval-study.md) compares this
with the build rows it replaced and with a digest kept outside the store.
The [cutover plan](source_plan.md#making-build-results-disposable)
keeps authenticated compiler rows for reuse and collection. Device
identity, vault protection, membership and foundation approval remain
independent.

### Preparing and starting software

**G4 target. Preparing software is a service. Starting software is a
primitive.** A running program has everything it needs to start its
declared dependencies. Obtaining additional software is an explicit
operation through resources the caller supplies.

Music Box can start its encoder for the first time offline, after the
compiler and launcher have exited. Home can open a drawing made by an
editor written after Home shipped. Only Home needs to ask for software.

```mermaid
flowchart LR
    H[Home] -->|Entry H and expected OpenFile declaration| P[Preparation service]
    P -->|cap prog OpenFile or diagnostic| H
    H -->|Prepared opener and scoped OpenFile| A[Cell admission]
    M[Music Box] -->|Encoder P and recording| A
    A -->|Start with chosen dependencies| C[Child]
```

When the system builder chooses an implementation, pass the prepared
entry directly, for example an optional model with separately retained
weights. When the running program chooses, give it a preparation service
over an ordinary Channel. A fixed appliance can omit both the service
and the compiler. A child inherits no implicit resolver.

Preparation can reuse an approved build, compile locally or obtain a
result elsewhere. Verify the complete choice before returning a local
reference. Missing required dependencies fail preparation. Report the
reason to the caller, which can keep the previous program running.
Cancellation and abandoned replies follow ordinary Channel and resource
ownership. Preparation starts no cell of the selected program.

### Program capabilities in G

[G program capabilities](lang.md#cells) let a launcher receive an opener
prepared for a selected drawing. It can use the same opener twice with
independent file grants. Each child can outlive the opener handle.

```g
fn open editor cap prog OpenFile, first OpenFile, second OpenFile -> opt cell, opt cell = {
  let a = spawn prog editor first
  let b = spawn prog editor second
  drop editor
  return a, b
}
```

| Value | Meaning | Ownership |
|---|---|---|
| `prog T` or `prog0` | Code identity within the caller's selection | Copy, encode and store 32 bytes |
| `cap prog T` or `cap prog0` | One exact prepared entry | Own one eight-byte local handle. Move it through a Channel or drop it |
| `cell` | One admitted execution | Observe completion or drop to stop it |

`spawn prog` borrows the target in place through admission. Success and
refusal both leave it usable. The argument moves as usual. A single
handle cannot also move in the argument. The child takes its own hold
before the caller can release the entry. Repeated starts need no clone.

The handle names the entry directly. Omit a second code hash and a
selection search for this case. Check any requested identity when
binding the preparation reply to the approved result. Keep H separately
for **Show Source**. A matching argument type alone cannot establish
which application the person chose.

Only a live local owner can pass the capability. Never encode it into a
session, boot record or remote request. Reopen the retained choice on
the receiving instance. [Compiler and transfer checks](lang_plan.md#starting-a-prepared-child)

## Executable lifetime

[Managed program spawns](source-build.md#where-a8g-and-g2-meet)
from a runtime miss hold one entry and the resources reachable from it.
[Independent admission](m6.md#5-cells-at-run-time) can borrow a Program
and keep its entry under a separate budget. Both boot paths do this. Bare launches
still use the boot catalog. [Removal plan](source_plan.md#retiring-the-executable-catalog)

Music Box starts Export and hands its Cell to another owner. Music Box
exits. Export can still start Encoder after collection. Synthesizer is
outside Export's selection even while another user keeps the whole
build available.

```mermaid
flowchart LR
    A[Music Box cell] -->|Entry 0| M
    B[Surviving export cell] -->|Entry 1| E
    subgraph S[One immutable selection]
        M[Music Box] -->|Index 1| E[Export]
        M -->|Index 2| Y[Synthesizer]
        E -->|Index 3| C[Encoder]
        Y -->|Index 3| C
    end
```

| What I hold | What it keeps |
|---|---|
| Source hash H or typed `prog` value P | Identity only. Copying either creates no pin, executable hold or grant. |
| Pending start | An opaque reference to the exact choice until admission or abandonment. |
| Running cell | Its own entry and reachable resources, independent of the parent's lifetime. A same-image fork keeps the same entry. |
| Retained choice | Exact backing content through collection and restart, even after the last cell exits. |
| Optional cache | Its own disposable reference. Eviction leaves all other owners alone. |

Indexes describe reachability. Only owners hold references. On a change
to the set of live entry points, walk their union with a bounded worklist
and visited set. Release resources that left the union. Shared workers,
self references and cycles need no recursive destruction or owning
links between rows. Keep the small table unchanged. A live owner of
one branch cannot start an unrelated sibling by guessing its P.

**Bedrock ownership.** The table holds one charged object per row.
Each entry with owners caches its reachable bits, computed at first
acquisition. At last release, combine the remaining sets and drop images
outside that union. Retain the immutable B values and direct indexes
until all entries are idle. A new root owner can restore missing images
after an exact table match. An image owns frozen bytes, any asset table
and the runtime artifact of a program that is not linked against
Bedrock's own, shared across selections. Two non-owning indexes find candidates
by digest. Neither can resolve a code hash for a caller.

**Start.** Keep `prog T` as the 32-byte code identity and preserve
`spawn prog`. For a bare P, even one received as data, Bedrock checks
the caller's reachable entries during `CELL_SPAWN`. A hit needs one
operation and no temporary program handle. An explicitly prepared
start uses its exact reference even when the caller knows another
binding for P. The reference alone supplies no grants, data, label,
independent budget or right to replace a cell.

**Absence is final.** A bare P outside that set gives `None`, even if
another cell is running it or a build is cached. Receiving P cannot
extend the set. To convey a particular choice, transfer its live
reference with the required rights. That permits starting just the
selected entry. The child receives its reachable dependencies.
Losing a promised dependency is an invariant failure. Spawn never
searches beyond the selection, compiles, fetches a new build or retries.

**Admission.** Frozen Memory alone cannot authorize execution.
Verify the actual bytes and bindings at preparation. Check the exact
program, structural argument type, names, rights and budget at start.
Evaluate the argument once. Take the child's holds before releasing
the pending reference. Preserve the [two ownership rules](#two-ways-to-start-a-program)
on refusal and the normal wait for child startup after admission.

## Who owns the argument

The program owns its [entry argument](lang.md#cells). The runtime registers
incoming ends before global initialization. Queued messages wait for
explicit demand. The runtime retains no extra owner after delivery.
If a helper drops the only request reader, the
parent can observe closure while the worker still computes. Keep the
Cell for the result.

### Delivery and failure

The [spawn request](../cell/sys.h) distinguishes no argument (zero
address) from an empty array (nonzero address, zero bytes). Entries in
the same binary and separately compiled programs receive a Channel value
in the first completion event without an extra Channel. Validate lengths,
option tags and ordered attachment kinds and directions. After admission,
even a fault before `CELL_READY` releases transferred handles without
returning them. [Startup costs](measurements/program-arguments.md)

### Desktop grants

[Init](../apps/init.c) constructs [`std.start.Grants`](../src/std/start.g)
for desktop clients. Each optional connection has a writer and a reader
in scene, clipboard and vault order. All three use six of the eight
[attachment slots](../cell/sys.h). Only scene ends retain DUPLICATE
and TRANSFER. The desktop caller supplies each connection according to
the launch request. The program's type cannot authorize a grant.

Each opener takes a mutable reference and consumes only its own pair.
Either order works. On refusal init retains its scene end and can
retry the prepared argument. Abandoning the argument closes its ends.
The [clipboard](clipboard.md) returns its slot after retiring the
reader. Init holds the [vault](vault.md) peer until it can publish the
started incarnation, then orders retirement before the next grant.

Home's control protocol, the first cell's initial grants and the
desktop's `Services` exchange have separate recipients and lifetimes.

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

For a [session file](sessions_plan.md#opening-a-session-file), select
the opening function that can resume work from rest. A Sketch view
that expects an existing subscription cannot do that on its own.
The opening function can start the drawing owner, give the view a
subscription and keep file access with the owner. Try the ordinary
`OpenFile` convention first. Include the resolved FileRef, expected
revision and source selection with the scoped access. If the caller
still has to construct stroke, subscription or save channels, move
that assembly behind the entry in G. A second editor must be able
to use the same public declaration.

Start with a few conventions as real callers need them. A program can
take nothing, a window connection, an open-file request or an authorized
session connection. These are examples of library protocols. Each
desktop chooses which ones to support. Avoid a universal service port
and a record of every optional capability a desktop might offer.

Give each program the simplest [input](spaces.md#settings-as-documents)
it needs. A fixed display can compile in its palette. When a caller
chooses, construct a `Palette` in G and pass it by value. For live
changes supply a Channel of complete replacements. Validate before
switching. Keep the last usable palette on a bad update or closure.
The [same display](measurements/typed-palette.md) can run offline
without a file service or compiler regardless of how the sender chose
the colors. Only a program that needs the document gets a scoped
session. Keep palette policy out of the compositor and launch protocol.

### Supply an unfamiliar resource

A resource is an ordinary value. A provider is a function that constructs
one. [`std.fs.subtree`](../src/std/fs.g) opens a scoped session that a
caller can move to a client. [`std.ui.windowon`](../src/std/ui.g) turns
supplied scene endpoints into a window inside the client.

[Standalone Sketch](../src/sketch.g) accepts desktop grants with a
scene connection. Home needs no knowledge of the drawing's edit writer
or ordered stroke reader. The [source graph](source.md#sharing-source-by-hash)
brings the drawing provider along because the entry calls it.
[Private sheet and offline pin tests](running.md#sketch)

Choose the owner by how long the drawing must live. The private
drawing coroutine owns one [persistent buffer](lang.md#persistent-roots)
of ordered segments. Its entry calls the view with a new window and
subscription. The first batches rebuild the picture, then the same
stream carries live edits. Only the buffer survives a restart under
the same application label. The pen, pixels and reader position belong
to this run.

```mermaid
flowchart LR
  H["Desktop"] -->|Scene connection| V
  subgraph P["Private Sketch cell"]
    V["View and pen"] -->|Blue line, then lift| D["Drawing coroutine"]
    D -->|Append segments and commit on lift| B["Persistent paper"]
    B -->|History| D
    D -->|Replay and live strokes| V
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
client works. Use the [ordinary replacement rules](source.md#replacing-an-app)
for its incarnation and data. For a live handover the session supplies a
fresh subscription to the same drawing. The new view replays the strokes
and starts with its own pen.

**Acceptance target.** Keep the old view available until a shown frame
contains the intended replacement. Check [scene support](m4.md#opening-a-connection)
before submission. Distinguish starting a child, opening its connection
and showing its view. A [frame acknowledgement](../src/std/scene/host.g)
can cover a partial flush or a hidden client. Test whether the existing
display snapshot and shown frame can establish a complete presentation
for the right client generation. Ignore stale completions. Avoid waiting
for a visible frame while keeping the candidate permanently hidden.

If the candidate fails or there is no room to stage it, keep the working
view. Switch input once and retire the old scene after success.
The desktop and session policy can be functions in one G program.
Keep restricted grants with their authorized recipients. This handover
applies to replaceable views. It gives no second writer to a file and
does not undo an already published [session update](home.md#opening-work-and-programs).

### Bind a shared program

The caller can present a [function name](source.md#11-finding-programs),
a comment or a file chosen by the person.

1. **Resolve the entry.** Keep the exact function source hash from
   selection through launch. Recover arity and declared types from the
   immutable closure even on a cache hit. A code hash cannot distinguish
   all declared protocols.
2. **Recognize a whole protocol.** Start with a small set of declared
   argument types the caller supports. Keep public declarations small.
   Match the exact source identity of the declaration and its generic
   arguments before offering a binding. An unfamiliar record stays
   opaque even if every field looks familiar. Explain which argument is missing
   and let the person [write a launch function](home.md#when-home-cannot-run-a-function).
3. **Choose where to run.** Keep [placement](machines_plan.md#22-choosing-a-machine-is-a-service)
   constraints such as GPU memory with the run. Construct the grants
   where the program runs with an ordinary typed call. Local
   transferability implies nothing about transfer between machines.
4. **[Prepare](source_plan.md#preparing-the-selected-function).** Make
   the selected program available before retiring working software or
   moving private resources. The launcher can report a failed build
   and let the person keep working. Preparing code starts no cell of
   the selected program.
5. **Start or replace.** Run the exact revision selected. Check the
   executable interface and each attachment's direction and rights.
   A provider enforces the approved scope and rights. A familiar protocol grants
   no authority by itself.

Use [ordinary G starts](#two-ways-to-start-a-program). A launcher can
spawn a child when they share a lifetime and budget. For work that
must outlive Home, let the responsible supervisor start it with the
appropriate funding. Keep file, window and invitation arguments in G.
Opening another kind of work should require no new role or argument
case in init.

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

## One desktop recovery

For current ownership, grant checks and recovery order see the
[source desktop handoff](source.md#desktop-recovery).
The [isolated G supervisor](../src/tests/display_lend.g)
already recovers the in-memory Display and scene page after an early
return and a fault with both grants. [Run it](running.md#tests-by-subsystem).

[Run the two-display test](running.md#sketch-on-independent-displays).
Alice and Bob are drawing together. Alice's display
owner faults. Bob adds a line while her screen is blank. Alice's next
window shows both lines exactly once. Her pen is lifted. The drawing service, its
connection to Bob, the clipboard and a headless counter keep running.
The [test](../src/tests/reopen.g) and Home use the same
[supervision loop](../src/sys/desktop/root.g). The test starts each
device owner and the application with committed data using independent
RAM shares. The drawing owns no display grant.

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
  D-->>A: Scene Channel closes
  A-->>L: Cell ends
  B->>S: Add a line
  Note over R,D: Collect Cell result and both loans in any order
  R->>D: Start again with returned loans and fresh connections
  R-->>L: New scene available
  alt Alice still wants the window
    L->>S: Subscribe from the first stroke
    L->>A: Start with a new scene and subscription
    S-->>A: History including Bob's line, then live edits
  else Alice closed during the outage
    Note over L,A: Leave the window closed
  end
  D-->>R: Replacement frame shown
```

### One display attempt

[Init](../apps/init.c) hands Home's Cell to
[the desktop root](../src/sys/desktop/root.g). The root alone decides
whether to request another attempt. Init retains the launch identity
for checking the Display borrower and retiring the old attachments.
The [handoff](source.md#desktop-services-and-authority) waits for
returned grants and client completion. On packaged boots init keeps
the display owner's Cell and [collects it directly](source_plan.md#supervise-each-launch-once).

Retire each scene or GPU attachment by its own identity. A Channel
that wholly owns a connection can signal its end by closing. Keep
explicit revocation where a client can close a sender and retain other
resources. Drain outstanding use before reuse, including GPU fences.
A late GONE for an old view must never revoke a replacement in the
same slot. [Scene attachment](../src/std/scene/host.g) · [GPU streams](../src/sys/gpu.g)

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
