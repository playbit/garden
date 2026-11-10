# Mailbox Channels and SPAWN

Status: built, 2026-11-09, the B2 step of
[docs/lang_plan.md](lang_plan.md). The design it serves is
[docs/lang.md](lang.md) section 4: one kind of channel everywhere, Go's
semantics with values copied, two single-owner handles per channel, closed
by the count of holders, and `spawn` starting a cell from the same image.
Inside one cell the language has all of it since A6b; across cells it
needs `sv`'s Channel of [docs/m1.md](m1.md) 2.2, an endpoint pair with a
queue of 16 and one capability per message, to become a mailbox. This note
settles what the Channel becomes, how a send completes, how a cell
receives, how a capability moves, what `SPAWN` makes, and every number.
A7 built the language's side on it (section 9).

Tier A (AGENTS.md 2.6) and high blast radius: `cell/sys.h`, `sv/cap.c`,
`sv/cell.c` and `cell/hcall.c` decide what a cell may send, receive and
hold.

## Goal

A channel in the language is a queue with any number of holders on each
side, each holder's handle a right to send or to receive, closed when a
side's last holder is gone. `sv`'s Channel is one holder per end and a
copy of the capability per send, and nothing in it says when a value was
taken, which an unbuffered `send` and a `select` on a send need. B2 makes
the two the same thing: a direction of a Channel is one queue, `sv` counts
the capabilities with SEND and with RECV on each endpoint, a send can be
pending until a receiver has its message, a cell can ask for the next
message instead of having every message pushed at it, a capability in a
message moves out of the sender's table, and a cell can start another
cell of its image with a first message. Everything that runs today keeps
running unchanged where it does not ask for the new things.

## Scope

- **The Channel's shape, the ops, the event, the boot info.** `cell/sys.h`
  changes; `docs/m1.md` 2.2 is superseded by this note for the Channel.
- **`sv`:** the counts, the queue's completion rule, the takers and their
  credits, the move of a capability, the Cell object, `SPAWN`, the cascade
  of closes and stops.
- **The C runtime and the apps:** the new signatures; `apps/ping`,
  `apps/pong`, `apps/channel`, `apps/readonly` on the new semantics;
  `apps/spawn`, new; every other app for the changed signatures only.
- **The generated runtime** (`lang/crt.c`, `lang/cmsg.c`): the event's
  layout and `MSG_SEND`'s arguments, nothing more. `apps/clicker.g` prints
  what it prints and its frames hash as they do.
- **The scene ring's tail** moves from the ring to the compositor's frame
  message (section 5): the one place in the system where two cells write
  one Memory object, which exclusive WRITE ends.
- **Out:** the language's `spawn`, `select` on an `sv` endpoint and typed
  messages with capability fields, which A7 built on this ABI (section
  9); `move` on a send; a ROOM event for a sender that wants to know
  when a full queue has room (with the app that needs it); a close op;
  freeing objects (docs/m6.md
  decision 5 holds: an object lives for the run); a spawned cell's choice
  of heap (it shares its image's, as a second cell of the image does
  today); what a spawned entry may touch, which is the language's (A8);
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

- **A Channel stays a pair of endpoints.** `SYS_OBJ_CHANNEL` is one
  endpoint of a pair, as it is; a capability names an endpoint with SEND,
  RECV or both. The boot Channel, the compositor's client Channels, the
  gateway's port and the peer port stay one capability each, and
  `endpoint T` in the language stays two handles over one capability. What
  changes is what an endpoint is: a message sent on F lands in E's queue,
  as today, and E's queue is a mailbox, one queue with any number of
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
- **The queue's slots stay 16** (`SYS_CHANNEL_DEPTH`), one page of payload
  each; the **depth** is a number 0 to 16 set at `CHANNEL_CREATE`, the
  same for both directions, saying how many of the slots are the buffer
  Go's semantics name (section 3). A Channel `sv` makes has depth 16: its
  sends complete at once or refuse, as today.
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
  it holds, which is what the compositor, the gateway and `apps/wait`
  do today. This is lang.md 4's drain-then-None.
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
- **What this means for what runs today.** Two cells on the boot Channel:
  when one exits, the other's sends return `SYS_E_CLOSED` instead of
  queuing into a hole, and its queued messages still arrive; `apps/pong`
  reads `apps/ping`'s last message after `ping` has exited, as today. A
  client of the compositor that exits closes the compositor's end of its
  Channel: the compositor hears GONE as today and a late frame message to
  it is refused with `SYS_E_CLOSED`, which `send_or_say` reports as it
  reports a full queue. `apps/wait` beside `apps/hello` holds the boot
  Channel's endpoint 1, is standing, and waits; `hello` exits, nothing
  pends, and `sv` reports the deadlock as it does today.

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

