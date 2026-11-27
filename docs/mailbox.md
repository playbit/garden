# Mailbox Channels and SPAWN

Status: built, the B2 step of [docs/lang_plan.md](lang_plan.md). The
design it serves is [docs/lang.md](lang.md) section 4: one kind of
channel everywhere, Go's semantics with values copied, two single-owner
handles per channel, closed by the count of holders, and `spawn`
starting a cell from the same binary. This note says what `sv`'s Channel
is, how a send completes, how a cell receives, how a capability moves,
what `SPAWN` makes, and every number. A7 built the language's side on it
(section 9).

Tier A (AGENTS.md 2.6) and high blast radius: `cell/sys.h`, `sv/cap.c`,
`sv/cell.c` and `cell/hcall.c` decide what a cell may send, receive and
hold.

## Goal

A channel in the language is a queue with any number of holders on each
side, each holder's handle a right to send or to receive, closed when a
side's last holder is gone, and an unbuffered `send` and a `select` on
a send need to know when a value was taken. `sv`'s Channel is the same
thing: a direction of a Channel is one queue, `sv` counts the
capabilities with SEND and with RECV on each endpoint, a send can be
pending until a receiver has its message, a cell can ask for the next
message instead of having every message pushed at it, a capability in a
message moves out of the sender's table, and a cell can start another
cell of its binary with a first message.

## Scope

- **The Channel's shape, the ops, the event, the boot info** in
  `cell/sys.h`; for the Channel, this note supersedes `docs/m1.md` 2.2.
- **`sv`:** the counts, the queue's completion rule, the takers and their
  credits, the move of a capability, the Cell object, `SPAWN`, the cascade
  of closes and stops.
- **The C runtime and the generated runtime** (section 9); `tests/ping`,
  `tests/pong`, `tests/channel`, `tests/readonly` and `tests/spawn` as its
  tests (section 11).
- **The scene ring's tail** is in the compositor's frame message (section
  5), so that no Memory object has two writers.
- **Out:** the language's `spawn`, `select` on an `sv` endpoint and typed
  messages with capability fields, which A7 built on this ABI (section
  9); `move` on a send; a ROOM event for a sender that wants to know
  when a full queue has room (with the app that needs it); a close op;
