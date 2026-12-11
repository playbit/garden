# Cells on other machines

A program starts a cell on another machine by saying where at the spawn:
its own machine, a named one, or a kind of machine that a policy resolves
to one. The two cells talk over a Channel that promises the same as a
local one. Playbit can then offer machines in the cloud, billed by use.
Nothing here moves a running cell: that is [hypercell.md](hypercell.md).

Rasmus's decisions are marked **Decided**, all on 2026-12-10. The rest is
the design as discussed that day, which he asked to have written down.
Lines marked **Guess** are not checked against code or a measurement.
Remove this plan with its last step, after moving what is then true into
the permanent documents.

[Channels between machines](concurrency.md#61-channels-between-machines) ·
[Mailbox protocol](mailbox.md) · [AP wire protocol](../ap/protocol.md) ·
[QUIC cell](quic.md) · [The G model](llm_plan.md)

## 1) Where Garden stands

- A program is a 32-byte hash that any instance can fetch and build, and
  a blob is fetched by its hash. Starting a program elsewhere needs no
  code to be sent.
- `CELL_SPAWN` starts a root on an Instance capability with a share of
  memory, `ram_share`. `SYS_CELL_CHECK` asks whether a start would be
  admitted without making it (cell/sys.h, `struct sys_cell_spawn`).
- An instance connects out to the AP over QUIC, and the AP relays
  messages between the members of a topic. The QUIC cell connects out and
  does not listen for connections (cell/quic.h).
- Every Channel joins cells of one instance.

## 2) The design

### 2.1 Where a cell runs is a capability

**Decided:** a spawn can say where the new cell runs: the spawner's
machine, a named one, or a kind of machine, optionally within a set such
as "my own machines" or "Playbit's cloud".

- The place is an Instance capability. A program starts cells only on
  the instances it holds a capability to, so "my own machines" and
  "Playbit's cloud" are sets of capabilities, not names `sv` knows.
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
answers with an Instance capability. `sv` learns no language of
constraints.

- For the account's own machines the placer reads a directory of the
  account's instances and their facts, memory and GPU among them. The
  directory's home is the AP, which already knows them.
- The choice is a small G function that a person can replace.
- For Playbit's cloud the placer starts an instance of a named size. It
  does not pick from a pool, and a price needs a name.
- `ram_share` carries "8 GiB for me", and `SYS_CELL_CHECK` asks a
  candidate whether it would admit the start.

### 2.3 The network is a cell

Each instance runs a link cell. It holds the local end of every Channel
that crosses and relays its messages to the link cell of the other
instance. `sv` sees local Channels on both sides and does not change.
[The rules a link keeps](concurrency.md#61-channels-between-machines)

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
- At expiry the far instance ends a hypercell that was started over the
  link, and only after that does the near side close its ends: the far
  side at T, the near side at T plus a margin, both as durations. A
  spawner that hears CLOSED and starts a replacement then never runs
  beside the old cell.
- A cell lost this way ends with a status of its own, "lost".
- A close is final. A later connection is a new link and reopens nothing.
- **Guess:** QUIC connection migration would carry a link across a
  change of network without a pause. docs/quic.md does not say the QUIC
  cell has it.

### 2.5 Paths

**Decided:** machines that are apart relay through the AP first. Two
Macs on a cable or on one network use plain QUIC over IP, which for a
cable is Thunderbolt Bridge, with no kernel extension.

- **The relay** needs nothing new of QUIC, since both instances connect
  out. A link's frames are small, as a topic's messages are expected to
  be, and bulk data goes through the blob store by hash.
- **Sealed frames.** The two instances seal a link's frames so that the
  relay cannot read them. How they agree a key is open (section 4).
- **A direct path** needs the QUIC cell to listen for a connection, which
  is new work, so it comes after the relay (step 7).
- **rdma-anywhere** ([nbald/rdma-anywhere](https://github.com/nbald/rdma-anywhere))
  was read and set aside: it needs a Thunderbolt cable, a kernel
  extension with SIP off on a Mac, and is GPL-2.0. Its one-sided read and
  write would suit fetching the pages of a frozen object. That waits for
  a measurement that says the copy is what costs. **Guess:** macOS has
  RDMA over Thunderbolt 5 of its own since 26.2.

### 2.6 Playbit's cloud

- **One instance per account.** The hypervisor parts one person's cells
  from another's.
- **The host meters,** at the boundary of the VM. A person can boot a
  root of their own, so a guest cannot be trusted to count its own use.
- **aarch64 only.** **Guess:** that leaves Apple silicon, NVIDIA's
  Grace-based machines and Graviton with a GPU as the hosts with one.

## 3) Steps

```mermaid
flowchart LR
  S0["0 · Channel rules · this change"] --> S1["1 · A sender waits for room"]
  S1 --> S2["2 · A link on one instance"]
  S2 --> S3["3 · A link through the AP"]
  S3 --> S4["4 · The G model on another machine"]
  S3 --> S5["5 · A start on another instance"]
  S3 --> S7["7 · A direct path"]
  S5 --> S6["6 · Choosing a machine"]
  S6 --> S8["8 · Playbit's cloud"]
```

Each step is its own change with its own review, and each keeps the tree
building and `tests/hello` running.

0. **The rules a Channel keeps.** Written down as
   [concurrency.md 6.1](concurrency.md#61-channels-between-machines),
   with this plan. No code: `sv` already does more than is promised.
1. **A sender waits for room.** Built: a send refused for want of room
   may ask for one `ROOM` event, which `sv` posts when a message has left
   the queue ([mailbox.md](mailbox.md#3-sending-depth-pending-sends-taken)),
   and the language's `send` parks on it in place of returning `false`
   (`tests.room`). Three debts it names, each to be paid when a program
   or the link needs it: a `select` send case is tried and not waited
   for, since room in a queue is not a receiver that is ready, so
   `sys.ap.sendpart` spins on one until its deadline; `sendraw` never
   waits; and a device's end tells of no room. Every waiter is woken for
   one free slot. A sender that must not wait, as the compositor telling
   a client, sends in a `select` beside a `default`.
2. **A link on one instance.** Two link cells in one instance relay
   Channels over a byte path between them that a test can delay, reorder
   across Channels, drop and cut, all from a seed. It carries values and
   Channel ends, closes by count and keeps the lease. Acceptance:
   `tests.ping` and `tests.pong` pass unchanged through the link, a cut
   closes both sides after the grace period, a pause shorter than it
   loses nothing, and one seed gives one run.
3. **A link through the AP.** Two instances of one account relay a
   link's sealed frames over a topic. Acceptance: ping on one Mac and
   pong on another, with the round trip as a
   [measurement entry](measurements/README.md).
4. **The G model on another machine.** **Decided:** the first real cell.
   Home's Channel to `llm` reaches the `llm` cell of another instance of
   the account. That cell is a system cell its own init starts, so this
   step makes no start, and the weights reach its instance through its
   own blob store by hash ([llm_plan.md](llm_plan.md)). Acceptance: a
   thread in Home on a laptop is answered by the model on pbmini2, with
   tokens per second beside the local figure.
5. **A start on another instance.** An Instance capability for a far
   instance, whose init makes the root start. The boot Channel is linked,
   dropping the `cell` handle ends the cell, and so does the lease (2.4).
   G gets its spelling for the place and the compiler its rule for types
   that may cross machines. Acceptance: `spawn prog` starts an unnamed
   worker on the other Mac by its hash. It ends when its handle drops,
   and when the link is cut for longer than the grace period it ends
   before its spawner hears CLOSED.
6. **Choosing a machine.** The directory of an account's instances at the
   AP, the placer and its policy function (2.2). Acceptance: a start
   that asks for "a GPU and 8 GiB" runs on the machine that has them,
   and is `None` when none does.
7. **A direct path.** The QUIC cell listens, and two instances on one
   network or cable connect without the relay. Acceptance: the round
   trip over Thunderbolt Bridge, measured beside the relay's.
8. **Playbit's cloud.** An instance of a named size started on demand
   and metered by its host (2.6). Acceptance: a start on "Playbit's
   cloud" runs on an instance made for it, and the host has a record of
   its use.

By need, after these: frozen Memory in a message, a third machine reached
without the first, and credit from end to end for a program that must
have nothing in flight.

## 4) Open questions

- G's spelling for the place a `spawn prog` names.
- How two instances of one account agree a key the relay does not have.
- The length of the grace lease, and who sets it.
- Whether a cell started elsewhere reads its spawner's committed table
  (`in shared`), which is a pinned revision and could be fetched by hash.
- What a far instance grants a cell started on it, a GPU or the network
  among them. That is its init's policy.
- Whether `select`'s send case is woken by `ROOM` or by a send that can
  be taken back.

## 5) Out of scope

- Moving a running cell ([hypercell.md](hypercell.md)).
- Memory that cells on two machines both write.
- One queue with receivers on two machines.
- Hosts that are not aarch64.