- **`MSG_SEND`** 8 keeps its number with new arguments: a = the endpoint
  handle (SEND), b = the payload's IPA, c = its size, 0 to `SYS_MSG_MAX`,
  d = the IPA of a `uint64_t handles[e]` or 0, e = their count, 0 to
  `SYS_MSG_CAPS`, f = 0; the slot's flags `SYS_MSG_NOW` or 0. The payload
  is copied at once, as today.
- **A send completes at once or is pending.** The message is queued at E
  and `sv` offers it to E's takers (section 4) before the op returns. It
  completes at once, result 0, when a taker took it during the send, or
  when it lands at a position in E's queue below E's depth, the buffer.
  Otherwise the send is **pending**: result = the message's seq,
  positive, and the sender gets `SYS_EVENT_TAKEN` (endpoint = the handle
  it sent on, size 8, the payload the seq) when the send completes. With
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
  is `SYS_E_FULL`, a refusal as today: nothing in `sv` waits for room,
  and no event says when there is some. One comes with the app that
  needs it; until then a sender that was refused sends again later, as a
  client of the compositor presents and waits, and the language's `send`,
  which has no refusal to give, ends its cell with a message (lang.md 4).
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
  `WAIT`'s. A pull pushed before the two
  (`cell_msg_recv`, section 4) goes out with them. What it saves is in
  docs/measurements.md, "a send and its WAIT in one doorbell" and "the
  hand-off": the exits of a round trip halve, which on the nested Mac
  took a few percent off the time by itself, because the two exits saved
  ran while the other cell worked on another CPU; and since the same day
  `sv` hands the thread of a cell that ends a doorbell so to the one cell
  the doorbell woke (docs/m3.md 2, the hand-off), which takes the two
  wakes off the path and leaves the round trip its two exits. No cell
  can tell: the cell waits as the diagram says, whichever thread runs
  the other.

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
  send finds it by the seq. `sv` records the sender's slot and its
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
  behind the cycle, a Cell's or a Space's, is held for the run. A stated
  limit, decided on 2026-11-09 to stay so (section 13, decision 18):
  collecting such a cycle needs a reachability check over the queues
  from the cells' tables, which belongs with the freeing of objects
  (docs/m6.md decision 5), and objects live for the run until then. A port's endpoint parked in such a cycle keeps its port bound,
  so a run whose cells all wait is not reported as a deadlock but hangs,
  with no taker for the agent's HALT: the VM is ended from outside. A
  message to a port's end (the agent's, the peer's) carries no handles
  and is never empty, as today: its bytes go out to the Mac and nothing
  is queued; once the port has unbound, a send there is `SYS_E_CLOSED`,
  as toward any end `sv` keeps (section 1), since nothing could take it.

## 4) Receiving: standing by default, a pull by opt-in

- **Standing.** Every cell holding RECV on an endpoint starts standing on
  it: messages flow to its CQ as they do today, as the CQ has room, oldest
  first, in send order across every endpoint the cell holds. The
  compositor, the gateway, the scene library, `apps/kvsync` and the twenty
  C receive sites change nothing.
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
  finds the event. This is the way around the op per message the plan
  feared; `WAIT` itself is unchanged but for two answers, section 3's
  after a refused send and this one: a `WAIT` in the
  same doorbell as a `MSG_RECV` refused with other than `SYS_E_CLOSED`,
  with the CQ empty, completes with `SYS_E_INVALID` instead of parking,
  since nobody reads a pushed pull's result and a cell parked on a pull
  it never made would never wake; back in the cell, the runtime's check
  of its pushed pulls' results at the doorbell's return ends the cell
  with a fault record, as its assertion of the `WAIT`'s result does for a
  pull pushed by other means. A port's bytes (docs/m6.md 2) queue at the
  port's endpoint for its takers the same way, wherever the endpoint
  went, and the port lives as long as a capability with RECV on that
  endpoint does, in a table or in transit.
- **Takers and round robin.** A cell is a taker of E when it holds RECV on
  E and is standing on it or has a credit on it. The oldest message at E
  goes to a taker with room on its CQ; when several have room, the one
  after the last one served, a cursor per endpoint. A message nobody can
  take waits in the queue until a taker has room or a credit; a cell that
  frees CQ entries or adds credits takes what it may at its next doorbell,
  as `deliver` fills a CQ today.
- **Per endpoint object:** `uint8_t credit[SYS_CELLS_MAX]`, with a
  sentinel for standing, and `uint64_t pull_handle[SYS_CELLS_MAX]`, the
  handle the event names: the latest pull's for a counted cell, and for a
  standing cell the first slot in table order that names the endpoint, as
  `oldest_queued` picks it today. A cell that holds two handles on one
  endpoint is one taker with one credit count.
