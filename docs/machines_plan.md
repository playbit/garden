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

- A `prog` value is a program's code hash, 32 bytes, and an instance
  builds it only from source it already holds (apps/source.c). Source is
  shared by another hash, the source hash, which an instance fetches from
  a publisher that is online, directly or through the AP
  ([source.md](source.md#sharing-source-by-hash)). A blob is fetched by
  its hash. So a start elsewhere sends no code, and it needs the source
  hash beside the code hash (step 5).
- `CELL_SPAWN` starts a root on an Instance capability with a share of
  memory, `ram_share`. `SYS_CELL_CHECK` asks whether a start would be
  admitted without making it (cell/sys.h, `struct sys_cell_spawn`).
- An instance connects out to the AP over QUIC, and the AP relays
  messages between the members of a topic. The QUIC cell connects out and
  does not listen for connections (cell/quic.h).
- Every Channel still joins cells of one instance. Two link cells can
  now relay between local Channels over a simulated path (step 2).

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
   optionally one sending and one receiving end for values of that type.
   The value must be free of handles and [relative links](lang.md#links).
   G cannot copy a field containing links out of the offer. Export each
   direction once. Move the last local reader and clone a shared writer
   at the destination. The link has eight slots for these directions and
   one unacknowledged frame per direction. A last writer's close follows
   its data. A [reader's lifetime Channel](concurrency.md#the-link-on-one-instance)
   tells the link when the last reader goes, even while idle. The test
   uses a term of 24 ticks and a margin of four. The term includes time
   since the last answered ask was sent and time to renew after the path
   returns. Production times and how to handle sleep remain open.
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
   instance, whose init makes the root start. The start names the program
   by its code hash and brings its source hash, which the spawner's
   instance looks up among the source it holds, as a build by code hash
   does. The far instance fetches that source when it lacks it, builds
   it, and refuses the start unless the build has the code hash asked
   for. The boot Channel is linked, dropping the `cell` handle ends the
   cell, and so does the lease (2.4). G gets its spelling for the place
   and the compiler its rule for types that may cross machines.
   Acceptance: `spawn prog` starts an unnamed worker on the other Mac,
   which did not hold the program. It ends when its handle drops. When
   the link is cut for longer than the grace period, in both directions
   or in one, it ends before its spawner hears CLOSED.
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
- The length of the grace lease and of its margin, and who sets them.
- A far machine that sleeps. The term's clock must count the sleep, and
  the cell must not run after a wake before the term is checked.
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
