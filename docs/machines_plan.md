# Running Garden on other machines

## One Garden across many instances

Sign in to Home in two VMs on the same Mac and approve both devices
for the same personal Space. After sync both show the same shared
projects and files. Both list two instances. Start three hosted instances
and sign them in to the same account. Every connected Home now lists five,
including any that run without a desktop. Each display can show a
different page. Each instance runs its own tree of cells.

This is [one Garden](project.md#the-vision). A personal [Space](spaces.md)
can hold my index. [Source hashes](sharing_plan.md#share-a-function-or-namespace)
mean the same thing everywhere. Project names belong to the people
sharing that collection. Each installation keeps its own system choice
and device settings. I can begin offline and add a Playbit account later.
Signing in can locate my Garden. A trusted device or recovery procedure
must authorize access to its private data. I can run a hosted worker
with just its job inputs.

Test [settings as documents](spaces.md#settings-as-documents) on two
desktops using the same Appearance file. Change it offline and reconnect.
Check that both can see the edit, each keeps its display calibration
and a third desktop using a copy stays unchanged. Joining the Space
alone must never activate a program or reconfigure a device.

Now run a test on the Mac in the studio from a laptop. The studio Mac
has an instance called `dev`. [This works between two Macs](m6.md#an-instance-on-another-machine).

```sh
garden boot -n studio/dev
garden run -n studio/dev -w 10 tests.hello.main
garden cells -n studio/dev
garden halt -n studio/dev
```

Use `dev` locally or `playbit/dev` on a hosted machine. The same CLI
and MCP operations should work wherever the system offers them.
Our first [hosted workload](#hosted-garden-for-development) is building
and testing Garden itself. Hosted management can proceed before
cross-machine Channels or account sync.

Remote management and [direct Channels](#25-paths) can proceed
independently. Two running programs can talk before a G program can
start a remote worker. Booting an instance and starting a worker
have different owners and lifetimes.
Neither moves a running cell ([migration](hypercell.md)).

The earlier placement and link decisions date from 2026-12-10.
**Guess** marks claims that need checking. Retire this plan after moving
the results into the permanent documents.

[Channels between machines](concurrency.md#61-channels-between-machines) ·
[Mailbox protocol](mailbox.md) · [AP wire protocol](../ap/protocol.md) ·
[QUIC cell](quic.md) · [The G model](llm_plan.md)

## 1) Where Garden stands

- The [Mac CLI and MCP](m6.md#7-garden-on-the-mac) share the agent
  protocol. [Instance](../host/macos/cli/port.swift) derives local socket,
  PID, console and store paths from the name. Boot launches
  [vzrun](vzrun.md). [Remote names](../host/macos/cli/remote.swift)
  select a host and an instance there.
- The [trusted G first cell](system.md#booting-a-staged-system-offline)
  can start a staged headless root and confirm it offline. A system can
  run without the desktop, Source or an agent gateway.
- A `prog` value is a program's code hash, 32 bytes, and an instance
  builds it only from source it already holds (apps/source.c). Source is
  shared by another hash, the source hash, which an instance fetches from
  a publisher that is online, directly or through the AP
  ([source.md](source.md#sharing-source-by-hash)). A blob is fetched by
  its hash. Remote worker placement uses both hashes (step 5).
- `CELL_SPAWN` starts a root on an Instance capability with a share of
  memory, `ram_share`. `SYS_CELL_CHECK` asks whether a start would be
  admitted without making it (cell/sys.h, `struct sys_cell_spawn`).
- An instance connects out to the AP over QUIC, and the AP relays
  messages between the members of a topic. The QUIC cell connects out and
  does not listen for connections (cell/quic.h).
- Two link cells relay between local Channels over a simulated path
  (step 2) or a topic on the authenticated AP connection (step 3).

## 2) The design

### Finding the running instances

[Home](home.md) uses the [account view](../ap/guest.md#instance-discovery)
that the placer can later consume. Sign-in and connectivity drive
membership in the AP cell. A headless instance needs neither Home nor a
gateway for discovery. A disconnected Home shows just its offline local row.

```mermaid
flowchart LR
  M["Two VMs on one Mac"] -->|Sign in| A["One account"]
  H["Three hosted VMs"] -->|Sign in| A
  A -->|Current membership and changes| L["Instances in each Home<br/>five rows"]
  S["Space authority"] -->|Approve selected devices| R["Enrolled replicas"]
  R <-->|Sync within grants| T["Other enrolled replicas"]
```

The AP's [Joined and Presence](../ap/protocol.md) supply a snapshot
followed by ordered changes. A peer ID lasts one topic
membership. A rejoin can change it within a boot. Keep one row per
running instance, including the local one. A reboot starts a new
instance even if the name and disk are reused. Never apply an old
selection or cell action to a new boot. Listing an instance grants no
right to inspect it, run code or read its data.

Keep a [saved machine](spaces.md#what-a-fileref-names) across boots.
Resolve it to a verified device and current boot before acting.
A nearby peer can be available for one conversation without joining
the account list. A saved service can move to a different machine.
Check the provider, protocol and permission again on reconnect. A lost
job reply needs a receipt or an explicit decision before resubmission.

Keep discovery independent of replication. Today the
[store binding](../src/sys/ap/store.g) requires a unique other peer in
its topic. A third member of the account there prevents pairing.
Measure convergence with three instances before choosing how to
connect replicas. Membership changes alone must never delete data.

### Managing an instance

`studio/dev` selects a host and a boot configuration there, even before
guest sign-in. Keep the short local spelling. A missing remote must
fail explicitly even if a local configuration has the same name.
Authenticate the caller and check access to the target before acting.
The name grants no authority and creates no account namespace.

In [Home](source_plan.md#the-installed-development-garden), the
**Use this system on…** menu lists **This instance** and authorized
targets. Choosing **RPi5-a** requests one exact build for that installation.
Resolve the reviewed entry once. Prepare for the target's foundation and
grants. Reject incompatible platform inputs without rewriting the source.
Bind approval to the installation identity and observed boot state. Refuse
a reused name or stale choice. Only the target's boot owner commits it.
Leave the editor's instance running its own system. Report success after
durable selection there. Following a [deployment ref](#deploy-a-facility-map)
across updates is a separate, explicit choice.

| Who answers | Operations | Lifetime |
|---|---|---|
| Host | List, boot, halt, read console, connect and explicitly destroy | The name, boot configuration and store can survive many runs. |
| Running instance | Start and stop apps, inspect cells, prepare and choose the next boot | Each boot has its own agent stream and Cell identities. |
| G program placing a worker | `spawn prog` with a place, then Channel operations | The owning handle and the link lease bound the worker's lifetime (2.4). |

Keep host operations usable when a root omits the gateway or fails
before opening it. Report host state, agent availability and the root's
own readiness separately. Prefer orderly shutdown and report failure
if the host cannot establish a clean halt. An ordinary halt preserves
the store. Destruction is a separate, explicit operation. A disposable
boot discards only its disposable state.

The host opens an authorized stream to the existing agent port. Reuse
the [agent records](../cell/agent.h) and keep app labels and desktop
roles inside Garden. Report unavailable services explicitly.

```mermaid
sequenceDiagram
  participant C as Laptop CLI
  participant H as Host studio
  participant G as Instance dev
  C->>H: Boot dev with its saved store
  H->>G: Start selected system
  C->>H: Connect to dev
  H-->>C: Agent stream for this boot
  C->>G: Run tests.hello.main and request completion
  G-->>C: STARTED 4/9, DONE
  G-->>C: COMPLETED 4/9, code 0
  C->>H: Halt dev
  H-->>C: Stopped, store retained
```

The studio instance owns the application. Disconnecting the laptop ends
observation and leaves the application running. If the client loses the
reply to a start, replacement, boot choice or restart, the outcome is unknown.
Reconnect to inspect before deciding what to do. Never replay the
request automatically on a new stream. A [provider allocation](#recording-usage)
has a durable request ID of its own.

### Run where the source lives

`garden run` and `garden_run` use the destination's graph and
[checked start](source-build.md#selecting-a-runtime). A named run takes
[one agent turn](measurements/run-at-source.md) on a cold or warm cache.
The CLI can prepare a missing closure by source hash before that turn.
Use explicit build or push to export or upload a binary.

For a server use the desktop's [next boot choice](source_plan.md#choosing-a-system-build).
Restart when ready. The root reports its first useful result to the
[boot owner](system.md#two-handoffs-and-one-confirmation). Starting the
VM or trying a build by hash cannot confirm it.

### Deploy a facility map

**Proposed experience.** The company's Garden lists **Lobby** beside
its workstations. I insert a [prepared SD card](system.md#reusable-boot-media)
in a Raspberry Pi 5 and turn it on. The map fills the touchscreen,
even with the network unplugged. No sign-in or desktop intervenes.
Lobby reports its state when it connects.

I fix a bug in the map, try the change in a window and click **Deploy
to Lobby**. The map updates on that screen. Editing the same source
again leaves Lobby alone. Later I can deploy a different program to
that Pi without reimaging the card or reinstalling Bedrock.

Use a dedicated Source ref in the company's Garden for Lobby's
desired root. The installation follows that ref and a chosen entry
across reboots, independent of the current connection or Cell
incarnation. Deploy advances the ref to the reviewed commit with the
expected old value. Resolve the entry once at that commit. Sharing
the code, signing in or having write access to
the map files cannot select the machine's next system.

```mermaid
sequenceDiagram
  participant E as Editor
  participant R as Lobby root ref
  participant B as Authorized boot owner
  participant M as Map
  E->>R: Advance from reviewed base to selected revision
  R-->>B: Desired root and revision
  Note over B: Use the supplied result reference if available
  B->>B: Verify and retain exact boot dependencies locally
  B->>B: Recheck desired revision and commit next boot
  B-->>E: Selected locally
  B->>B: Restart when ready
  B->>M: Display, touch and read-only map session
  M-->>B: Map shown and input ready
  B-->>E: Confirmed build on Lobby
```

**Keep the running system small.** A G root can present directly.
Supply touch input, display output, any renderer it uses and a
[`std.fs.readonly` session](file_system.md#1-identities-sharing-and-authority)
for the map subtree. Keep write authority with the publisher. Changing
the current map data needs no code deployment. Keep a usable local
revision across disconnection. Omit Home, the compositor and development
tools. Omit the GPU cell when neither rendering nor compute needs it.
Measure the host and image too. A service that never starts can still
cost disk space or reserve RAM.

**Separate delivery from use.** The map itself needs no network grant.
Remote updates and live data sync still need a reachable machine owner
or an explicitly supplied service. An entirely disconnected installation
continues locally and can take an update on reconnection or by local
transfer. Use [authorized management](#managing-an-instance) and
[local selection](source_plan.md#choosing-a-system-build). On a
compiler-free target, publish a [prepared result](sharing_plan.md#reusing-a-build-from-another-machine)
with the desired revision. Deliver it even if the Mac disconnects.
Check that it covers the selected entry and the actual target. A late
result cannot rewind the desired ref. A ref update alone cannot authorize
executable bytes or expand the installed grants.

**Show what actually runs.** Distinguish the desired revision, locally
selected next boot, running build and confirmed build. A ref update
can succeed while Lobby is offline. Ignore stale deliveries
and repeated notifications. After a power cut, boot offline with the
builder stopped and its cache evicted. Open a different floor for the
first time and verify the actual decoder chosen by the [retained
selection](system.md#retaining-a-selection), including after rollback.
On missing dependencies or incompatible
grants keep the working build. On failed startup fall back and report
the failed selection. Never reselect it merely on reconnect.
Retry explicitly or on a new selection. A return updates the desired
choice too, so a later sync cannot quietly undo it.

### 2.1 Where a cell runs is a capability

**Decided:** a spawn can say where the new cell runs: the spawner's
machine, a named one, or a kind of machine, optionally within a set such
as "my own machines" or "Playbit's cloud".

- The place is an Instance capability. A program starts cells only on
  the instances it holds a capability to, so "my own machines" and
  "Playbit's cloud" are sets of capabilities, not names Bedrock knows.
- The new cell is a root on that instance, not a child. A child runs on
  its spawner's slot and share of memory, which are one instance's. It is
  the root of a new hypercell, joined to its spawner by Channels alone.
- In G it is `spawn prog` that takes a place. A `spawn cell` child stays
  with its spawner ([cells_plan.md](cells_plan.md#21-what-spawn-cell-promises)).
- A refused start is `None`, as a refused `spawn prog` is today. It never
  ends the spawner.
- At first a cell started elsewhere is an unnamed worker. It keeps no
  persistent roots, and its state arrives by Channel or by hash.

### 2.2 Choosing a machine is a service

A program that wants "a GPU and 8 GiB" asks a placer, which is a cell and
answers with an Instance capability. Bedrock learns no language of
constraints.

- Start from the [same live instances as Home](#finding-the-running-instances).
  Obtain facts such as memory and GPU from eligible candidates and
  check placement authority separately.
- The choice is a small G function that a person can replace.
- Check where the [resource arguments](system.md#bind-a-shared-program)
  can be supplied. For example, a training job needs access to its
  dataset and output directory as well as a GPU. Prefer an eligible
  instance that already has the data. Open fresh scoped connections
  there. A FileRef identifies the selection but only
  an authorized provider can supply access.
- Put job-specific configuration in a [G launch function](system.md#what-a-program-needs).
  For example, select a training entry by hash and ask for 80 GiB of
  GPU memory. The placer chooses a suitable destination. The authored
  function can choose the model and epoch count and call the trainer
  with the supplied grants. The CLI need not inspect the trainer's
  private record or turn arbitrary fields into flags.
- For Playbit's cloud the placer starts an instance of a named size. It
  does not pick from a pool, and a price needs a name.
- `ram_share` carries "8 GiB for me", and `SYS_CELL_CHECK` asks a
  candidate whether it would admit the start.

### 2.3 The network is a cell

Each instance runs a link cell. It holds the local end of every Channel
that crosses and relays its messages to the link cell of the other
instance. Bedrock sees local Channels on both sides and does not change.
[The rules a link keeps](concurrency.md#61-channels-between-machines)

[The link](../src/sys/link.g) receives Channel 0's reader at spawn.
It takes one opening offer at a time and requests each attached value
when its four-record window has room. The [link tests](../src/tests/link.g)
cover prefilled offers, live traffic, stalled sinks, retries and close.

```mermaid
sequenceDiagram
  participant A as cell A
  participant L1 as link cell, machine 1
  participant L2 as link cell, machine 2
  participant B as cell B
  A->>L1: message on a local Channel
  Note over A: the send is complete, which says accepted
  L1->>L2: frame with Channel id, sequence number, bytes
  L2->>B: message on a local Channel
  L2-->>L1: credit, and the highest sequence number delivered
  B->>L2: the answer
  L2->>L1: frame
  L1->>A: the answer, which says B has it
```

| In a message | Crosses machines |
|---|---|
| Plain values, `prog` hashes | Yes |
| `wchan T`, `rchan T` | Yes. The link cell keeps the end and gives the far side an end of a new local Channel. A third machine is reached through the first, at first. |
| Frozen Memory, blobs | By hash, fetched on the far side. Later, by need. |
| Shared Memory, `cap Space` with WRITE, Display, Input, Clipboard, `cell` | No |

- **Counts.** A link cell holds one capability for all the holders on the
  far side and drops it when their count reaches zero, so a Channel
  closes by holder count across machines as it does on one.
- **The compiler checks the type.** A spawn with a place takes a channel
  whose message type may cross machines, a stricter form of today's rule
  for crossing cells (`E025`, `E029`). Until that rule exists the link
  cell refuses what it cannot carry, after the send completed.
- **Flow.** A link relays a direction only as fast as the far side takes
  it, by credit. A sender that outruns it waits for room (step 1).

### 2.4 A lost link

**Decided:** a lost link closes its Channels only after a grace lease,
long enough for "a machine that lost wifi for a few seconds or had its
ethernet cable moved to a different switch port".

- Inside the lease the link resumes each direction by sequence number, so
  every message arrives once and in order, and the pause reads as a slow
  peer.
- **The lease is the far cell's leave to run, renewed by an exchange.** A
  hypercell started over the link runs only while its instance holds a
  term from the spawner's. The far link cell asks and the near one
  answers. An answered ask extends the term to T after the far side sent
  it, by the far side's clock. The near side closes its ends no sooner
  than T plus a margin after the last answer it sent, by its own clock.
- An ask is sent before its answer, so the far term ends first whichever
  side noticed the loss and when, and when only one direction is cut.
  Neither side reads the other's clock. The margin covers the two clocks'
  difference in rate over T and the time the far instance takes to end
  the cell.
- When its term ends, the far instance ends the hypercell. A path that
  returns after that finds the cell ended, and the near side closes at
  once. A spawner that hears CLOSED and starts a replacement then never
  runs beside the old cell.
- A cell lost this way ends with a status of its own, "lost".
- A close is final. A later connection is a new link and reopens nothing.
- **Guess:** QUIC connection migration would carry a link across a
  change of network without a pause. docs/quic.md does not say the QUIC
  cell has it.

### 2.5 Paths

Prefer a verified direct path. The AP can help with rendezvous and relay
where available. Two strangers on a LAN must be able to communicate
without it. Start by proving reachability between two actual Mac hosts.
The guest NIC uses NAT and today's QUIC cell only connects out.

- **The relay** needs nothing new of QUIC, since both instances connect
  out. A link's frames are small, as a topic's messages are expected to
  be, and bulk data goes through the blob store by hash.
- **Sealed frames.** The two instances seal a link's frames so that the
  relay cannot read them. [Account derivation and handshake](../ap/guest.md#channels-between-instances)
- **A direct path** needs its own reviewed [offline pairing](pairing_plan.md). Discovery
  suggests a route. Both people approve the scope of the conversation.
  The AP adapter's shared account key is unavailable here. Retain the
  [same link state](concurrency.md#across-two-instances) across path
  changes to the same verified peer within the lease.
- **rdma-anywhere** ([nbald/rdma-anywhere](https://github.com/nbald/rdma-anywhere))
  was read and set aside: it needs a Thunderbolt cable, a kernel
  extension with SIP off on a Mac, and is GPL-2.0. Its one-sided read and
  write would suit fetching the pages of a frozen object. That waits for
  a measurement that says the copy is what costs. **Guess:** macOS has
  RDMA over Thunderbolt 5 of its own since 26.2.

### 2.6 Playbit's cloud

[Home runs one test](home.md#hosted-workers) on a disposable worker in the
[integration test](../tests/hosted-ap.py). It
shows the acting account, size and maximum duration. The worker appears
in Instances and in another authorized Home. The result stays in my
project after the worker goes away, with the usage that was recorded.
Record it now. Collect no payment. The provider also supports a
[configured named instance](hosting.md#a-named-instance). The production
service and a choice of arbitrary branch tests in Home remain open.

**First useful hosted run.** Today [Home's keeper](../src/sys/home/workers.g)
builds `tests.hello.main` locally at the graph's main root and uploads it.
Qualify that path from an installed Home through an admitted AP stream
to one internal Nitro parent. The [Graviton runs](measurements/hosted-graviton.md)
and the local AP fixture exercise different parts of this path. Verify the
AP-to-provider connection, account isolation, quotas, recorded usage,
lost replies, independent expiry and teardown before offering it to others.

Then let a person run the same [project test](home.md#agents-in-a-projects-branch)
locally or on a Playbit worker. Show the destination, inputs leaving the
instance, acting account and budget before sending. Local stays usable
offline. Editing or running locally grants no hosted use. Pin the same
program, assets, expected output and revision. Keep the verdict and
usage beside that revision in the existing review, even after another
save. Compare time and local CPU from edit to result. Move compilation
to the worker for batches and measure cold, unchanged and one-edit runs.
Avoid a separate cloud-only test command, project or result format.

Computing is a resource a program can be given. The provider supplies
a machine, the account authorizes its use and the program runs by the
same mechanisms as on a machine I own.

```mermaid
sequenceDiagram
    participant D as Development tool
    participant G as Trusted G launcher
    participant A as AP
    participant H as Playbit host service
    participant W as Garden worker
    D->>G: Request small worker for ten minutes
    G->>A: OpenService playbit.host/1
    A->>H: Open for authenticated account
    H-->>G: Opened through AP
    G->>H: Acquire with request ID through AP
    H->>H: Reserve capacity and record owner
    H->>W: Boot selected root
    H-->>G: Allocation and ready boot
    G-->>D: Scoped use of this worker
    D->>G: Run test batch
    G->>W: Existing program operations via AP and host
    W-->>G: Output and exact completions via host and AP
    G-->>D: Results
    G->>H: Release through AP
    H->>W: Stop and reclaim
    H->>H: Finalize usage once
```

**Who may spend.** Supply a bounded request Channel as an ordinary
G argument. The [placer](#22-choosing-a-machine-is-a-service) can use
a local machine, one already granted or a provider. A trusted launcher
can give a tool one small worker for ten minutes. Limit each grant
across requests so repeated calls cannot exceed it. Giving someone use
of that worker grants no right to obtain another one. Settings can
express preferences. They cannot grant spending authority. Check the
account, grant, concurrency and duration at allocation and every wake.
On account change retire the old route and its pending authorizations.
Never charge a pending request to the newly signed-in account.

**One optional [AP service stream](../ap/protocol.md#service-streams).**
Start with `playbit.host/1`. Carry all hosting traffic through the AP,
including agent and compiler bytes. The service gets the canonical
account from admission. No client-supplied payer, second login, guest
account secret or customer SSH setup. The public AP protocol knows
nothing about instances, prices, builds or AWS. Keep existing HTTP/3
blob reads separate. Measure transfer before adding a direct path.

**One provider.** Start with a provisioned Graviton parent for trusted
internal workloads. The service owns available capacity. Accept a named
size, an allowed system, a maximum duration and a request ID. Reserve
or report busy. Return a stable allocation ID and the actual boot
identity. Distinguish booting, ready and failed. Support account-scoped listing,
inspection and idempotent release. Reuse [host operations](m6.md#an-instance-on-another-machine)
and the guest's agent records once connected. That port grants full
administration. Keep it with the trusted manager unless the caller owns
the whole worker. Keep the compiler batch stream separate. No scheduler,
remote testing API or provider policy in Bedrock.

#### Recording usage

Keep one durable record for each allocation. Use it for account inventory,
quota, recovery and usage history. No separate billing pipeline.

| When | Record and enforce |
|---|---|
| Before starting | In one transaction deduplicate by account and request ID, check limits, reserve and record the exact request, allocation ID, size, vCPUs, bytes of RAM and absolute deadline. |
| On readiness | Bind the actual boot and start the usage interval. A repeated request returns the same allocation and its current state, including terminal outcomes. Refuse changed parameters under the same ID. |
| On release, failure or expiry | Stop the worker, verify capacity returned and close the interval once. Keep the end time and reason. A failed provision consumes no user compute. |

Record reserved vCPU-seconds and memory byte-seconds from readiness
until the worker stops serving, including the idle grace period.
Exclude parent provisioning, unused host capacity and provider cleanup
from user usage. Cap the interval at the authorized deadline. Account
for leaked capacity separately until actually reclaimed. Keep prices
separate from usage. Counts refer to the VM reservation, independent
of cell memory shares.

Enforce expiry at the host even when the client or service disappears.
A disconnect ends observation. Reauthorize a reconnect and look up the
same request. Reconcile reservations with actual VMs by allocation ID
after interruption, including a crash between boot and recording readiness.
Resolve uncertainty before starting again or freeing capacity. A retry
of allocation never replays a cell start. Release is safe to repeat.
Test concurrent duplicates, lost replies, revocation and service
restarts at each transition.

#### Stopping an empty instance

**Named instances.** Keep the configuration, selected system and exclusive
store across boots. Allow more saved instances than running ones. I can
stop a server and change its size on its next boot. Destroying its store
is a separate explicit decision. Never propagate that as a deletion
of shared files or refs. A disposable worker releases its
temporary state when its job finishes, on explicit release or at expiry.

For a named instance with automatic stop enabled, try **30 seconds**
after the last workload cell exits. A sleeping, blocked or paused cell
keeps the machine warm. Include pending starts and work still returning a result.
Neither CPU utilization, a quiet console nor a disconnected client
indicates idleness. A person who wants immediate response can leave
their program running, consuming the reservation. Hard deadlines still
apply.

[Bedrock](../bedrock/main.c) already flushes and exits when the last
cell exits. Let a finished root do that immediately. On a managed
worker let the supervisor that admits work track the lifetime of
workloads and their descendants. Its own management loop and gateway must not
keep an empty machine running. Use existing completion and cleanup
events. Avoid scanning all cells, guessing from labels or adding a
Bedrock timer. The [first provider](hosting.md#a-named-instance) asks for the
live cells when its last launch ends and once more before it stops, and every
second while a program lives that it does not watch. An arbitrary root without a reliable empty signal needs
explicit shutdown or expiry.

```mermaid
stateDiagram-v2
    Stopped --> Starting: Authorized spawn and capacity
    Starting --> Running: Boot ready and start admitted
    Running --> Grace: Last workload ends
    Grace --> Running: New start admitted
    Grace --> Stopping: Still empty after 30 s
    Stopping --> Stopped: Store flushed and VM gone
    Starting --> Stopped: Boot failed and capacity reclaimed
```

Serialize the final empty check with closing admission to that boot.
A racing start either cancels the timer or waits for shutdown and
uses a fresh boot. Never issue it twice. Outside the stopped VM the
provider accepts an authorized spawn, obtains a new metered allocation
and boots the same configuration under the store lock. Coalesce
concurrent wakes. Surface quota or capacity failure. An explicit stop
disables automatic restart until the owner permits it. Listing and
inspection never wake a machine.

**Stopped means zero compute usage.** Retained storage is separate.
Keep stopped configurations in provider inventory, outside live AP
presence. Drop prior boot handles and reject stale actions on restart.

### Hosted Garden for development

**Built.** [Two Macs](measurements/remote-instances.md) and
[Garden on Firecracker](firecracker.md) use the same remote management
interface. On [Graviton](measurements/hosted-graviton.md), three small
VMs compiled 453 programs per minute versus 232 on one three-vCPU VM
in the measured batch. Even idle VMs reserved their vCPUs and memory.
The pilot uses direct and debug mode on a trusted Linux parent that can
access guest memory. Keep it to our own trusted jobs. Qualify isolation,
image verification and key delivery before private customer workloads.

A bare root runs Hello. A compiler takes a batch of inputs. A managed
worker runs init and a gateway. It accepts `push` and `start` by byte
digest without Source, a desktop or an installation key. A source
request requires a destination with [Source](#run-where-the-source-lives)
and a checked build path. Never translate a refused source request
into an implicit local build and upload. A future hosted
[installation](system.md#approving-a-system-on-one-instance) needs its
own private key outside images, shared blobs and CLI records. A clone
needs its own approval. Detecting stale volumes requires independent
trusted state.

**Next.** Start with [one change in a local Garden](system.md#d0-one-change-through-garden-alone).
Share a compatible development instance across branches with a bounded
budget. Keep project state across idle shutdown. A quiet editor or open
MCP connection alone need not reserve compute. Apply the
[empty check](#stopping-an-empty-instance) only where the supervisor
accounts for all work. Measure the local grace period separately.

Use the same G supervisor on another owned machine or a hosted worker.
Keep placement, account and payment decisions outside it. Obtain a worker,
build the misses from
[checked inputs](native_compiler_plan.md#shortening-the-development-cycle)
and run tests. The supervisor [judges each test](system.md#judging-a-test)
from one private group completion and its required evidence. The
[watched start](m6.md#targeted-completion-and-live-inspection) gives
the client the supervisor's exit. Keep individual outcomes with the job.
Bind each bounded result to the job, actual boot, revision and program.
Keep its verdict and reason separate from diagnostic text. A fault
without a trailing newline must never swallow the next result. Remove
console parsing for completion and any client scan of worker slots.
Keep child exits local. The AP needs no new operation.

Build where the tests run, so that only
inputs, diagnostics and requested results cross the link. That
[gave a result sooner](measurements/combined-test-batch.md) after an edit
than building here and uploading the programs. Preserve a local offline path.

For the pilot try one watched supervisor launch per disposable allocation.
Bind access to the allocation and actual Garden boot before forwarding
requests. A restart can reuse a cell index and incarnation. Keep the watch
on the worker side of an AP disconnect and retain the bounded batch result
for authorized retrieval. Deduplicating allocation alone cannot prevent
a second launch. If the watch itself is lost and the outcome cannot be
recovered, report it as unknown. Drain accepted work before an idle halt.

### Sharing large public inputs

Two instances on one host use the same 33.5 GB [model](llm_plan.md).
The goal is to store the immutable weights once while each instance
keeps its own programs, conversations and writes. The host cache is
optional. A cache hit grants no access, retention promise or boot approval.

**Clone a sealed store.** A guest with no network, vault or account puts
the input into an empty store once and halts. Each new instance boots its
own copy-on-write clone of that file. The clones name the same disk
extents, and what a guest writes goes to extents of its own.
[Measured](measurements/shared-storage.md) with every byte read from two
guests, a clone adds 0.4 MB of disk for the 33.5 GB model. This needs no
change to Garden: the reader names the v1 [Blob ID](blobs.md), and each
guest's store checks each block it loads.

```mermaid
flowchart LR
  I[Public input] -->|one put, no network| T[Sealed store]
  T -->|clone| A["Instance A • own writes, grants and quota"]
  T -->|clone| B["Instance B • own writes, grants and quota"]
  A -->|"block fails its hash"| R[That reader ends]
```

- **Lifetime.** A clone holds the bytes by itself. Deleting the sealed
  store or another instance takes nothing from it, so it keeps its offline
  promise. The disk gets the bytes back when the last clone goes.
- **Charge.** Each instance's volume counts the whole input as its own.
- **Names.** A v2 range ID names a separate descriptor. A program that
  names it finds nothing in a store sealed with the v1 blob.
- **Memory.** Guests share disk only. Each has its own block pool, and the
  Mac's page cache holds each clone's pages apart.
- **Never seal a store that has been signed in or used.** Every clone would
  carry its keys and private data.

**A host cache is not a storage saving.** [First touch](file_system.md#first-touch-of-a-public-range)
commits every fetched chunk in each guest, so a cache holds one more copy
than private stores do. It halved the bytes two guests took from the origin.
Add one when that traffic costs enough to matter.

**Before clones join one account.** The guest that seals the store also
makes an empty source graph there. The graph keeps a replica ID, derived
from the store's identity when it is made. Every clone has both, so two
clones that sync through an account would write as one replica. A new
identity at a clone's first boot is not enough by itself. The store also
has to be sealed without a source graph, or the graph's replica ID and
its refs rewritten. Until then, use clones for instances that do not sync
the source graph.

**Open.** A parent on Linux needs a file system that shares extents, such
as XFS. An instance that already has a store cannot take a new input by a
clone. Serving verified chunks from a second, read-only device without
committing them would cover that, and needs a new interface. Wait for an
instance that needs it.

## 3) Steps

```mermaid
flowchart LR
  H["Headless Garden on Graviton"] --> P["Hosted development instance"]
  M["Remote agent operations"] --> P
  A["Account service stream"] --> P
  P --> G["Build and test from Garden"]
  S0["0 · Channel rules"] --> S1["1 · A sender waits for room"]
  S1 --> S2["2 · A link on one instance"]
  S2 --> S3["3 · A link through the AP"]
  S3 --> S4["4 · The G model on another machine"]
  S3 --> S5["5 · A start on another instance"]
  S2 --> S7["7 · A direct path"]
  S7 --> D["Draw together on a LAN"]
  S7 --> R["Change routes within a lease"]
  S3 --> R
  S5 --> S6["6 · Choosing a machine"]
  S6 --> S8["8 · Place a worker on a hosted instance"]
  P --> S8
```

Each step is its own change with its own review, and each keeps the tree
building and `tests/hello` running.

### Management first

[Remote management](m6.md#an-instance-on-another-machine) and
[headless Nitro boots](firecracker.md) work over SSH. Keep this path
for private hosts and as the control. Start these four changes in
parallel, using fixtures at the boundaries.

1. **AP.** Open the [optional service](../ap/protocol.md#service-streams)
   from G. Prove account attribution, revocation and isolated failure
   while discovery, Source, replication and upload remain usable.
2. **Provider.** Exercise [allocation and accounting](#recording-usage)
   on one parent. [Disposable workers with a hard deadline](hosting.md) and
   [automatic stop and wake](hosting.md#a-named-instance) of one named
   fixture are there. A parent with Nitro has not run either.
3. **Garden.** From Home request, inspect and release a small worker.
   A second client can see it. Switching account cannot retarget an
   action. Grant a test tool just the work it needs. Show recorded
   usage without payment.
4. **Workload.** Compare the existing batch and gateway with a G test
   supervisor on the compiler's instance. Measure edit to result, local
   CPU, network bytes, peak RAM, VM starts and reserved time for cold,
   warm and single-edit runs. Include failure and disconnection. Compare
   against [local builds](measurements/hosted-builds.md). Keep tests of
   boot, kernel, Bedrock and recovery on fresh candidate boots. Exercise
   displays and devices on their actual targets.

Join the four with one signed-in test run on a trusted parent. Verify
the acting account has one completed usage record, the test produced
its expected result and all capacity returned. Check the same request
after a lost reply. No worker, usage interval or test should repeat.

### Boot media by target

Distribute [boot and installation media](system.md#reusable-boot-media)
by hardware interface. For example, `garden-arm64-virt-macos` carries
the Mac VM kernel and virtual drivers. `garden-raspberry-pi-5` carries
the Pi boot files, kernel and board drivers. A future
`garden-x86_64-nvidia` would require an architecture port. Keep one
source graph, store contract and root selection protocol. A media
target chooses how to boot. It says nothing about which desktop, map
or worker to run. Reuse bytes only when their compatibility checks pass.

**On arm64 virt.** [Build and boot a disk](running.md#boot-an-arm64-virt-disk)
with two [isolated EFI System Partitions](measurements/isolated-boot.md)
and one raw store. Each prebuilt volume contains one compressed Linux
EFI file with its own initramfs. The [disk test](measurements/virt-disk.md)
changes the selected G root without changing either volume. It checks
the kernel, Bedrock, first cell and root on each boot. The two kernels
share today's Bedrock and the same confirmed selection in the store.

[UEFI](https://uefi.org/sites/default/files/resources/UEFI_Spec_2_10_A_Aug8.pdf#page=165)
`BootNext` tries B once. A stays default. After a pre-init panic, a host
restart recovers A with the latest data. With erased variables, EDK II
finds A if only A has the fallback name. With that name on both volumes,
it can run B without a trial. Keep unattended updates deferred until
local approval of the exact pair, independent reset on the target and
durable writes are demonstrated. Keep direct Mac loading. On Pi 5,
[tryboot tests both Garden and Pi OS recovery](running.md#standalone-pi-5-and-recovery)
before changing the default. Keep the [toolkit](lang_plan.md#where-to-compile)
optional, with no compiler partition. For a development installation,
retain the [working compiler and reader](native_compiler_plan.md#a-native-compiler-seed)
with a foundation that runs them. Test a failed compiler upgrade offline.
An appliance can omit the toolkit entirely. Keep its [installation
grants](source-build.md#verified-installations) independent of
compiler availability. On Pi, check the actual selected inputs on both
banks, including after fallback. Keep the private key with the profile,
outside the boot archive and store.

### Upgrading a foundation

**Today.** [Headless development recovery](running.md#independent-foundation-recovery)
uses a fixed kernel and rescue loader. Each [bank](store.md#independent-foundations)
retains its own Bedrock and root build inputs. It covers reset after a
Bedrock or compiler failure. Kernel replacement, a watchdog, installed
desktop roots and their collection still need the design below.

The [supervised Pi 5 upgrade](running.md#trying-a-new-pi-foundation)
tests an installed desktop with its kernel on an isolated profile copy.
The copy preserves the edits at staging time. Returning to A does not
carry later edits back. [Shared Pi trials](running.md#sharing-edits-between-two-pi-foundations)
keep two independent desktop selections on one copy, with identical build
grants and compatible readers. [Adoption](running.md#make-a-shared-foundation-permanent)
checks a physical trial before changing the default. A warm reset on
failure can start the retained foundation. An optional
[Pi selector](running.md#keep-a-fallback-across-power-loss) consumes a
persistent attempt before kernel handoff and restores it on a second
page flip. Changing the store format
and replacing an occupied bank remain separate work.

**Design.** I update the display driver on RPi5-a. If the new kernel
fails before init, the next reset starts the working map offline.
If I discover a problem after confirmation, I can return to the earlier
foundation and still see today's map edits.

Keep a working foundation A and one candidate B. Each retained foundation
has its own [root selection](source_plan.md#separating-the-root-from-the-foundation)
in the same local store. Bind it to the exact foundation identity.
Writing a single global root pointer and a separate firmware choice in
either order risks a mismatched pair after power loss. Prepare both
pairs before changing the default.

```mermaid
flowchart LR
  F[Firmware or VM runner] -->|Default| A[Foundation A]
  F -->|Try once| B[Foundation B]
  subgraph store[One installation store]
    RA[Confirmed map for A] -->|Read| M[Latest map files]
    RB[Prepared map for B] -->|Read| M
  end
  A --> RA
  B --> RB
  B -->|Confirm exact pair after checks| F
```

1. **Prepare.** The installed owner authorizes the target and exact
   set. Bedrock writes, flushes and verifies the inactive files without
   granting raw disk access to programs. Retain B's checked root and
   dependencies. Recheck the reviewed identities and choices before
   arming a trial. Approve B's exact root and service bindings against
   B's manifest. Reusing A's program bytes or sharing its store cannot
   transfer A's approval to a different foundation. Pin the reviewed
   build through confirmation. Keep A bootable throughout.
2. **Try once.** Firmware or the runner consumes the one-shot choice
   durably before transfer. Leave A as default. If consumption fails,
   start A. A hang needs a reset. Test an independent watchdog for
   unattended machines. The selector need never parse the Garden store.
3. **Confirm.** Verify the actual kernel, Bedrock, first cell and exact
   root that ran. Today's [slot handoff](../bedrock/boot.c) can start
   B's kernel and then execute A's pinned Bedrock. Root readiness alone
   would accept that combination. Require the intended root's useful
   result and a fresh local compilation on a development installation.
   A fallback root cannot confirm B. Commit B's confirmed root first,
   then make B the default. If interrupted between those writes, the
   next normal boot still starts A. Report the actual running and
   default pairs separately.
4. **Return.** Try the retained pair by the same procedure. Ordinary
   G4 root changes touch only their foundation's selection. Preserve
   the other pair through collection. Make any loss of the older return
   choice explicit before reusing its space for the next candidate.
   Keep personal files, credentials, drafts and source refs in place.

**One store.** Require both versions to keep reading and writing each
other's committed state, including Source, vault, application data and
the records that retain executables and assets. Checking the store
version at open is insufficient. Ship compatible readers first and
keep writing the common format until a recovery foundation can read
the new one. Migrate separately under the [store contract](store.md).
Try experimental Bedrock or incompatible writes on an isolated copy.
Boot selection cannot repair data a faulty kernel overwrites.

Cut power during payload and metadata writes, trial selection and
confirmation. Lose firmware variables, fail before init, withhold a
required build and interrupt return. Check the exact running pair,
preserved data and offline recovery after each reset. Repeat after a
root update, collection and reuse of the inactive location.

### Single-purpose hardware

Start on a development host alongside [headless management](#management-first).
Use one foundation and one store throughout.

1. Set up from both a populated card and an empty cache with a working
   preparation path. Interrupt and resume setup. Disconnect before the
   first ordinary boot. Check that later boots preserve edited files.
2. Boot a worker with no networking, graphics or compiler. Install a
   second root absent from the original medium. Boot it offline and
   return to the worker. Check the foundation digests, machine identity
   and worker data. Repeat with the map and only its required grants.
3. Compare the running cells, foundation and retained bytes, resident
   and reserved memory, idle wakeups, update cost and time to useful
   output. On the Pi repeat the switch and measure power. Report board
   boot, scanout and touch separately.

Exercise [Lobby](#deploy-a-facility-map) with a second authorized editor,
a stale update, interrupted transfer, offline reboot, a failed build
and a successful return. Check that a map edit arrives independently
and the display cannot write the map or open another subtree.

### One account across instances

Test these independently of remote boot. A signed-in instance can
join presence. A keyless hosted worker appears through provider inventory.

1. **Membership.** Repeat the opening example. Every connected Home
   goes from two to five rows, then four when one signs out. Rejoin,
   reboot under the same name and switch accounts. Check that rows
   never duplicate, cross accounts or retarget an old cell action.
2. **Data.** Verify a signed-in but unenrolled device cannot open the
   private index. Approve all five for this trial. Change a ref on one
   instance and a file on another. Verify the same ref and contents
   on all five after sync, including a late
   joiner. Disconnect one, make independent edits, reconnect and check
   convergence under the respective merge rules. Halt one and verify
   the other four retain the data.
3. **Update one desktop.** [Merge a release](source.md#updating-garden)
   on the laptop and sync. Verify both machines see the same personal
   commit. Choose its desktop and restart the laptop. Check the studio
   machine keeps its running work and boots its own selection offline.
   Returning the laptop to a compatible earlier root must leave the
   shared ref and subsequent edits intact.

### Placing workers from G

Keep the existing step numbers for the Channel and placement work.
Steps 0 through 3 are built. Start step 7 now, independently of worker
placement and hosted management.

0. **The rules a Channel keeps.** Written down as
   [concurrency.md 6.1](concurrency.md#61-channels-between-machines),
   with this plan. No code: Bedrock already does more than is promised.
1. **A sender waits for room.** Built. An ordinary `send` can wait for
   a queue slot (`tests.room`). A blocking `select` send can wait for
   buffer space or a receiver (`tests.select_send`). Both use
   [ROOM](mailbox.md#3-sending-depth-pending-sends-taken). Every waiter
   wakes to retry. `sys.ap.sendpart` puts its deadline before its send.
   A sender that must never wait uses `default`. Byte-stream ports wake
   senders on a drain or close. Clipboard and network devices give no
   wake for room. `sendraw` never waits.
2. **A link on one instance.** Built in [sys.link](../src/sys/link.g).
   [tests.link](../src/tests/link.g) runs two link cells, delays, drops,
   reorders and cuts frames and drives both clocks. The same seed replays
   the same two-Channel trace. A pause loses nothing if the next renewal
   completes before the current term expires. A lasting cut
   in either or both directions closes the far end first. The 1,000
   round trips use the unchanged `tests.ping_pong.pong` loop. Both
   `tests.ping` and the C pair also share Memory with a live writer,
   which cannot cross (2.3).

   The first Channel carries a fixed value of at most 3,952 bytes and
   optionally one sending and one receiving end with a separate element type.
   The value must be free of handles and [relative links](lang.md#links).
   G cannot copy a field containing links out of the offer. Export each
   direction once. Move the last local reader and clone a shared writer
   at the destination. The link has eight slots for these directions and
   up to four unacknowledged messages per attached direction. The first
   Channel still has one credit. A last writer's close follows its data.
   A [reader's lifetime Channel](concurrency.md#the-link-on-one-instance)
   tells the link when the last reader goes, even while idle. The test
   uses a term of 24 ticks and a margin of four. The term includes time
   since the last answered ask was sent and time to renew after the path
   returns.
3. **A link through the AP.** [Built](concurrency.md#across-two-instances).
   Two instances of one account relay sealed frames over a topic.
   The [acceptance](../ap/guest.md#channels-between-instances) runs
   Ping and Pong on separate Garden instances. It covers 4,000-byte
   messages, a short cut, reconnect, a second account and lasting cuts
   in both directions and either alone. [Round trip and useful throughput](measurements/ap-link.md)
   include runs on two Macs over Wi-Fi and on one Mac.
4. **The G model on another machine.** Home obtains a grant to use an
   existing `llm` service. The destination starts that cell, so this
   step makes no start, and the weights reach its instance through its
   own blob store by hash ([llm_plan.md](llm_plan.md)). Acceptance: a
   thread in Home on a laptop is answered by the model on pbmini2, with
   tokens per second beside the local figure.
5. **A start on another instance.** [Prepare explicitly](system.md#preparing-and-starting-software)
   for the destination before admission. Send the [exact result](sharing_plan.md#reusing-a-build-from-another-machine)
   if selected, or ask the destination to prepare the chosen source.
   A bare code hash cannot reconstruct either choice. The destination
   obtains its own live reference and its authorized starter admits the
   worker as a root. Check code and argument type. Link the boot Channel.
   Dropping the `cell` handle or losing the lease (2.4) ends the cell.
   G gets its spelling for the place
   and the compiler its rule for types that may cross machines.
   Acceptance: `spawn prog` starts an unnamed worker on the other Mac,
   which did not hold the program. It ends when its handle drops. When
   the link is cut for longer than the grace period, in both directions
   or in one, it ends before its spawner hears CLOSED.
6. **Choosing a machine.** Give eligible instances to the placer
   and its policy function (2.2). Ask for a GPU and 8 GiB. Verify the
   selected machine has both. Then require a dataset only one of two
   qualifying machines can open. Verify that machine runs the job.
   When neither can supply all requirements, the start returns `None`.
7. **A direct path.** [Two-host delivery](measurements/direct-link.md)
   works over a dedicated cable using the Mac peer ports and a test
   adapter. This proves reachability only. Next, review offline pairing
   and the separate application grant, then pass the
   [two strangers test](spaces.md#acceptance-test-for-two-strangers)
   including decline. Exercise [Sketch](sharing_plan.md#two-people-drawing-together)
   with local windows. Separately, on peers eligible for both routes,
   cut each path during a transfer. Verify ordered delivery exactly
   once within the lease and a fresh conversation after expiry or reboot.
   Compare direct and relayed round trips.
8. **Place a worker on a hosted instance.** Let the placer request a
   named size through the [host service](#26-playbits-cloud). Check the worker obeys
   the same lease and Channel rules as in step 5 and the host records
   its use. Ending the Channel lease ends that worker. The provider's
   allocation deadline bounds the entire VM. Neither grants permission
   to delete a named instance's stored replica.

By need, after these: frozen Memory in a message, a third machine reached
without the first, and credit from end to end for a program that must
have nothing in flight.

## 4) Open questions

- When do measured transfer costs justify a separate connection for
  hosted data alongside the existing HTTP/3 blob reader?
- G's spelling for the place a `spawn prog` names.
- A far machine that sleeps. The term's clock must count the sleep, and
  the cell must not run after a wake before the term is checked.
- Whether a cell started elsewhere reads its spawner's committed table
  (`in shared`), which is a pinned revision and could be fetched by hash.
- Which resources a remote system offers to a caller, including GPU
  and network access. Its local policy bounds what can be supplied.

## 5) Out of scope

- Moving a running cell ([hypercell.md](hypercell.md)).
- Memory that cells on two machines both write.
- One queue with receivers on two machines.
- Hosts that are not aarch64.