- **The event order on a CQ** is the cell's own events first (COMMITTED,
  FRAME, REVISION, INPUT, as today), then its TAKEN and CLOSED events in
  the order they arose, then messages, oldest first. A reply from a
  receiver therefore never comes before the TAKEN for the send it answers.

## 5) Handles move; `CAP_CLONE` copies; WRITE is exclusive

- **`CAP_CLONE`** 26: a = a handle, b = rights, a nonzero subset of the
  handle's that never includes WRITE, c to f = 0. Result = a new handle in
  the same cell to the same object with those rights and no mapping, or
  `SYS_E_RIGHTS` for rights the handle lacks or WRITE, `SYS_E_FULL` with
  no free slot. The counts of a Channel endpoint grow by the clone's
  rights. This is the language's `clone h`, and the way to a READ-only
  handle, which `apps/readonly`, `apps/kv`, `apps/board` and `apps/space`
  make today by sending a capability to themselves with narrowed rights.
- **`MSG_SEND` moves.** Every handle in the message is validated before
  anything moves, so a bad one refuses the whole send and nothing is
  half sent; then each capability leaves the sender's table with its
  rights as they are, its mappings removed as `CAP_DROP` removes them,
  and arrives in the receiver's table from the event. The rights argument
  of today's `MSG_SEND`, the rights a copy arrives with, goes: narrow with
  `CAP_CLONE` first. A receiver whose table has no room for a message's
  capabilities ends, as a fault ends it: the cell, not the run, where one
  capability a message ended the run before; the message stays for
  another taker or the close. A role cell's end is the run's, as its
  fault is. The handles leave the sender's table after the offer, so
  that a refused send leaves them where they were: a cell that takes
  its own message needs room for them beside the ones it sends. A mapping's memslot id goes back at the unmap, so a clone,
  map, drop loop never runs `sv` out of ids; the window region's IPA
  space is not given back, so the same loop is refused `SYS_E_FULL` once
  512 MiB are spent, a cell's lifetime bound on what it maps: the spans,
  and in front of each mapping of 2 MiB or more the IPAs up to the next
  one that agrees with its host memory modulo 2 MiB, less than 2 MiB
  each time (`cell/sys.h`, the window region).
- **WRITE is exclusive by construction.** Only the creator's capability
  ever has WRITE (`MEM_CREATE`, `SPACE_CREATE`, `SPAWN`, and what `sv`
  gives at boot), a clone never has it, and a send moves it. Among what
  cells can do, an object has one writer at a time, which is what lang.md
  4 says a writable Memory capability is and lang.md 8 asked `sv` to
  enforce. What `sv` hands out at boot is `sv`'s: two cells of one image
  hold WRITE on one heap and one default store (docs/m2.md 1, the
  single-writer convention), the compositor and the gateway hold the tree
  object with WRITE and READ.
- **The scene ring's tail.** The ring of cell/scene.h is the one Memory
  object two cells write: the client writes `head` and the records, the
  compositor writes `tail` (docs/m4.md 3, its decision after a first run
  faulted on a READ-only ring). Under exclusive WRITE the compositor holds
  a READ clone of the ring and keeps the tail itself, and the client
  learns it from the compositor's `SCENE_MSG_FRAME`, which gains
  `uint64_t tail`, the bytes the compositor has read: the compositor
  reads the ring only at a `PRESENT` (`drain`), and a `FRAME` answers the
  present, so the client has the new tail with the message it waits for
  anyway, and a client that fills more than its ring between two frames
  sees `SYS_E_FULL` from `cell_node_put` and presents and waits, which is
  what the protocol says a full ring is. cell/scene.c keeps the tail from
  the last frame; `apps/clicker.g` reads it from its `Frame` record
  instead of the ring's header; `apps/compositor.c` maps the ring READ
  and writes its `tail` into the frame message; `apps/badring` sends a
  READ clone and corrupts its own header as before. The frames hash as
  they do, since nothing drawn changes (decision 7).
- **The event and the message.** `struct sys_event` loses `cap` and gains
  `uint32_t ncaps` and `uint64_t caps[SYS_MSG_CAPS]`, the handles the
  receiver now holds, in the sender's order; `struct message` in `sv`
  carries the capabilities the same way, as object and rights each, plus
  the sender's slot, incarnation and handle for TAKEN. The capabilities
  `sv` itself puts in messages (DISPLAY, INPUT, CLIENT, AGENT, SYSTEM,
  TREE) use the array, one each.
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
  participant G as gateway
  P->>S: SPAWN entry 1, a payload, two handles
  S->>S: a free slot or SYS_E_FULL#59; the handles validated#59; RAM from the image object#59; entry 1 in the boot info, boot_cap 0#59; the heap and the store by the image's name
  S->>K: event 0: SYS_EVENT_MESSAGE, endpoint 0, the payload, the two handles in K's table
  S-->>P: a Cell capability, WRITE
  Note over K: runs cell_main with boot->entry = 1
  P->>S: CAP_DROP of the Cell capability (or P ends, or the message holding it is discarded)
  S->>K: stopped, as CELL_STOP: SYS_EXIT_STOPPED
  S->>G: EXITED, the cell's name "parent#1"