a spawned cell's choice
  of heap (it shares its binary's, as a second cell of the binary does);
  what a spawned entry may touch, which is the language's (A8);
  the Pi.

## 1) The model

```mermaid
flowchart LR
  subgraph F["endpoint F (object)"]
    FQ["queue: 16 slots, depth d#59; messages sent on E land here"]
    FS["senders: capabilities with SEND on F, in every cell and in transit"]
    FR["receivers: capabilities with RECV on F"]
  end
  subgraph E["endpoint E (object), F's peer"]
    EQ["queue: 16 slots, depth d#59; messages sent on F land here"]
    ES["senders: SEND on E"]
    ER["receivers: RECV on E"]
  end
  A["cell A: a handle with SEND on F"] -- "MSG_SEND on F" --> EQ
  EQ -- "taken into a CQ" --> B["cell B: RECV on E, standing"]
  EQ -- "taken into a CQ, one credit" --> C["cell C: RECV on E, counted"]
  C -- "MSG_SEND on E" --> FQ
  FQ --> A
```

- **A Channel is a pair of endpoints.** `SYS_OBJ_CHANNEL` is one
  endpoint of a pair; a capability names an endpoint with SEND, RECV or
  both. The boot Channel, the gateway's port and the peer port are one
  capability each, and `endpoint T` in the language is two handles over
  one capability. The compositor and the GPU's cell hold their end of
  each client's Channel as two, a clone with SEND and one with RECV,
  which init makes from the one end (cell/sys.h, `SYS_BOOT_CLIENT`): a
  message from the client names the RECV handle, and TAKEN and CLOSED
  for a send to it name the SEND handle (section 3). A message sent on F lands
  in E's queue, and E's queue is a mailbox, one queue with any number of
  holders on each side. A **direction** is one queue: F→E is the messages
  sent on F, queued at E, taken by the cells holding RECV on E.
- **`sv` counts the holders.** Per endpoint object, the capabilities with
  SEND on it and the capabilities with RECV on it, across every cell,
  including capabilities in transit inside queued messages. `sv` makes
  every capability (`CHANNEL_CREATE`, `CAP_CLONE`, its own boot messages)
  and sees every one go (`CAP_DROP`, a cell's end, a discarded message),
  so the counts are exact. The endpoints `sv` keeps for itself, the far
  end of init's boot endpoint and a port's end, count `sv` as one holder of SEND for the run and never
  of RECV: `sv`
  sends on them, never drops them and reads no queue of its own, so
  nothing closes under a cell `sv` talks to, and a cell's send toward one
  is `SYS_E_CLOSED`, as nothing could ever take it (a port's end while its
  port is bound excepted: the bytes go to the port, section 3).
- **The queue's slots are 16** (`SYS_CHANNEL_DEPTH`), one page of payload
  each; the **depth** is a number 0 to 16 set at `CHANNEL_CREATE`, the
  same for both directions, saying how many of the slots are the buffer
  Go's semantics name (section 3). A Channel `sv` makes has depth 16: its
  sends complete at once or refuse.
- **A message is taken when it is on a receiving cell's completion
  queue.** Not when a coroutine in that cell reads it: a rendezvous across
  cells completes when the cell has the bytes (decision 4).

## 2) Holders and the close rule

```mermaid
stateDiagram-v2
  [*] --> Open: CHANNEL_CREATE, SEND on F and RECV on E exist
  Open --> Draining: the last SEND on F goes, what is queued at E is still delivered
  Draining --> ClosedR: E's queue is empty, CLOSED to every credited receiver and their credits cleared, a pull returns SYS_E_CLOSED
  Open --> ClosedS: the last RECV on E goes, E's queue discarded and its capabilities released, CLOSED to each pending sender, MSG_SEND on F returns SYS_E_CLOSED
  Draining --> ClosedS: the last RECV on E goes
  ClosedR --> ClosedS: the last RECV on E goes
  ClosedS --> Dead: the last SEND on F goes
  ClosedR --> Dead: the last RECV on E goes
```

The states are per direction, F→E, and derived from two counts: the
capabilities with SEND on F and the capabilities with RECV on E. A count
that reaches zero stays there, since a capability can only be made from a
capability (`CAP_CLONE`) or at creation, so a close is final.

- **Closed for receivers:** no capability with SEND on F exists. The
  messages already queued at E are still delivered; then a pull
  (`MSG_RECV`, section 4) on E with the queue empty returns `SYS_E_CLOSED`
  and its credits become one `SYS_EVENT_CLOSED` on the CQ, so that a pull
  pushed with a `WAIT`, whose result nobody reads, ends the `WAIT`; and
  every cell with credits outstanding on E gets one `SYS_EVENT_CLOSED`
  event (endpoint = the handle its last pull named, size 8, the payload
  0) and its credits are cleared. A standing cell gets no event: it never
  asked for a message, and its `WAIT` goes on waiting for whatever else
  it holds, which is what the compositor and `tests/wait` do. This is
  lang.md 4's drain-then-None.
- **Closed for senders:** no capability with RECV on E exists. `MSG_SEND`
  on F returns `SYS_E_CLOSED`, and the messages queued at E at that moment
  are discarded, since nobody can ever take them: every capability inside
  them is released, which decrements its counts, so a close can close
  other directions; a sender still waiting for TAKEN on a discarded
  message gets `SYS_EVENT_CLOSED` with the message's seq as the payload.
  The cascade is a loop over a worklist of endpoints, not recursion
  (section 8): a direction is discarded at most once, so the loop ends.
- **There is no close op.** A side closes when its last holder goes:
  `CAP_DROP`, a cell's end (`cell_finish` drops everything it held), or a
  message carrying the capability discarded. This is lang.md 4's rule,
  and what A6b built in the cell: `wchan` and `rchan` are counted, never
  closed by name. One shape never closes: a cycle of two Channels whose
  last RECV capabilities sit in each other's queues, section 3's stated
  limit.
- **Where the counts change.** `CHANNEL_CREATE` (one or two holders per
  endpoint by the rights asked for), `CAP_CLONE` (one more for each right
  the clone has), `MSG_SEND` of a capability (no change: in transit counts
  as held), delivery into a table (no change), a discard (one fewer for
  each right), `CAP_DROP` and a cell's end (one fewer for each right).
  `sv` asserts a count is nonzero before every decrement.
- **What this means for the cells that run.** Two cells on the boot
  Channel: when one exits, the other's sends return `SYS_E_CLOSED`, and
  its queued messages still arrive; `tests/pong` reads `tests/ping`'s last
  message after `ping` has exited. A client of the compositor that exits
  closes the compositor's end of its Channel: the compositor hears GONE
  and a late frame message to it is refused with `SYS_E_CLOSED`.
  `tests/wait` beside `tests/hello` holds the boot Channel's endpoint 1, is
  standing, and waits; `hello` exits, nothing pends, and `sv` reports the
  deadlock.

## 3) Sending: depth, pending sends, TAKEN

```mermaid
sequenceDiagram
  participant A as cell A (SEND on F)
  participant S as sv, under the lock
  participant B as cell B (RECV on E, counted)
  A->>S: MSG_SEND on F, depth 0#59; B has no credit
  S-->>A: result = seq 17: nobody could take it now, the send is pending
  Note over A: A's pending sends: 1 of SYS_SENDS_PENDING_MAX
  B->>S: MSG_RECV on E, 1 credit#59; WAIT, one doorbell
  S->>B: message 17 into B's CQ, B's credit 0#59; WAIT completes
  S->>A: SYS_EVENT_TAKEN, endpoint = A's handle on F, payload 17
  A->>S: MSG_SEND on F with SYS_MSG_NOW#59; B has no credit and nobody else can take
  S-->>A: SYS_E_FULL, nothing queued
  B->>S: MSG_RECV on E, 1 credit#59; WAIT
  A->>S: MSG_SEND on F
  S->>B: message 18 into B's CQ during the send#59; WAIT completes
  S-->>A: result 0: taken at once, no TAKEN event
```

- **`MSG_SEND`** 8: a = the endpoint handle (SEND), b = the payload's
  IPA, c = its size, 0 to `SYS_MSG_MAX`, d = the IPA of a `sys_attachment[e]` array or 0, e = their count, 0 to `SYS_MSG_CAPS`, f = 0; the
  slot's flags `SYS_MSG_NOW` or 0. The payload is copied at once.
- **A send completes at once or is pending.** The message is queued at E
  and `sv` offers it to E's takers (section 4) before the op returns. It
  completes at once, result 0, when a taker took it during the send, or
  when it lands at a position in E's queue below E's depth, the buffer.
  Otherwise the send is **pending**: result = the message's seq,
  positive, and the sender gets `SYS_EVENT_TAKEN` (endpoint = the handle
  it sent on, or 0 once that handle has left its table, "Who is told"
  below; size 8, the payload the seq) when the send completes. With
  depth 0 a send completes when a receiver has the message, during the
  send or later: the rendezvous. With depth d > 0 a pending message's
  send completes when the message enters the buffer, the first d
  positions, which happens when the message d positions ahead of it is
  taken; the invariant is that every message below position d is
  complete and every message at or above it is pending, and one message
  crosses the line at every take. This is Go's buffered send, which
  completes when the buffer has room, and A6b's in-cell send, which parks
  a sender until its value enters the buffer; a sender that had to wait
  for its own message to be taken would wait d takes longer than Go's,
  and a program that sends d + 1 values and then waits for the receiver's
  reply would deadlock where Go's does not (decision 3).
- **The 16 slots are the limit of the queue.** With all 16 used the send
  is `SYS_E_FULL`, a refusal: nothing in `sv` waits for room, and no event
  says when there is some. One comes with the app that needs it; until
  then a sender that was refused sends again later, as a client of the
  compositor presents and waits, and the language's `send`, which has no
  refusal to give, ends its cell with a message (lang.md 4).
- **`SYS_MSG_NOW`** makes the send succeed only if it would complete at
  once, else `SYS_E_FULL` without queuing anything. It is what `select`
  on a send needs: a case that completes now or is not taken; on a
  rendezvous it succeeds exactly when a receiver is waiting with room.
- **A send and the `WAIT` for its answer share a doorbell.** A cell that
  sends and then waits rings twice, for its `MSG_SEND` and for its
  `WAIT`. Pushed as two slots and rung once (`cell_msg_send_wait`,
  section 9) they are one exit, with no new op: `sv` serves the slots in
  order under its lock, so the message is sent before the cell waits.
  Two cells that answer each other this way make a round trip in two
  exits, the fewest there are, since every transfer between cells leaves
  through `sv`. One answer of `WAIT` makes it safe: a `WAIT` whose
  doorbell's latest `MSG_SEND` before it was refused, with the CQ empty,
  completes at once with 0 instead of parking, since the cell sent
  nothing and would wait for an answer nobody owes it; the refusal is
  the send's result, which the runtime returns. The latest, so that a
  refused send pushed ahead of the pair does not keep a pair whose own
  send was taken from waiting. A pending send is not a refusal: its
  `WAIT` waits, for the TAKEN or for whatever comes first. The runtime's
  `cell_wait` returns that 0 to a program that pushed the send itself.
  A doorbell's slots are those pending at the store to it: `sv` drains
  the ring then and when a `WAIT` that parked resumes, never when a cell
  leaves for another reason, a first store to a space window among them,
  so a send or a pull pushed long before its `WAIT` is still the
  `WAIT`'s. A pull pushed before the two (`cell_msg_recv`, section 4)
  goes out with them. What it saves is in
  docs/measurements/send-wait-one-doorbell.md and hand-off.md: the exits
  of a round trip halve, and `sv` hands the thread of a cell that ends a
  doorbell so to the one cell the doorbell woke (docs/m3.md 2, the
  hand-off), which takes the two wakes off the path and leaves the round
  trip its two exits. No cell can tell: the cell waits as the diagram
  says, whichever thread runs the other.

```mermaid
sequenceDiagram
  participant A as cell A
  participant S as sv, under the lock
  participant B as cell B
  A->>S: MSG_SEND on F#59; WAIT, one doorbell
  S->>B: the message into B's CQ#59; B's WAIT completes
  Note over A: A's CQ is empty: A sleeps in its WAIT
  B->>S: MSG_SEND on E, the answer#59; WAIT, one doorbell
  S->>A: the answer into A's CQ#59; A's WAIT completes
  Note over B: B sleeps in its WAIT until the next message
  A->>S: MSG_SEND on a RECV-only endpoint#59; WAIT, one doorbell
  S-->>A: SYS_E_RIGHTS in the send's slot#59; the WAIT completes with 0, A does not sleep
```

- **A pending send is bounded.** A cell may have at most
  `SYS_SENDS_PENDING_MAX` sends pending, counting the TAKEN and CLOSED
  events they will produce until those are on its CQ; a send that would
  be pending beyond it is `SYS_E_FULL`. 128: the language's coroutine
  table has 128 slots and a coroutine parks on at most one send, so no
  program of the language can reach it.
- **Who is told.** TAKEN and CLOSED for a sender name the sender's handle
  and the message's seq, so a runtime that parks a coroutine on a pending
  send finds it by the seq. The handle is the one the send named while it
  is in the sender's table; once it has left, by a drop, a move or the
  cell's end, the event names 0 (`sv/cell.c`, `sends_forget`), since a
  later capability of the table may have its value after the table has
  gone round its generations (cell/sys.h, `SYS_HANDLE`), and the seq alone
  says which send it was. An event already on the CQ when the handle
  leaves keeps the handle it was written with, as a message's and a
  REVISION's do. `sv` records the sender's slot and its
  incarnation (section 6) in the message; a sender that has ended, or
  whose slot runs another cell by then, is told nothing. A message `sv`
  itself queues, a boot message, has no sender and never pends.
- **Neither the endpoint sent on nor its peer, where the message lands,
  may be among the handles sent**, and the handles must be distinct:
  `SYS_E_INVALID`. A direction's last RECV parked in its own queue could
  never be taken, so the direction would never close. The rule does not
  reach a cycle through two Channels, each direction's last RECV sitting
  in the other's queue: nobody can take either message, the counts stay
  at one for the capabilities in transit, and neither direction closes;
  sends into them complete until the queues are full and then refuse
  `SYS_E_FULL`, never `SYS_E_CLOSED`; with a depth below 16 a send past
  the buffer is pending for good, never TAKEN nor CLOSED, until
  `SYS_SENDS_PENDING_MAX` refuses more; and every capability queued
  behind the cycle, a Cell's or a Space's, is held, and so are the two
  Channels, charged as they were when they were made (docs/m6.md decision
  5). Until a cell ends: there `sv` marks the endpoints that a RECV in
  some cell's table reaches, those tables' own and from them the ones
  inside the queues of the marked, and discards every endpoint that
  counts a receiver and was not reached, as if its last RECV had been
  dropped; the discard releases what the queues hold, each other's RECV
  with it, and the Channels are freed (section 13, decision 18). A
  port's endpoint parked in such a cycle keeps its port bound until
  then, so a run whose cells all wait, none ending, is not reported as
  a deadlock but hangs, with no taker for the agent's HALT:
  the VM is ended from outside. A message to a port's end (the agent's,
  the peer's) carries no handles and is never empty: its bytes go out to
  the Mac and nothing is queued; once the port has unbound, a send there
  is `SYS_E_CLOSED`, as toward any end `sv` keeps (section 1), since
  nothing could take it.

## 4) Receiving: standing by default, a pull by opt-in

- **Standing.** Every cell holding RECV on an endpoint starts standing on
  it: messages flow to its CQ as the CQ has room, oldest first, in send
  order across every endpoint the cell holds.
- **Counted.** `MSG_RECV` 25: a = the endpoint handle (RECV), b = credits
  to add, 1 to `SYS_CQ_ENTRIES`, c to f = 0; the slot's flags
  `SYS_RECV_CANCEL` with b = 0 clears the cell's credits on that endpoint.
  The first `MSG_RECV` a cell makes on an endpoint turns it from standing
  to counted on that endpoint, for good: until it holds no capability on
  the endpoint, after which a capability it gets again starts it standing
  again. A counted cell takes a message only while it has a credit, and
  each message delivered to it consumes one. The result is the credits
  outstanding once the op has delivered what they let in, or `SYS_E_CLOSED` when the direction is
  closed for receivers and the queue is empty (the credits asked for
  become one CLOSED event instead, section 2), or
  `SYS_E_INVALID` when the outstanding credits would exceed
  `SYS_CQ_ENTRIES`: a cell cannot hold more events than its CQ, so a
  credit is a byte and the bound is the CQ's. CANCEL's result is 0.
- **A pull costs no exit.** A `MSG_RECV` pushed with `hcall_push` and
  flushed by the next `cell_wait` is one doorbell with the `WAIT`: `sv`
  serves the pull, delivers what it can take, and the `WAIT` after it
  finds the event. `WAIT` parks but for two answers, section 3's after a
  refused send and this one: a `WAIT` in the same doorbell as a `MSG_RECV`
  refused with other than `SYS_E_CLOSED`, with the CQ empty, completes
  with `SYS_E_INVALID` instead of parking, since nobody reads a pushed
  pull's result and a cell parked on a pull it never made would never
  wake; back in the cell, the runtime's check of its pushed pulls' results
  at the doorbell's return ends the cell with a fault record, as its
  assertion of the `WAIT`'s result does for a pull pushed by other means.
  A port's bytes (docs/m6.md 2) queue at the port's endpoint for its
  takers the same way, wherever the endpoint went, and the port lives as
  long as a capability with RECV on that endpoint does, in a table or in
  transit.
- **Takers and round robin.** A cell is a taker of E when it holds RECV on
  E and is standing on it or has a credit on it. The oldest message at E
  goes to a taker with room on its CQ; when several have room, the one
  after the last one served, a cursor per endpoint. A message nobody can
  take waits in the queue until a taker has room or a credit; a cell that
  frees CQ entries or adds credits takes what it may at its next doorbell,
  as `deliver` fills a CQ.
- **A record for a cell and an endpoint**, `struct receiver` in
  `sv/cap.h`: how many of the cell's slots hold RECV on the endpoint,
  whether the cell is counted there, its credits, and the handle the
  event names, the latest pull's for a counted cell, and for a standing
  cell its first slot for the endpoint; when that slot leaves the table,
  another of the cell's slots for the endpoint, which the record lists,
  so that no event names a handle the cell no longer holds. A cell that
  holds two handles on one endpoint, or twenty, is one taker with one
  credit count. The record is made with the cell's first slot for the
  endpoint and goes with its last.
- **The record lives in the receiving cell**, in its capability table,
  which has one for each slot: a cell holds RECV on no more endpoints
  than it has slots, so what bounds a cell's records is its table, and
  an endpoint has any number of capabilities with RECV and of cells
  holding them. Every slot with RECV on an endpoint names its cell's
  record, so that an op on a handle reaches the record without a search,
  and the record lists those slots. The cell's records in use are a list
  of the cell's, which a delivery walks for the oldest message the cell
  may take: one record an endpoint the cell takes from, whatever else
  its table holds. A record never moves while it is in use.
- **The endpoint lists its receivers' records**, in the order of the
  cells' indices, linked both ways through the records, with their
  count. A slot that enters a table finds its cell's record, or the
  place of a new one, by a walk of that list. An offer walks it from the
  first record of a cell above the cursor, to the end and then from the
  start up to the cursor's cell, each once: the cells that hold RECV on
  the endpoint, not the cells there are. A delivery may give a cell a
  capability, to the same endpoint too, and so change the list under the
  walk: the walk holds no record across a delivery and goes on from the
  index of the cell it just served, found again in the list, so a cell
  that comes to hold the endpoint meanwhile is asked if its index is
  still ahead.

```mermaid
flowchart LR
  subgraph E["endpoint E (object)"]
    EF["recv_first, recv_count 2#59; cursor: a cell's index"]
  end
  subgraph C1["cell 1: its capability table"]
    S1["slot 3: RECV on E"]
    S2["slot 9: RECV on E"]
    R1["record of E: recv_held 2, standing"]
  end
  subgraph C4["cell 4: its capability table"]
    S4["slot 5: RECV on E"]
    R4["record of E: recv_held 1, counted, 1 credit, the handle of its last pull"]
  end
  S1 --> R1
  S2 --> R1
  S4 --> R4
  EF -- "the lowest cell's" --> R1
  R1 -- "next#59; prev back" --> R4
```
- **The event order on a CQ** is the cell's own events first (COMMITTED,
  FRAME, REVISION, the STARTED and ENDED of section 6, INPUT), then its
  TAKEN and CLOSED events in the order they arose, then messages, oldest
  first. A reply from a receiver therefore never comes before the TAKEN
  for the send it answers. The unread entries are the cell's: it may
  release one behind the oldest by moving those before it one entry
  toward the newest, which keeps their order (cell/sys.h, "Protocol";
  the language's spawn does, lang/crtsv.c).

## 5) Handle rights, moves and loans

`DUPLICATE` authorizes `CAP_CLONE`. The caller chooses a subset of its
rights including at least one object access right. A clone starts without
mappings. Writable Memory can yield a READ clone. Memory, Space, Cell,
Display and System keep exclusive WRITE on duplication. A [virtual
clipboard](clipboard.md) permits writable clones. Channel handles use SEND
and RECV for access. Either delegation right can be withheld
from a clone. Separate boot grants to the same store still follow the
single-writer convention in [M2](m2.md).

`TRANSFER` authorizes each attachment of `MSG_SEND` or `SPAWN`. A
`sys_attachment` names the handle, a delivered-rights mask (or
`SYS_RIGHT_SAME`), and MOVE or LEND. The supervisor checks every
attachment before accepting any of them. An invalid handle, repeated
handle, invalid disposition or excess rights refuse the entire operation.
Accepted moves retire the sender's slot. The receiver gets a new handle
with the requested rights, including any further delegation the sender
authorized. Memory, Space and Display require READ for a mapping.

```mermaid
stateDiagram-v2
    [*] --> Active
    Active --> Reserved: loan accepted and mappings revoked
    Reserved --> Active: borrower closes or exits, or queued message is discarded
    Reserved --> Abandoned: lender drops claim or exits
    Abandoned --> [*]: borrower releases its grant
```

The borrower can use the delivered access rights. It receives neither
DUPLICATE nor TRANSFER. While reserved, the original handle accepts
only `CAP_DROP` to abandon the return claim. The supervisor identifies
the claim by lender incarnation, slot and generation. On return it removes
the borrower's mappings, cancels any pending Display presentation, enables
the original handle, and posts one `SYS_EVENT_RETURNED` with that handle in
`endpoint`. The lender maps the object again if it needs an address.
An abandoned claim generates no event. Each cell has room for
`SYS_LOANS_MAX` (32) active loans and outstanding return notices together.
The supervisor keeps the slot reserved until room on the completion queue
allows it to activate the handle and post its notice together. The lender
can still abandon a pending return by dropping the reserved handle.
A live reservation for RECV keeps that endpoint's queue reachable. If a
lender parks the only path to the borrower in that same queue, it must
abandon its claim to break the dependency. Normal channel collection on a
cell exit can then reclaim the abandoned queues.

Memory addresses advance through a 256 GiB window. Repeated clone, map
and drop eventually exhaust that address range, including alignment.
A receiving cell with too few capability slots ends. The queued message
remains available to another taker or is discarded on close.

- **The scene ring's tail.** The client writes the ring of cell/scene.h,
  `head` and the records. The compositor holds a READ clone of the ring
  and keeps the tail itself, and the client learns it from the
  compositor's `SCENE_MSG_FRAME`, which carries `uint64_t tail`, the bytes
  the compositor has read: the compositor reads the ring only at a
  `PRESENT` (`drain`), and a `FRAME` answers the present, so the client
  has the new tail with the message it waits for anyway, and a client that
  fills more than its ring between two frames sees `SYS_E_FULL` from
  `cell_node_put` and presents and waits, which is what the protocol says
  a full ring is. cell/scene.c keeps the tail from the last frame;
  `tests.clicker` reads it from its `Frame` record; the compositor
  maps the ring READ and writes its `tail` into the frame message;
  `tests/badring` sends a READ clone and corrupts its own header (decision
  7).
- **The event and the message.** `struct sys_event` carries `uint32_t
  ncaps` and `uint64_t caps[SYS_MSG_CAPS]`, the handles the receiver now
  holds, in the sender's order; `struct message` in `sv` carries the
  capabilities the same way, as object and rights each, plus the sender's
  slot, incarnation and handle for TAKEN. The capabilities `sv` itself
  puts in messages to init (DISPLAY, INPUT, SYSTEM, AGENT, PEER, GPU_RING,
  GPU, WORDS, BINARY) use the array, one each.
- **`SYS_MSG_CAPS` is 8.** A message of the language carries a few
  handles, a request with its reply channel and a Memory object; eight
  keep the event's header at 96 bytes and the payload at 4,000. The
  array is in every event, so a larger number costs every message.

## 6) `SPAWN` and the Cell object

```mermaid
sequenceDiagram
  participant P as parent cell
  participant S as sv
  participant K as the new cell
  participant I as init
  P->>S: SPAWN entry 1, a payload, two handles
  S->>S: a word, or none#59; a name no live named cell holds, or SYS_E_BUSY#59; a free slot or SYS_E_FULL#59; the handles validated#59; RAM from the binary object#59; entry 1 in the boot info, boot_cap 0#59; the heap by the binary's name, the store by the binary's, or the cell's table by its name
  S->>K: event 0: SYS_EVENT_MESSAGE, endpoint 0, the payload, the two handles in K's table
  S-->>P: a Cell capability, WRITE
  Note over K: its start: cell_init, in the language the globals' initializers and the first message checked too
  K->>S: STARTED, a doorbell of its own
  S-->>P: SYS_EVENT_STARTED on the Cell handle
  Note over K: runs its entry, boot->entry = 1
  alt K ends: EXIT, a fault, or sv ends it
    S-->>P: SYS_EVENT_ENDED on the Cell handle: its code, and whether it had started
    S->>I: EXITED, the cell's name "parent#1"
  else P drops the Cell capability (or P ends, or the message holding it is discarded)
    S->>K: stopped, as CELL_STOP: SYS_EXIT_STOPPED
    S->>I: EXITED, the cell's name "parent#1"
  end
```

- **`SPAWN`** 27: a = the entry index, b = the payload's IPA, c = its
  size, d = the IPA of `sys_attachment[e]` or 0, e = their count, as
  `MSG_SEND`'s message; f = 0, or the IPA of the cell's word,
  `SYS_SPAWN_WORD_MAX` 64 bytes that hold it and its NUL, in RAM's first
  GiB below `SYS_BOOT_END` as an op's buffer is, which
  `sv` copies whole: 1 to 63 ASCII letters, digits, `-` and `_`. Any
  cell may call it: no System handle,
  since a cell starting a cell of its own binary is the language's
  `spawn`, not the agent's `START`. Result = a handle to a new Cell object
  with WRITE, or `SYS_E_FULL` with no free slot or object, or when the
  host refuses the cell a thread, its RAM or a VM, the handles then
  still in the caller's table (docs/m6.md 5), `SYS_E_BUSY`
  when the replicator writes the binary's heap or store (docs/kvr.md 2,
  as `CELL_START` refuses), `SYS_E_INVALID`
  or `SYS_E_BOUNDS` as `MSG_SEND` refuses and for a word not there,
  and `SYS_E_INVALID` when the spawned name would not fit
  `SYS_BOOT_PATH_MAX`, for a word that is none, and for a word from a
  cell spawned without one; and `SYS_E_BUSY` for a name a cell spawned
  with a word that runs or waits holds, the walk of the slots a start
  makes already, the table's id compared at each named one. A name is
  its table: a space whose id is chained, the word and its spawner's
  key, a named spawner's table's id or a started one's start name, under
  salts of their own (sv/space.c, `space_table_id`), so that the string
  `sv`'s lines write, `<spawner>.<word>`, is not what names it. A binary
  path or a label may hold a `.` and so equal that string, a started
  `P.m` spawning `x` and the `m` of a started `P` spawning `x` both
  `P.m.x`, and reach no table but their own; a started cell's store is
  never a table. The table is made owned by its spawner's store, the
  default store of a started spawner or the table of a named one, and is
  never new (docs/store_plan.md 13). A cell holds its
  name until it ends: `cell_finish` marks it done before it drops its
  capabilities, so a Channel it held closes after its name is free,
  which is how a spawner learns that it may spawn the name again.
- **`SPAWN_PROG`** 35 selects main in a separately built G binary.
  Slot word `a` points to the two 32-byte digests for code and boot message type.
  Words `b` and `c` give the address and count of fixed-width namespace names.
  Word `d` holds a Channel capability. Word `e` grants the child exactly one
  of SEND and RECV and optionally DUPLICATE and TRANSFER. The caller must
  hold TRANSFER and every right it grants. Word `f` optionally points to the
  naming word. Flags are zero. Under the lock the supervisor resolves the
  code hash to a trusted binary, checks the
  expected boot message type against its trailer, matches the
  supplied names against main's reads and writes, and checks the spawner's
  snapshot and transfer rights. An accepted child runs at entry zero,
  with the transferred capability in `boot_cap` and its directions in
  `boot_rights`. Its heap key covers the parent chain, word and program
  hash. A named table uses the existing parent-chain and word rule.
  Its Cell object, startup notification and resource share follow the
  function-spawn path. [Program lookup](source.md#11-apps-what-a-person-or-an-agent-can-pick)
- **A pristine copy of the binary.** Every cell's binary lives in a Memory
  object of `sv`'s, kept in `struct cell` with its size: `cell_create`
  loads the file into one at boot, and `CELL_START` has one already (its
  caller's). A function-spawned cell shares its parent's binary object and its RAM
  is a copy of it, through `sv_cell_spawn` and `cell_prepare`: a
  free slot, its RAM dropped and zero, the binary copied in, the heap
  found by the binary's name and the default store by the binary's name
  or, for a spawn with a word, the cell's table by its own name, with no fork,
  which is how a second cell of one binary gets them (sv/space.c `boot_space`
  derives the id from the path and gives each cell a handle; two
  `tests/counter` in one boot share one heap,
  docs/measurements/m6-step-3-cells-at-run-time.md). The spawned cell is
  not a client of the compositor. What a spawned entry may touch in the
  shared heap is the language's business (a program of the language
  touches none of it), as it is for two cells of one binary.
- **The boot info** has `uint64_t entry` after `sync`: 0 for a
  booted or loaded cell, the index `SPAWN` was given for a spawned one,
  which `cell_main` reads to choose what to run; `boot_cap` is 0 for a
  function-spawned cell, and its `flags` its spawner's `SYS_CELL_DISCARD`, which
  `sv` keeps in the spawner's slot (`struct cell`, `discard`), since the
  boot info is the cell's to write. Its first message is event 0 of its CQ before it runs, a
  `SYS_EVENT_MESSAGE` with endpoint 0, the payload and the capabilities,
  which `cell_init`'s check of `cq_head` allows (a peer could always send
  before a cell's first instruction).
- **The Cell object**, `SYS_OBJ_CELL` 7, records the slot and its
  **incarnation**, a counter `sv` bumps every time a cell starts in the
  slot, so that a drop after the slot was reused is a no-op. The
  System's holder names a cell by it too: the inspector's record says
  it, and `CELL_STOP` and `CELL_PAUSE` by index take it and refuse a cell
  of another (cell/sys.h). Its
  capability has WRITE and TRANSFER. Its owner can move or lend it. The
  last release of ownership ends the cell.
- **Dropping it ends the cell.** `CAP_DROP` of the capability, the end of
  the cell holding it, or the discard of a message carrying it ends the
  spawned cell as `CELL_STOP` does: `sv` marks it stopping and kicks its
  thread, which ends it under the lock with `SYS_EXIT_STOPPED`, reported
  on the console and to init as `EXITED`. The drop returns before the
  cell has ended: what the cell made is charged to its spawner's share
  (docs/m6.md decision 5) until its own thread has ended it, a moment
  later, so a spawner that needs the room at once waits for the close
  of a Channel the cell held, as `tests/hog` does; a cell that cell
  spawned is stopped where it ends and ends a moment after it, each on
  its own thread. A cell asleep in `WAIT`
  is made runnable by the stop before it is woken, so that the deadlock
  rule (section 8) counts a cell about to end as one that can still act;
  without that, a parent exiting with the handle held would end the run as
  a false deadlock, since the child's thread has not run yet. The cascade
  through the Cell capabilities the ending cell holds is `cell_finish`'s
  loop over its slots, each drop a flag and a kick, so a tree of spawned
  cells ends without recursion. A spawned cell that has exited leaves its
  capability valid and inert; the gateway's `STOP` ends a spawned cell as
  any other.
- **The holder hears the start and the end.** The cell's runtime rings
  `STARTED` 28 alone once its start is done: a C program's just before
  `cell_main` (cell/start.S), one in the language just before its entry,
  after its persistent roots and its globals' initializers (lang/emit.c,
  `cell_starts_itself`). The cell whose table then holds the Cell capability
  gets `SYS_EVENT_STARTED` 8 on it. When the cell ends, by `EXIT`, a fault
  or a stop, the holder gets `SYS_EVENT_ENDED` 9 with a `struct
  sys_ended`: the code, and `SYS_ENDED_STARTED` when it had rung
  `STARTED`. Without that flag the cell ended in its start, which is how a
  spawner learns that a cell it was given never ran its program. One
  event waits per Cell object at most: an `ENDED` folds a `STARTED` its
  holder has not taken yet. The object keeps the event and its holder's
  slot: a capability in transit takes a waiting event to the table it
  enters, and a dropped one hears nothing, its drop having ended the cell
  or found it ended. The events are delivered as the cell's own are,
  when its CQ has room, so they need no table of their own: the holder
  counts the Cell objects in its table with one waiting, and the delivery
  finds them there. Init hears the same of every cell in its `EXITED`,
  whose `SYS_BOOT_EXITED_START` says the cell never rang `STARTED`
  (docs/m6.md 5).
- **The name** of a spawned cell, in `sv`'s lines, in `EXITED` and in the
  inspector, is its parent's name, `.` and the word for a spawn with
  one, `/garden/_build/tests/spawncount.g.bin.fred`, which names its
  store; else its parent's name, `#` and the entry index,
  `/garden/_build/tests/spawn.bin#1`, which names nothing: its heap and
  store are its binary's, named by the path alone, the store with READ
  alone when the binary's store has one writer (docs/kv.md 5). A word holds no `.`,
  `/`, `#` or NUL, so a cell names a table only below its own name, and
  only a named cell gives a word, so that no name of a table holds an
  entry index, which a recompile may renumber.
- **The limit.** Live cells are bounded by the machine's memory, which
  `sv` asks at each start, and by `cells=<n>` (docs/m6.md 5, "How
  many cells"), their indices by `SYS_CELL_INDEX_LIMIT`, and the
  Cell objects a started cell and the cells spawned under it hold at
  once by their one share of the table, `SYS_OBJECTS_SHARE` 128: a Cell object is freed when its capability is
  dropped (docs/m6.md decision 5), so a program that spawns a worker per
  request and drops each handle spawns without end (tests/churn spawns
  150). Everything a spawn makes is
  counted before the slot is taken, and `SYS_E_FULL` is the answer when
  any of it is missing: the Cell object, charged to the spawner's share, which
  is also what everything the spawned cell makes is charged to for its
  life (docs/m6.md decision 5), a
  Space object for the heap or the store when the binary's has none now (a parent under `fork=` runs on
  forks), and the store's table entries for the two; the makers of those
  die when they cannot, and any cell may `SPAWN`. `CELL_START` is refused
  the same way. What a start wires beyond that, a client's Channel to the
  compositor and an owner's to the replicator, its caller makes before it
  asks: init, which answers the gateway's `START` with any failure there,
  `SYS_E_FULL` or `SYS_E_CLOSED`, the cell stopped if it had started, and
  refuses a client when no compositor runs with `SYS_E_INVALID`. A slot a
  cell left, a role cell's included, is free for the next start or spawn:
  the Display's and the Input's holders follow their capabilities, the
  replicator's mark goes with it, and init tells a later cell in the slot
  from the one that left by its incarnation. Under init the slots of the
  line's binaries are kept for init's own starts until it has made them.

## 7) The ABI

Every constant has its "why this value" comment in `cell/sys.h`; the
"Protocol" comment there covers standing and counted receivers, TAKEN
and CLOSED.

| What | Number | Why |
|---|---|---|
| `SYS_OP_CHANNEL_CREATE` | 7 | a = IPA of endpoint 1's handle, b = depth 0..16, c = endpoint 0's rights, d = endpoint 1's, each including SEND or RECV and optional delegation rights; result = endpoint 0's handle |
| `SYS_OP_MSG_SEND` | 8 | the arguments of section 3 |
| `SYS_OP_MSG_RECV` | 25 | after `TIME` 24 |
| `SYS_OP_CAP_CLONE` | 26 | |
| `SYS_OP_SPAWN` | 27 | |
| `SYS_OP_STARTED` | 28 | section 6 |
| `SYS_MSG_NOW` | 1 | `MSG_SEND`'s slot flag, as `SYS_COMMIT_SYNC` is `COMMIT`'s |
| `SYS_RECV_CANCEL` | 1 | `MSG_RECV`'s slot flag |
| `SYS_MSG_CAPS` | 8 | section 5 |
| `SYS_MSG_MAX` | 4000 | a page less the 96-byte header |
| `SYS_SENDS_PENDING_MAX` | 128 | section 3 |
| `SYS_EVENT_TAKEN` | 6 | after `SYS_EVENT_REVISION` 5 |
| `SYS_EVENT_CLOSED` | 7 | |
| `SYS_EVENT_STARTED` | 8 | section 6 |
| `SYS_EVENT_ENDED` | 9 | section 6; its payload a `struct sys_ended`, 16 bytes |
| `SYS_OBJ_CELL` | 7 | after `SYSTEM` 6 |
| `SYS_E_CLOSED` | -8 | after `SYS_E_BUSY` -7 |

The event, one page, read in place:

```mermaid
flowchart TB
  subgraph page["struct sys_event: 4096 bytes, one CQ entry"]
    H1["0: endpoint, uint64_t#59; the cell's handle the message arrived on, the sender's for TAKEN and CLOSED or 0 once it has left the table, the Cell handle for STARTED and ENDED, 0 for the rest"]
    H2["8: size, uint32_t#59; 12: kind, uint32_t"]
    H3["16: seq, uint64_t#59; send order across every endpoint, 0 for an event that is not a message"]
    H4["24: ncaps, uint32_t#59; 28: reserved, 0"]
    H5["32: caps[8], uint64_t#59; the handles the receiver now holds, in the sender's order"]
    P["96: payload[4000]#59; the sender's bytes#59; for TAKEN and CLOSED a uint64_t, the seq or 0#59; for ENDED a struct sys_ended"]
  end
  H1 --> H2 --> H3 --> H4 --> H5 --> P
```

- `struct sys_boot_info` is 120 bytes. Its final words are the entry,
  startup flags, snapshot binding and granted boot Channel directions.
- `SYS_RIGHT_RECV`'s comment: "messages sent to it reach the cell:
  standing, or by MSG_RECV".
- `struct sys_inspect_cap`: a Cell's `size` is the cell's
  index, its `peer` -1; a Channel's `peer` is the object of its other
  endpoint, which a capability to that end has as its `object`
  (docs/m6.md 6).

## 8) In `sv`

- **Everything under the one lock** (docs/m3.md 1). TAKEN and CLOSED go
  through `deliver_and_wake` like every event, from the thread that took
  the message or dropped the last holder; a cell asleep in `WAIT` wakes
  for them. The deadlock rule: a cell waiting for TAKEN is a
  cell in `WAIT`, and a run where every live cell waits with no port,
  input, display or flush pending is a deadlock, which a counted cell with
  no credit and a sender pending to it is. A cell flagged to stop counts
  as one that can act, whatever it was doing: the stop makes a waiting
  cell runnable (section 6).
- **`sv/cap.h`, `sv/cap.c`.** `struct object` holds, for an endpoint, the
  two counts, the depth, the list of its receivers' records with their
  count (section 4) and the round-robin cursor; for a Cell, the slot and
  the incarnation. `struct cap_table` holds a cell's slots and its
  records, the free ones on a list through the same array; a slot names
  its record by index.
  `struct message` carries the capabilities array with its count, the
  sender's slot, incarnation and handle, and whether the send is pending.
  `queue_push` takes the array; `cap_clone` is a `cap_alloc` with the
  counts; a helper decrements an endpoint's counts for a capability's
  rights and returns which directions closed, and `object_create_channel`
  takes the depth.
- **`sv/cell.c`.** `op_channel_create`, `op_msg_send` (the validation of
  every handle before the move, the array, NOW, position against depth,
  the pending count, the port's end), `op_msg_recv`,
  `op_cap_clone`, `op_spawn`, `op_cap_drop` and `cell_finish` (the counts,
  the close rule, a Cell's drop stopping a cell). `deliver` takes, for
  the cell, the oldest message among the endpoints it is a taker of with
  room, consumes a credit, records the completion (the message now at
  position depth − 1, or the taken one for depth 0) as a TAKEN note for
  its sender and wakes that cell, and emits a CLOSED for a credited,
  closed, drained endpoint. `op_msg_send` wakes E's takers in cursor
  order until the queue is empty or none can take, a walk of E's list
  (section 4). A cell's TAKEN and
  CLOSED notes wait in a ring of `SYS_SENDS_PENDING_MAX` in `struct cell`,
  bounded by the pending count they come from; the CLOSED of a credited
  receiver needs no note, since the endpoint's state (closed, empty, a
  credit) is the event until `deliver` emits it. The walk of the cell's
  records at a doorbell is measured (section 10, and
  docs/measurements/cap-table-growth.md).
- **The cascade.** A count reaching zero for RECV on E marks E for
  discard; a loop takes marked endpoints one at a time until none is
  marked, releasing each queued message's capabilities, which may mark
  more; an endpoint is discarded once, so the loop is bounded by
  `SYS_OBJECTS_MAX`. The endpoints that lost their last holder are freed
  after it, each with its peer once that has none either. A Cell capability released this way, or dropped, or
  held by an ending cell, flags and kicks its cell; that cell's own
  `cell_finish` runs on its thread, so no drop runs inside another.
- **`sv/main.c`.** The boot Channel, init's boot endpoint and the ports
  on `object_create_channel`, `sv`'s boot messages on `queue_push`;
  `sv` counts as a holder of SEND, never RECV, on the ends it keeps. The
  binaries into Memory objects at `cell_create`; `sv_cell_spawn` starts a
  spawn: the binary object, the entry, the first message, the
  name, no client, no fork. `sv/inspect.c` names the Cell kind.
- **Fixed limits, static allocation.** The counts, the lists' heads and
  the cursors are in the object table; the receivers' records, with the
  credits and pull handles, in each cell's capability table, as many as
  its slots and three more, for the ports' ends that init is counted on
  before it holds them (`sv/main.c`, `give_port`); the notes in
  `struct cell`; the
  binary objects, one per booted binary, each from the pool of the
  objects under 2 MiB, or a mapping of its own for a binary of 2 MiB or
  more. Nothing allocates on the cell-to-`sv` path.

## 9) The runtime and the language

- **`cell/cell.h`, `cell/hcall.c`:** `cell_channel_create(depth,
  rights0, rights1, &h1)`; `cell_msg_send(endpoint, payload, size,
  handles, count, flags)`; `cell_msg_send_wait` with the same
  arguments, that send and a `cell_wait` in one doorbell (section 3);
  `cell_msg_recv(endpoint, credits)`, which
  pushes the `MSG_RECV` with `hcall_push` and lets the next `cell_wait`
  flush it; `cell_cap_clone(handle, rights)`; `cell_spawn(entry, payload,
  size, handles, count)`. A message's handles are `e->caps[0]` on.
- **`cell/scene.c`:** the ring sent as a READ clone, the client's handle
  kept with its mapping; the tail from the last frame message; a resource
  sent as a READ clone and the client's handle dropped, so the compositor
  holds READ.
- **The language** (docs/lang.md 4, `lang/crtsv.c`): a channel
  whose handle leaves a cell becomes a Channel of this note, `SEND` on
  one endpoint and `RECV` on the other, the depth its buffer's count; a
  `wchan T` across cells is the cell's one capability with SEND counted
  per handle in the runtime, an `rchan T` the one with RECV; a handle in
  a message is a slot of `caps` placed by the type's descriptor, a
  `CAP_CLONE` of the cell's capability or the capability itself when it
  is the side's last there; a send that is pending parks on its seq
  until TAKEN or CLOSED; `select`'s send case is NOW; a cell is counted
  on every endpoint it receives from, from a `MSG_RECV` with
  `SYS_RECV_CANCEL` when its runtime first sees the capability, and
  pulls one credit per coroutine parked in `recv`, pushed with the WAIT;
  `for v in rx` ends on CLOSED; `spawn f args` is `SPAWN` with the
  arguments as the first message and the root's tag as the entry;
  `drop c` of a `cell` is `CAP_DROP`. `sendraw`'s gift is a `CAP_CLONE`
  of a Memory capability with READ, sent in a `handles[1]`, the gift's
  own handle kept. What the runtime works around is in lang.md 8:
  standing from arrival, no event for room, no op that says a
  capability's kind.

## 10) Measurements

AGENTS.md 2.5: the ring's event path and `deliver` are under every
cell. Before, three boots each: `./run.sh _build/tests/ping.bin
_build/tests/pong.bin` (ns per round trip, exits per cell) and `./run.sh
_build/tests/hello.bin` (sync and batched), with the machine, kernel,
host page size and that the host is nested under
Virtualization.framework. After, in
docs/measurements/lang-b2-mailbox.md:

| Measure | How |
|---|---|
| ping and pong, standing | the 1,000 round trips, both cells standing on the boot Channel |
| ping and pong, counted | the same with `cell_msg_recv(ep, 1)` pushed before each `cell_wait` in both: the pull costs no exit, which the exit counts show |
| hello | sync and batched, three boots, against the before numbers: `deliver`'s scan at every doorbell is the path |
| the clicker | `./run.sh compositor=0 gpu=2 input=tests/clicker.input frames=250 _build/apps/compositor.g.bin _build/tests/clicker.g.bin _build/apps/gpu.bin`, the transcript word for word and frame 200's hash against the C clicker on the same binary |
| `tests/spawn` | the time from `SPAWN` to the spawned cell's first line, for the record |

## 11) Acceptance

1. **`tests/channel`** in one cell: a Channel of depth 1 with a RECV-only
   and a SEND-only endpoint from `CHANNEL_CREATE`; a send that completes
   at once and one that is pending, with its seq; the TAKEN event after
   the pull; `CAP_CLONE` with narrowed rights, and the WRITE refusal; a
   move leaving the sender's slot (the old handle `SYS_E_INVALID`, the
   received one mapped and read); the refusals (`SYS_E_RIGHTS` on a
   RECV-only endpoint, NOW with a full buffer and no taker, nine handles,
   a repeated handle, the endpoint sent through itself, a pull beyond the
   CQ); twenty capabilities with RECV on one endpoint, each pulled on
   and its message named by it, and a message arriving once when all but
   one are dropped; a send taken at once by a pull already made, result
   0; several
   events from one `WAIT` in send order; closing by drop: the last SEND
   dropped, the queue drained, then the pull's `SYS_E_CLOSED` and the
   CLOSED event for the credit left; the last RECV dropped, the pending
   sender's CLOSED with the seq; a pending send's TAKEN and CLOSED naming
   0 once the handle it went through was dropped; a send and its `WAIT`
   in one doorbell,
   and three refused sends whose `WAIT` does not park (section 3), nor
   does it behind a refused send or a refused pull
   pushed ahead of an exit that is no doorbell, a load from the doorbell
   page, which serves no slot; the knock on the boot Channel when it has
   one, waking `tests/wait`.
2. **`tests/ping` and `tests/pong`** on the mailbox API: the pattern through
   a READ clone, 1,000 round trips standing, 1,000 with the send and the
   `WAIT` in one doorbell and 1,000 counted, each printed; `pong` reads
   `ping`'s last message after `ping` exited.
3. **`tests/readonly`** gets its READ-only handle from `CAP_CLONE`, writes
   through it, and the run ends with the fault record.
4. **`tests/spawn`** (C): entry 0 creates a Channel with a RECV-only
   endpoint for itself and a SEND-only one, spawns two cells of entry 1
   with a clone of the SEND end each, and prints the two identical lines
   they send back, in either order; then spawns an entry 2 that only
   waits, drops its Cell handle, and the console shows `sv` stopping it
   and the parent's line after. With `gateway=`, `EXITED` names
   `spawn.bin#2`.
5. **`tests/wait`** still reports its deadlock, alone and beside
   `tests/hello`.
6. **Everything else unchanged:** the compositor with its clients, the
   gateway with `garden`, `tests/kvsync` through `garden link`, the fault
   tests, the scripted frames' hashes, `tests.clicker`'s transcript and
   hashes against the C clicker's.
7. **The numbers** of section 10 in docs/measurements/.
8. **`make`** green with `-Werror`, the lang tests and the store's
   model tests passing; `AGENTS.md` 4 lists `tests/spawn` and
   `tests/channel`.

## 12) Order of work

The steps it was built in.

1. **The numbers before.** Section 10.
2. **`cell/sys.h`:** the ops, flags, kinds, error, the event and
   boot-info layouts, `SYS_MSG_CAPS`, `SYS_SENDS_PENDING_MAX`, the
   protocol comment.
3. **`sv/cap.h`, `sv/cap.c`, `sv/cell.c`, `sv/main.c`, `sv/inspect.c`:**
   the counts and the close rule; the move and `CAP_CLONE`; depth,
   pending sends, TAKEN and NOW; `MSG_RECV`, credits and round robin;
   the binary objects, `SPAWN`, the Cell object and its drop.
4. **`cell/hcall.c`, `cell/cell.h`, `cell/scene.c`, `cell/scene.h`** and
   every app for the signatures and `caps[0]`; the ring's tail into the
   frame message; the compositor on a READ ring.
5. **`lang/crt.c`, `lang/cmsg.c`, `tests.clicker`:** the layout, the
   clone in `sendraw`, the tail from the frame; the clicker against the
   C clicker.
6. **The apps:** `tests/ping`, `tests/pong`, `tests/channel`,
   `tests/readonly`, `tests/spawn`; `tests/kv`, `tests/board`, `tests/space`
   on `CAP_CLONE`; `tests/wait` checked.
7. **The docs:** docs/measurements/lang-b2-mailbox.md; lang.md 2, 4 and
   8; lang_plan.md B2's "Done"; docs/m4.md 3's ring paragraph pointing
   here; AGENTS.md 4.

## 13) Decisions

Each is a `Decision:` comment at the place in the code.

1. **A Channel is a pair of endpoints; each direction is a mailbox.**
   `endpoint T` is two handles over one capability (section 1).
2. **Close by count, drain then CLOSED, no close op.** `sv` makes every
   capability, so the counts are exact, and a close op would be a second
   way to say what a drop says (section 2).
3. **A send completes at once when a taker takes it during the send or
   it enters the buffer; a pending send completes when its message
   enters the buffer**, the first depth positions of the queue, which for
   depth 0 is its take. Completing a send when its message is taken
   would, for depth d > 0, make a sender wait d takes longer than Go's
   and A6b's in-cell channel: a program that sends d + 1 values and then
   waits for the receiver's reply would deadlock under that rule and runs
   under Go's; and a rendezvous send with a receiver waiting
   completes with result 0 and no event, which is what NOW needs to ever
   succeed on a rendezvous (section 3).
4. **Taken means on the receiving cell's CQ**, not read by a coroutine in
   it: `sv` cannot see the cell's scheduler, and a rendezvous that waited
   for a coroutine would make a cell's progress depend on another cell's
   program (section 1).
5. **Standing by default, counted by opt-in, for good.** A receiver
   that never pulls needs nothing; a cell that pulls once has a scheduler
   that wants to say when, and switching back would make the event
   stream's meaning depend on history (section 4).
6. **Delegation is explicit.** A transfer moves or lends one handle with
   the rights its sender selects. Duplication checks the object's allowed
   access rights (section 5).
7. **The scene ring's tail goes into the frame message.** The alternative,
   a WRITE clone for Memory objects, would make exclusive WRITE a
   convention again; the compositor reads the ring only at a present,
   which a frame message answers, so the client loses nothing (section 5).
8. **`SYS_MSG_CAPS` is 8**, in every event (section 5).
9. **`SPAWN` needs no System handle**, takes an entry index, and gives a
   Cell capability with WRITE and TRANSFER, whose drop ends the cell. The heap is
   the binary's, shared, as a second cell of the binary gets it; what an
   entry may touch is the language's (section 6).
10. **A spawned cell's RAM is a copy of its binary's Memory object**, kept
    per cell; no file is read twice (section 6).
11. **The cascade is a loop**: of endpoints to discard, of slots to drop;
    a stop is a flag and a kick, so no cell's end runs inside another's
    (section 8).
12. **TAKEN is 6 and CLOSED 7**, after REVISION's 5 (section 7).
13. **`SYS_SENDS_PENDING_MAX` is 128**, the language's coroutine table
    (section 3).
14. **A ROOM event is not in B2**; a full queue is a refusal until an
    app needs more (section 3).
15. **A stop makes a waiting cell runnable** before waking it, so that the
    deadlock rule counts a cell about to end as one that can act
    (sections 6 and 8).
16. **A spawn is refused up front for everything it makes**, since the
    makers die where they cannot make, and any cell may `SPAWN`; a slot a
    cell left, a role cell's too, is reused, the role following the
    capability, not the slot (section 6).
17. **A pull on a closed, drained direction gets its CLOSED as an event**
    beside `SYS_E_CLOSED`, since the runtime's pull is pushed and its
    result unread (sections 2 and 4); a pushed pull's other refusals are a
    bug in the program, which the runtime turns into a fault: `sv` answers
    the `WAIT` of the same doorbell with `SYS_E_INVALID` instead of parking
    the cell, and the runtime checks its pushed pulls' results at the
    doorbell's return and asserts a `WAIT`'s result.
18. **A message may not carry a capability to the endpoint it lands at**
    (section 3), and **a receiver with no room for a message's capabilities
    ends as a cell, not as the run** (section 5). With them: a cycle the
    first rule does not reach, two Channels each holding the other's
    last RECV, is collected where a cell ends, by a walk from the cells'
    tables through the queues a RECV there can take (section 3), so that
    what it holds is not kept, nor its makers' slots charged, for the
    run; the
    exclusion rule of docs/kvr.md 2 counts a Space capability in transit
    as held; a port lives as
    long as a capability with RECV on its endpoint does, in a table or in
    transit, and unbinds with the last one's release; `sv` holds SEND and
    never RECV on the ends it keeps, so that a send toward one, a boot
    endpoint's far end or a port's end once unbound, is `SYS_E_CLOSED`
    instead of a message queued where nothing reads; a cell that takes
    its own message is checked for room with the handles it sends still
    in its table; the window's IPA space is a cell's lifetime bound on
    what it maps; and a start counts the store's table entries it would
    create. The two-Channel cycle of section 3 stays a stated limit, with
    a port's endpoint parked in it keeping the run from the deadlock
    report.
19. **A send and its `WAIT` share a doorbell with no new op, and a `WAIT`
    whose doorbell's latest send was refused does not park** (section
    3). (A call op in the style of seL4's, the callee run at once and
    the caller resumed by its reply, gains nothing that needs an op:
    where it was faster than this, the gain came from which host thread
    ran the callee, which needs no op; and a call is a cell blocking on
    another cell, which docs/concurrency.md 1 rules out. A `WAIT` that
    parks after a refused send would need every caller to ring two
    doorbells whenever a send can be refused, which is always.)
20. **What `sv` keeps per receiving cell lives in that cell**, a record
    for each endpoint it holds RECV on, in its capability table, and the
    endpoint lists the records in the order of the cells. A table by
    cell in every object is objects times cells, and every endpoint pays
    for the cells there are; a set of a fixed size in the endpoint
    bounds the capabilities with RECV that may exist, in tables and in
    transit, which a program of two cells meets by sending clones of one
    `rchan` faster than they are read, and which one holder can use up
    for another. In the cell, the bound is the table's, which a cell has
    always had: `CAP_CLONE` is refused for a full table, one that cannot
    grow by a step past every index or its slot's share or the machine's
    room, and for nothing else (section 4).