```

- **`SPAWN`** 27: a = the entry index, b = the payload's IPA, c = its
  size, d = the IPA of `uint64_t handles[e]` or 0, e = their count, as
  `MSG_SEND`'s message; f = 0. Any cell may call it: no System handle,
  since a cell starting a cell of its own image is the language's
  `spawn`, not the agent's `START`. Result = a handle to a new Cell object
  with WRITE, or `SYS_E_FULL` with no free slot or object, `SYS_E_BUSY`
  when the replicator writes the image's heap or store (docs/kvr.md 2,
  as `CELL_START` refuses), `SYS_E_INVALID`
  or `SYS_E_BOUNDS` as `MSG_SEND` refuses, and `SYS_E_INVALID` when the
  spawned name would not fit `SYS_BOOT_PATH_MAX`.
- **A pristine copy of the image.** Every cell's image lives in a Memory
  object from the pool, kept in `struct cell` with its size: `cell_create`
  loads the file into one at boot, and `CELL_START` has one already (the
  gateway's). A spawned cell shares its parent's image object and its RAM
  is a copy of it, through `cell_prepare` and `sv_cell_start`'s path: a
  free slot, its RAM dropped and zero, the image copied in, the heap and
  the default store found by the image's name with no fork, which is how
  a second cell of one image gets them today (sv/space.c `boot_space`
  derives the id from the path and gives each cell a handle; two
  `apps/counter` in one boot share one heap, docs/measurements.md, M6
  step 3). The spawned cell is not a client of the compositor. What a
  spawned entry may touch in the shared heap is the language's business
  (A8; a program of the language touches none of it until then), as it
  is for two cells of one image now.
- **The boot info** gains `uint64_t entry`, 104 bytes with K4's `sync`: 0 for a booted or
  loaded cell, the index `SPAWN` was given for a spawned one, which
  `cell_main` reads to choose what to run; `boot_cap` is 0 for a spawned
  cell. Its first message is event 0 of its CQ before it runs, a
  `SYS_EVENT_MESSAGE` with endpoint 0, the payload and the capabilities,
  which `cell_init`'s check of `cq_head` allows (a peer could always send
  before a cell's first instruction).
- **The Cell object**, `SYS_OBJ_CELL` 7, records the slot and its
  **incarnation**, a counter `sv` bumps every time a cell starts in the
  slot, so that a drop after the slot was reused is a no-op. Its
  capability has WRITE alone: it cannot be cloned (a clone never has
  WRITE and must have something) and moves when sent, so a cell has one
  owner, as the language's `cell` handle does.
- **Dropping it ends the cell.** `CAP_DROP` of the capability, the end of
  the cell holding it, or the discard of a message carrying it ends the
  spawned cell as `CELL_STOP` does: `sv` marks it stopping and kicks its
  thread, which ends it under the lock with `SYS_EXIT_STOPPED`, reported on
  the console and to the gateway as `EXITED`. A cell asleep in `WAIT` is
  made runnable by the stop before it is woken, so that the deadlock rule
  (section 8) counts a cell about to end as one that can still act; without
  that, a parent exiting with the handle held ended the run as a false
  deadlock, since the child's thread had not run yet. The cascade through the Cell
  capabilities the ending cell holds is `cell_finish`'s loop over its
  slots, each drop a flag and a kick, so a tree of spawned cells ends
  without recursion. A spawned cell that has exited leaves its capability
  valid and inert; the gateway's `STOP` ends a spawned cell as any other.
- **The name** of a spawned cell, in `sv`'s lines, in `EXITED` and in the
  inspector, is its parent's name, `#` and the entry index:
  `/garden/_build/apps/spawn.bin#1`. Its heap and store are its image's,
  named by the path alone.
- **The limit.** Objects live for the run (docs/m6.md decision 5), so a
  run's spawns are bounded by `SYS_OBJECTS_MAX`, 512, less what else the
  run makes; live cells by `SYS_CELLS_MAX`, 8. A program that spawns a
  worker per request will meet the first; freeing comes with the
  store-backed objects, measured then. Everything a spawn makes is
  counted before the slot is taken, and `SYS_E_FULL` is the answer when
  any of it is missing: the Cell object, a Space object for the heap or
  the store when the image's has none yet (a parent under `fork=` runs on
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
  line's images are kept for init's own starts until it has made them.

## 7) The ABI

Every constant gets its "why this value" comment in `cell/sys.h`; the
"Protocol" comment is rewritten for standing and counted receivers, TAKEN
and CLOSED.

| What | Number | Why |
|---|---|---|
| `SYS_OP_CHANNEL_CREATE` | 7 | kept; a = IPA of endpoint 1's handle, b = depth 0..16, c = endpoint 0's rights, d = endpoint 1's, each a nonzero subset of SEND and RECV; result = endpoint 0's handle |
| `SYS_OP_MSG_SEND` | 8 | kept; the arguments of section 3 |
| `SYS_OP_MSG_RECV` | 25 | after `TIME` 24 |
| `SYS_OP_CAP_CLONE` | 26 | |
| `SYS_OP_SPAWN` | 27 | |
| `SYS_MSG_NOW` | 1 | `MSG_SEND`'s slot flag, as `SYS_COMMIT_SYNC` is `COMMIT`'s |
| `SYS_RECV_CANCEL` | 1 | `MSG_RECV`'s slot flag |
| `SYS_MSG_CAPS` | 8 | section 5 |
| `SYS_MSG_MAX` | 4000 | a page less the 96-byte header |
| `SYS_SENDS_PENDING_MAX` | 128 | section 3 |
| `SYS_EVENT_TAKEN` | 6 | K4 took 5 for `SYS_EVENT_REVISION` |
| `SYS_EVENT_CLOSED` | 7 | |
| `SYS_OBJ_CELL` | 7 | after `SYSTEM` 6 |
| `SYS_E_CLOSED` | -8 | after `SYS_E_BUSY` -7, which K4 took |

The event, one page, read in place:

```mermaid
flowchart TB
  subgraph page["struct sys_event: 4096 bytes, one CQ entry"]
    H1["0: endpoint, uint64_t#59; the cell's handle the message arrived on, or the sender's for TAKEN and CLOSED, 0 for the rest"]
    H2["8: size, uint32_t#59; 12: kind, uint32_t"]
    H3["16: seq, uint64_t#59; send order across every endpoint, 0 for an event that is not a message"]
    H4["24: ncaps, uint32_t#59; 28: reserved, 0"]
    H5["32: caps[8], uint64_t#59; the handles the receiver now holds, in the sender's order"]
    P["96: payload[4000]#59; the sender's bytes#59; for TAKEN and CLOSED a uint64_t, the seq or 0"]
  end
  H1 --> H2 --> H3 --> H4 --> H5 --> P
```

- `struct sys_boot_info` gains `uint64_t entry` after K4's `sync`: 104
  bytes; the static assertion and `cell_init`'s checks follow.
- `SYS_RIGHT_RECV`'s comment changes from "the cell may WAIT on it" to
  "messages sent to it reach the cell: standing, or by MSG_RECV".
- `struct sys_inspect_cap` gains nothing: a Cell's `size` is the cell's
  index, its `peer` -1; a Channel's `peer` stays the lowest cell holding
  any capability on the other end, -1 for none or `sv`'s.

## 8) In `sv`

- **Everything under the one lock** (docs/m3.md 1). TAKEN and CLOSED go
  through `deliver_and_wake` like every event, from the thread that took
  the message or dropped the last holder; a cell asleep in `WAIT` wakes
  for them. The deadlock rule is unchanged: a cell waiting for TAKEN is a
  cell in `WAIT`, and a run where every live cell waits with no port,
  input, display or flush pending is a deadlock, which a counted cell with
  no credit and a sender pending to it is. A cell flagged to stop counts
  as one that can act, whatever it was doing: the stop makes a waiting
  cell runnable (section 6).
- **`sv/cap.h`, `sv/cap.c`.** `struct object` gains, for an endpoint, the
  two counts, the depth, the credits and pull handles per cell and the
  round-robin cursor; for a Cell, the slot and the incarnation.
  `struct message` gains the capabilities array with its count, the
  sender's slot, incarnation and handle, and whether the send is pending.
  `queue_push` takes the array; `cap_clone` is a `cap_alloc` with the
  counts; a helper decrements an endpoint's counts for a capability's
  rights and returns which directions closed, and `object_create_channel`
  takes the depth and the rights.
- **`sv/cell.c`.** `op_channel_create`, `op_msg_send` (the validation of
  every handle before the move, the array, NOW, position against depth,
  the pending count, the port's end as today), `op_msg_recv`,
  `op_cap_clone`, `op_spawn`, `op_cap_drop` and `cell_finish` (the counts,
  the close rule, a Cell's drop stopping a cell). `deliver` takes, for
  the cell, the oldest message among the endpoints it is a taker of with
  room, consumes a credit, records the completion (the message now at
  position depth − 1, or the taken one for depth 0) as a TAKEN note for
  its sender and wakes that cell, and emits a CLOSED for a credited,
  closed, drained endpoint. `op_msg_send` wakes E's takers in cursor
  order until the queue is empty or none can take. A cell's TAKEN and
  CLOSED notes wait in a ring of `SYS_SENDS_PENDING_MAX` in `struct cell`,
  bounded by the pending count they come from; the CLOSED of a credited
  receiver needs no note, since the endpoint's state (closed, empty, a
  credit) is the event until `deliver` emits it. `cell_holds_recv` and
  `oldest_queued`'s scan as the only taker rule go; the scan of the
  table at a doorbell stays what it is and is measured.
- **The cascade.** A count reaching zero for RECV on E marks E for
  discard; a loop takes marked endpoints one at a time until none is
  marked, releasing each queued message's capabilities, which may mark
  more; an endpoint is discarded once, so the loop is bounded by
  `SYS_OBJECTS_MAX`. A Cell capability released this way, or dropped, or
  held by an ending cell, flags and kicks its cell; that cell's own
  `cell_finish` runs on its thread, so no drop runs inside another.
- **`sv/main.c`.** The boot Channel, the compositor's and the gateway's
  endpoints and the ports on the new `object_create_channel` and
  `queue_push`; `sv` counts as a holder of SEND, never RECV, on the ends it keeps. The
  images into Memory objects at `cell_create`; `sv_cell_start` grows a
  form for a spawn: the image object, the entry, the first message, the
  name, no client, no fork. `sv/inspect.c` names the Cell kind.
- **Fixed limits, static allocation.** The counts, credits, pull handles
  and cursors are in the object table; the notes in `struct cell`; the
  image objects in the pool, one per booted image, which the pool's 512
  MiB holds many times over. Nothing allocates on the cell-to-`sv` path.

## 9) The runtime and the language

- **`cell/cell.h`, `cell/hcall.c`:** `cell_channel_create(depth,
  rights0, rights1, &h1)`; `cell_msg_send(endpoint, payload, size,
  handles, count, flags)`; `cell_msg_send_wait` with the same
  arguments, that send and a `cell_wait` in one doorbell (section 3);
  `cell_msg_recv(endpoint, credits)`, which
  pushes the `MSG_RECV` with `hcall_push` and lets the next `cell_wait`
  flush it; `cell_cap_clone(handle, rights)`; `cell_spawn(entry, payload,
  size, handles, count)`. Events are read as today, `e->caps[0]` where
  `e->cap` was.
- **`cell/scene.c`:** the ring sent as a READ clone, the client's handle
  kept with its mapping; the tail from the last frame message; a resource
  sent as a READ clone and the client's handle dropped, so the compositor
  holds READ as today.
- **The language** (docs/lang.md 4, `lang/crtsv.c`, since A7): a channel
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

AGENTS.md 2.5: the ring's event path and `deliver` change under every
cell, so the numbers come first. Before any code, on main, three boots
each: `./run.sh _build/apps/ping.bin _build/apps/pong.bin` (ns per round
trip, exits per cell) and `./run.sh _build/apps/hello.bin` (sync and
batched), with the machine, kernel, host page size and that the host is
nested under Virtualization.framework. The latest numbers on record
(docs/measurements.md, M6 step 3 and lang A6e): ping with pong 106,143 ns
per round trip; hello 28,896 ns per sync round trip and 31 ns per batched
op, 1,001,035 exits, the C hello 28,685 and 31 on the A6e image.

After, in the "lang B2" section of docs/measurements.md:

| Measure | How |
|---|---|
| ping and pong, standing | the 1,000 round trips as today, both cells standing on the boot Channel |
| ping and pong, counted | the same with `cell_msg_recv(ep, 1)` pushed before each `cell_wait` in both: the pull costs no exit, which the exit counts show |
| hello | sync and batched, three boots, against the before numbers: `deliver`'s scan at every doorbell is the path |
| the clicker | `./run.sh compositor=0 input=apps/clicker.input frames=250 _build/apps/compositor.bin _build/apps/clicker.g.bin`, the transcript word for word and frame 200's hash against the C clicker on the same image |
| `apps/spawn` | the time from `SPAWN` to the spawned cell's first line, for the record |

## 11) Acceptance

1. **`apps/channel`** in one cell: a Channel of depth 1 with a RECV-only
   and a SEND-only endpoint from `CHANNEL_CREATE`; a send that completes
   at once and one that is pending, with its seq; the TAKEN event after
   the pull; `CAP_CLONE` with narrowed rights, and the WRITE refusal; a
   move leaving the sender's slot (the old handle `SYS_E_INVALID`, the
   received one mapped and read); the refusals (`SYS_E_RIGHTS` on a
   RECV-only endpoint, NOW with a full buffer and no taker, nine handles,
   a repeated handle, the endpoint sent through itself, a pull beyond the
   CQ); a send taken at once by a pull already made, result 0; several
   events from one `WAIT` in send order; closing by drop: the last SEND
   dropped, the queue drained, then the pull's `SYS_E_CLOSED` and the
   CLOSED event for the credit left; the last RECV dropped, the pending
   sender's CLOSED with the seq; a send and its `WAIT` in one doorbell,
   and three refused sends whose `WAIT` does not park (section 3, since
   2026-11-10), nor does it behind a refused send or a refused pull
   pushed ahead of an exit that is no doorbell, a load from the doorbell
   page, which serves no slot; the knock on the boot Channel when it has
   one, waking `apps/wait`.
2. **`apps/ping` and `apps/pong`** on the mailbox API: the pattern through
   a READ clone, 1,000 round trips standing, 1,000 with the send and the
   `WAIT` in one doorbell (since 2026-11-10) and 1,000 counted, each
   printed; `pong` reads `ping`'s last message after `ping` exited.
3. **`apps/readonly`** gets its READ-only handle from `CAP_CLONE`, writes
   through it, and the run ends with the fault record as today.
4. **`apps/spawn`** (C): entry 0 creates a Channel with a RECV-only
   endpoint for itself and a SEND-only one, spawns two cells of entry 1
   with a clone of the SEND end each, and prints the two identical lines
   they send back, in either order; then spawns an entry 2 that only
   waits, drops its Cell handle, and the console shows `sv` stopping it
   and the parent's line after. With `gateway=`, `EXITED` names
   `spawn.bin#2`.
5. **`apps/wait`** still reports its deadlock, alone and beside
   `apps/hello`.
6. **Everything else unchanged:** the compositor with its clients, the
   gateway with `garden`, `apps/kvsync` through `garden link`, the fault
   tests, the scripted frames' hashes, `apps/clicker.g`'s transcript and
   hashes against the C clicker's.
7. **The numbers** of section 10 in docs/measurements.md.
8. **`make`** green with `-Werror`, the lang tests and the store's
   model tests passing; `AGENTS.md` 4 lists `apps/spawn` and the changed
   `apps/channel`; lang.md 8's mailbox and exclusive-WRITE questions are
   closed and section 4's "ABI change for M1's successor" sentence points
   here; lang_plan.md's B2 has its "Done" paragraph.

## 12) Order of work

Each step builds and runs `apps/hello`, with the measurement before the
first.

1. **The numbers before.** Section 10, on main.
2. **`cell/sys.h`:** the ops, flags, kinds, error, the event and
   boot-info layouts, `SYS_MSG_CAPS`, `SYS_SENDS_PENDING_MAX`, the
   protocol comment. `sv` and the runtime compile against it with the
   old semantics where the new are not yet built, so that every step
   runs.
3. **`sv/cap.h`, `sv/cap.c`, `sv/cell.c`, `sv/main.c`, `sv/inspect.c`:**
   the counts and the close rule; the move and `CAP_CLONE`; depth,
   pending sends, TAKEN and NOW; `MSG_RECV`, credits and round robin;
   the image objects, `SPAWN`, the Cell object and its drop.
4. **`cell/hcall.c`, `cell/cell.h`, `cell/scene.c`, `cell/scene.h`** and
   every app for the signatures and `caps[0]`; the ring's tail into the
   frame message; `apps/compositor.c` on a READ ring.
5. **`lang/crt.c`, `lang/cmsg.c`, `apps/clicker.g`:** the layout, the
   clone in `sendraw`, the tail from the frame; the clicker against the
   C clicker.
6. **The apps:** `apps/ping`, `apps/pong`, `apps/channel`,
   `apps/readonly`, `apps/spawn`; `apps/kv`, `apps/board`, `apps/space`
   on `CAP_CLONE`; `apps/wait` checked.
7. **The docs:** docs/measurements.md "lang B2"; lang.md 2, 4 and 8;
   lang_plan.md B2's "Done"; docs/m4.md 3's ring paragraph pointing
   here; AGENTS.md 4.

Every shape this note supersedes goes in the same change: `MSG_SEND`'s
rights argument, the single `cap` of the event and the message,
`cell_holds_recv` as the taker rule, the ring sent with WRITE, the
self-send that narrowed a capability.

## 13) Decisions

Settled 2026-11-09 with Rasmus unless marked; each is a `Decision:`
comment at the place in the code.

1. **A Channel stays a pair of endpoints; each direction is a mailbox.**
   Every capability a cell holds today keeps its shape, and `endpoint T`
   stays two handles over one capability (section 1).
2. **Close by count, drain then CLOSED, no close op.** `sv` makes every
   capability, so the counts are exact, and a close op would be a second
   way to say what a drop says (section 2).
3. **A send completes at once when a taker takes it during the send or
   it enters the buffer; a pending send completes when its message
   enters the buffer**, the first depth positions of the queue, which for
   depth 0 is its take. Changed here from the brief's "when it is
   taken", which for depth d > 0 makes a sender wait d takes longer than
   Go's and A6b's in-cell channel: a program that sends d + 1 values and
   then waits for the receiver's reply deadlocks under the brief's rule
   and runs under Go's; and a rendezvous send with a receiver waiting
   completes with result 0 and no event, which is what NOW needs to ever
   succeed on a rendezvous (section 3).
4. **Taken means on the receiving cell's CQ**, not read by a coroutine in
   it: `sv` cannot see the cell's scheduler, and a rendezvous that waited
   for a coroutine would make a cell's progress depend on another cell's
   program (section 1).
5. **Standing by default, counted by opt-in, for good.** Every receive
   site that exists keeps working; a cell that pulls once has a scheduler
   that wants to say when, and switching back would make the event
   stream's meaning depend on history (section 4).
6. **Handles move; `CAP_CLONE` copies; WRITE is exclusive by
   construction.** One owner per handle is the language's rule, and the
   copy with narrowed rights was two rules in one op (section 5).
7. **The scene ring's tail goes into the frame message.** The alternative
   was a WRITE clone for Memory objects, which would make exclusive WRITE
   a convention again; the compositor reads the ring only at a present,
   which a frame message answers, so the client loses nothing (section 5).
8. **`SYS_MSG_CAPS` is 8**, in every event (section 5).
9. **`SPAWN` needs no System handle**, takes an entry index, and gives a
   Cell capability with WRITE alone, whose drop ends the cell. The heap is
   the image's, shared, as a second cell of the image gets it; what an
   entry may touch is the language's (section 6).
10. **A spawned cell's RAM is a copy of its image's Memory object**, kept
    per cell; no file is read twice (section 6).
11. **The cascade is a loop**: of endpoints to discard, of slots to drop;
    a stop is a flag and a kick, so no cell's end runs inside another's
    (section 8).
12. **TAKEN is 6 and CLOSED 7**, since K4 took 5 for REVISION after the
    brief was written (section 7).
13. **`SYS_SENDS_PENDING_MAX` is 128**, the language's coroutine table
    (section 3).
14. **A ROOM event is not in B2**; a full queue is a refusal, as today,
    until an app needs more (section 3).
15. **A stop makes a waiting cell runnable** before waking it, so that the
    deadlock rule counts a cell about to end as one that can act; found by
    the review of the code (sections 6 and 8).
16. **A spawn is refused up front for everything it makes**, since the
    makers die where they cannot make, which only the gateway could reach
    before `SPAWN`; a slot a cell left, a role cell's too, is reused, the
    role following the capability, not the slot (section 6).
17. **A pull on a closed, drained direction gets its CLOSED as an event**
    beside `SYS_E_CLOSED`, since the runtime's pull is pushed and its
    result unread (sections 2 and 4); a pushed pull's other refusals are a
    bug in the program, which the runtime turns into a fault: `sv` answers
    the `WAIT` of the same doorbell with `SYS_E_INVALID` instead of parking
    the cell, and the runtime checks its pushed pulls' results at the
    doorbell's return and asserts a `WAIT`'s result.
18. **A message may not carry a capability to the endpoint it lands at**
    (section 3), and **a receiver with no room for a message's capabilities
    ends as a cell, not as the run** (section 5); both from the review of
    the code, as was the exclusion rule of docs/kvr.md 2 counting a Space
    capability in transit as held, a mapping's memslot id given back at
    its unmap, so that a clone, map, drop loop never runs `sv` out of ids,
    a port that lives as long as a capability with RECV on its endpoint
    does, in a table or in transit, and unbinds with the last one's
    release, `sv` holding SEND and never RECV on the ends it keeps, so
    that a send toward one, a boot endpoint's far end or a port's end
    once unbound, is `SYS_E_CLOSED` instead of a message queued where
    nothing reads, a cell that takes its own message
    checked for room with the handles it sends still in its table, the
    window's IPA space as a cell's lifetime bound on what it
    maps, and a start counting the store's table entries it would create.
    The two-Channel cycle of section 3 is the limit left open: Rasmus
    decided on 2026-11-09 that it stays as stated, with a port's endpoint
    parked in it keeping the run from the deadlock report and the room
    check of a cell that takes its own message, so none of the three
    waits on a person.
19. **A send and its `WAIT` share a doorbell with no new op, and a `WAIT`
    whose doorbell's latest send was refused does not park** (section
    3), settled 2026-11-10 with Rasmus. (A call op in the style of
    seL4's, the callee run at once and the caller resumed by its reply,
    was prototyped and measured the same day and dropped: where it was
    faster than this, the gain came from which host thread ran the
    callee, which needs no op, and a call is a cell blocking on another
    cell, which docs/concurrency.md 1 rules out. A `WAIT` that parked
    after a refused send was the other choice: every caller would then
    need two doorbells whenever a send can be refused, which is always.)
