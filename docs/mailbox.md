# Mailbox Channels and CELL_FORK

Each direction of a Channel has a queue. SEND and RECV capabilities in
tables and messages determine when it closes. Unbuffered sends complete
when the receiver takes the message. [Explicit demand](#explicit-demand)
will replace today's automatic delivery. Messages can carry moved or
loaned capabilities. Spawn starts a child with a first grant and
returns a Cell handle.
[Ring ABI](../cell/sys.h) · [Moves and loans](#5-handle-rights-moves-and-loans) ·
[Start, spawn and ownership](#6-cell_fork-and-the-cell-object)

## 1) The model

An ordinary G `channel T` exposes one FIFO through a writer and a
reader. When placed in Bedrock it uses one direction of the pair
below. A `cap Mailbox` names a native endpoint before G chooses a
message type. It can carry both rights. Opening it gives local views
of that same capability with [different forwarding rules](lang.md#channels-across-cells).
Both use the same transport. The [one-way object study](cells_plan.md#one-object-per-fifo)
asks whether native callers still need the pair.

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
  capability each, and `std.mailbox.split T port` gives two handles over
  one capability. The compositor and the GPU's cell hold their end of
  each client's Channel as two, a clone with SEND and one with RECV,
  which init makes from the one end (cell/sys.h, `SYS_BOOT_CLIENT`): a
  message from the client names the RECV handle, and TAKEN and CLOSED
  for a send to it name the SEND handle (section 3). A message sent on F lands
  in E's queue, and E's queue is a mailbox, one queue with any number of
  holders on each side. A **direction** is one queue: F→E is the messages
  sent on F, queued at E, taken by the cells holding RECV on E.
- **Bedrock counts the holders.** Per endpoint object, the capabilities with
  SEND on it and the capabilities with RECV on it, across every cell,
  including capabilities in transit inside queued messages. Bedrock makes
  every capability (`CHANNEL_CREATE`, `CAP_CLONE`, its own boot messages)
  and sees every one go (`CAP_DROP`, a cell's end, a discarded message),
  so the counts are exact. The endpoints Bedrock keeps for itself, the far
  end of init's boot endpoint and a port's end, count Bedrock as one holder of SEND for the run and never
  of RECV: Bedrock
  sends on them, never drops them and reads no queue of its own, so
  nothing closes under a cell Bedrock talks to, and a cell's send toward one
  is `SYS_E_CLOSED`, as nothing could ever take it (a port's end while its
  port is bound excepted: the bytes go to the port, section 3).
- **The queue's slots are 16** (`SYS_CHANNEL_DEPTH`), each admitting a full
  message with its attachments. The **depth** is a number 0 to 16 set at `CHANNEL_CREATE`, the
  same for both directions, saying how many of the slots are the buffer
  Go's semantics name (section 3). A Channel Bedrock makes has depth 16: its
  sends complete at once or refuse.
- **A message is taken when it is on a receiving cell's completion
  queue.** Not when a coroutine in that cell reads it: a rendezvous across
  cells completes when the cell has the bytes (decision 4). A completed
  send says no more than that the message was accepted: the buffer has it
  or a holder of RECV does, and that holder may be passing it on. Only an
  answer says the program a message was meant for has it.
  [Channels between machines](concurrency.md#61-channels-between-machines)

### Pooled records and progress

Bedrock reserves address space once for a bitmap, message headers and
4,000-byte payloads. The bound is 16 records per possible object index.
Each endpoint holds 16 indices in space other object kinds use for their
own fields. All queues draw from the same pool under the Bedrock lock.
The submission ring, completion pages and local G channels are unchanged.

**Admission.** A direction needs storage if one initial handle can send
and the opposite one can receive. Delegation can only narrow rights.
Bedrock also names the directions its devices queue into. Creation checks
the creator's share and its ancestors for the two entries and 16 records
per usable direction. The machine promises the additional pages covering
the pool's combined reservations. Bedrock's own boot and device Channels
draw on machine room without a cell charge. A pair keeps its reservation
until both endpoints are freed.

**Why reserve the pending tail?** A sender can leave 16 pending values in
a rendezvous mailbox and exit. Its replacement can fill a second mailbox
while nobody has read the first. A quota of 128 records per live sender
would need to withhold slots from the replacement or find new backing
after acceptance. Even a single sender needs 16 buffered records to fill
two depth-eight Channels before reading either. Reserving all legal
positions keeps both guarantees, at the cost of the same reservation for
depth zero and depth 16. The existing per-cell limit of 128 pending
operations still applies across all handles, including deferred device
writes and room notifications.

```mermaid
flowchart LR
    A["Depth 8, eight buffered"] -->|ninth send, 16 bytes| B["Record 42, sender uses one pending slot"]
    B -->|reader takes oldest| C["Record 42 enters buffer, post TAKEN"]
    C -->|reader takes record 42| D["Copy bytes and grants to CQ"]
    B -->|last RECV drops| E["Post CLOSED and release grants"]
    D --> F["Free index 42"]
    E --> F
```

**Occupation.** The lowest free index must be inside the reservation.
A queue with a vacant position means fewer occupied records than promised
positions. Even a tentative NOW offer fits. Bedrock copies bytes and
attachment descriptors before offering, including up to 16 payload bytes
in the header. A refused offer frees its tail index and leaves the handles
in place. An accepted record stays put through promotion into the buffer.
Only the completion obligation changes. Space charges and loan claims
follow section 5. A departed sender receives no notification. Before an
index can be reused, a completion also retires any pointer for a
conditional pull in the sender's interrupted doorbell.

**Reclamation.** A pop or discard clears a bit. Pages stay warm for reuse.
If a pair goes away, a different FIFO may still name a record above the
smaller reserved range. Those bytes are already backed and cannot grow.
On memory pressure Bedrock discards whole free pages beyond the reservation
and counts the missing pages inside it through Linux pagemap. The pool
never moves a live record. No take, close or return needs another
reservation and there is no shared-space wait to wake.

[Storage inventory, sizing experiments and measurements](measurements/pooled-io.md)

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
  last SEND drop offers the messages queued at E in the same receiver
  rotation as a send. Any message that nobody can take stays queued.
  Once the queue drains, every cell with credits outstanding on E gets one
  `SYS_EVENT_CLOSED` and its credits are cleared. The event names the
  handle of its last pull and carries an eight-byte zero. A new pull
  (`MSG_RECV`, section 4) on E returns `SYS_E_CLOSED` and produces the
  same event, so a pull pushed with a `WAIT` ends the `WAIT` even when
  nobody reads the result. A standing cell's `WAIT` continues until
  another event arrives. This is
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
  Bedrock asserts a count is nonzero before every decrement.
- **What this means for the cells that run.** Two cells on the boot
  Channel: when one exits, the other's sends return `SYS_E_CLOSED`, and
  its queued messages still arrive; `tests/pong` reads `tests/ping`'s last
  message after `ping` has exited. A client of the compositor that exits
  closes the compositor's end of its Channel: the compositor hears GONE
  and a late frame message to it is refused with `SYS_E_CLOSED`.
  `tests/wait` requests one knock on the boot Channel. When its peer
  `tests/hello` exits without sending one, it consumes CLOSED and waits
  again without requesting another event. Bedrock reports the deadlock.

## 3) Sending: depth, pending sends, TAKEN

```mermaid
sequenceDiagram
  participant A as cell A (SEND on F)
  participant S as Bedrock, under the lock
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
  slot may set either or both of `SYS_MSG_NOW` and `SYS_MSG_ROOM`.
  Ordinary blocking sends set `SYS_MSG_ROOM | SYS_MSG_OFFER` to allow
  [withdrawal](#withdrawing-an-ordinary-pending-send). The payload is copied at once.
- **A send completes at once or is pending.** The message is queued at E
  and Bedrock offers it to E's takers (section 4) before the op returns. It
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
- **The 16 slots are the limit of the queue.** With all 16 used a send
  without `SYS_MSG_ROOM` is refused with `SYS_E_FULL`. Nothing
  of the sender's is kept, no message, no capability, no place in the
  queue.
- **`SYS_MSG_ROOM`** asks for a wake on refusal for lack of room.
  `SYS_E_AGAIN` means a retry is owed. Normally the handle waits for
  one `SYS_EVENT_ROOM` (endpoint = the handle, size 8, payload 0).
  The check and registration share the lock. An ordinary send needs
  a free queue slot. With `SYS_MSG_NOW` it needs space within the
  buffer depth or, at depth zero, an empty queue and a taker with
  CQ space. The delivery walk sees that taker when it gets credit,
  acquires RECV or releases CQ space and rings. Credit used up by
  an older message gives no such wake.
  All waiters share one list. A take from a full queue, space opening
  in the buffer, a ready taker on an empty rendezvous or a close wakes
  the list in order. A wake asks the sender to retry. A free queue slot
  can wake a NOW sender too early, another sender can win first, and
  retry after close gives `SYS_E_CLOSED`. Requests on one handle share
  a wait. It can start another while an earlier note awaits CQ space.
  To the `WAIT` that shares its doorbell `SYS_E_AGAIN` is a refusal like
  any other, and that `WAIT` does not park ("A send and the `WAIT`"
  below). The wait is the handle's: it goes with the handle when that
  leaves the table, by a drop, a move, a loan or the cell's end, and no
  event comes for it. An event already owed when the handle leaves, one
  that waits for a place on the CQ, still comes and names no handle (0),
  as a TAKEN does ("Who is told" below). No op takes a wait back: it
  stays until a wake or the handle leaves, whatever became of the sender.
  A wait is one of the cell's pending sends until its event
  is on the CQ. A request on a handle already waiting still returns
  `SYS_E_AGAIN`. Per-handle ROOM, TAKEN and CLOSED notes are posted in the order
  they arose. A byte-stream port uses the same list at its end of the
  Channel. It accepts a whole nonempty message into its byte ring or
  none. Any drain, even a partial write, wakes the list since a smaller
  send may now fit. A device close or loss of the last cell-side RECV
  also wakes it. Clipboard and network device refusals stay `SYS_E_FULL`.
  The language's `send` asks and parks its coroutine until the send
  completes (lang.md 4).
- **At the pending limit.** An ordinary send needing a new wait returns
  `SYS_E_FULL`. With NOW and ROOM the result is `SYS_E_AGAIN`. Instead
  of adding a waiter to that queue, Bedrock remembers one request for
  the cell. After posting the queued notes, if a pending slot is free,
  it posts a single ROOM with endpoint 0 and clears the request. A
  completion on another Channel or a waiting handle leaving the table
  can free the slot. No slot is reserved. G retries all blocking choices
  waiting for ROOM on a zero endpoint. A late note for a retired handle
  can cause the same harmless retry.

```mermaid
sequenceDiagram
  participant A as cell A (SEND on F)
  participant S as Bedrock, under the lock
  participant B as cell B (RECV on E, counted)
  Note over S: E's queue holds 16 messages
  A->>S: MSG_SEND on F with SYS_MSG_ROOM
  S-->>A: SYS_E_AGAIN#59; A's handle waits at E's queue, one of A's pending sends
  A->>S: WAIT
  B->>S: MSG_RECV on E, 1 credit
  S->>B: the oldest message into B's CQ
  S->>A: SYS_EVENT_ROOM, endpoint = A's handle on F#59; WAIT completes
  A->>S: MSG_SEND on F with SYS_MSG_ROOM, the same message
  S-->>A: result 0 or a seq: queued, or SYS_E_AGAIN where another sender had the slot first
```
- **`SYS_MSG_NOW`** makes a send succeed only if it completes at once.
  On refusal the sender keeps its handles and nothing queues. A
  `select` adds ROOM even with `default` so `SYS_E_AGAIN` means the
  send would block and a terminal refusal can finish with false.
  The coroutine keeps the offers and retries the whole choice when
  woken. If another case has already won, there is no offer to retry.

```mermaid
sequenceDiagram
  participant A as AP
  participant S as Bedrock
  participant B as Source
  A->>S: Fragment 17, NOW + ROOM
  S-->>A: AGAIN, all 16 slots full
  B->>S: Pull one fragment
  S->>B: Fragment 1
  S-->>A: ROOM
  A->>A: Retry from the first case, until deadline
  alt deadline reached
    A->>A: Drop fragment 17
  else still in time
    A->>S: Fragment 17, NOW + ROOM
    S-->>A: Accepted or refused again
  end
```

- **A send and the `WAIT` for its answer share a doorbell.** A cell that
  sends and then waits rings twice, for its `MSG_SEND` and for its
  `WAIT`. Pushed as two slots and rung once (`cell_msg_send_wait`,
  section 9) they are one exit, with no new op: Bedrock serves the slots in
  order under its lock, so the message is sent before the cell waits.
  Two cells that answer each other this way make a round trip in two
  exits, the fewest there are, since every transfer between cells leaves
  through Bedrock. One answer of `WAIT` makes it safe: a `WAIT` whose
  doorbell's latest `MSG_SEND` before it was refused, with the CQ empty,
  completes at once with 0 instead of parking, since the cell sent
  nothing and would wait for an answer nobody owes it; the refusal is
  the send's result, which the runtime returns. The latest, so that a
  refused send pushed ahead of the pair does not keep a pair whose own
  send was taken from waiting. A pending send is not a refusal: its
  `WAIT` waits, for the TAKEN or for whatever comes first. The runtime's
  `cell_wait` returns that 0 to a program that pushed the send itself.
  A doorbell's slots are those pending at the store to it: Bedrock drains
  the ring then and when a `WAIT` that parked resumes, never when a cell
  leaves for another reason, a first store to a space window among them,
  so a send or a pull pushed long before its `WAIT` is still the
  `WAIT`'s. A pull pushed before the two (`cell_msg_recv`, section 4)
  goes out with them. A pull pushed between the two with
  `SYS_RECV_IF_SENT` lets an immediately completed send ask for its
  reply in the same exit. Section 4 describes the handling of a pending
  send. What it saves is in
  docs/measurements/send-wait-one-doorbell.md and hand-off.md: the exits
  of a round trip halve, and Bedrock hands the thread of a cell that ends a
  doorbell so to the one cell the doorbell woke (docs/m3.md 2, the
  hand-off), which takes the two wakes off the path and leaves the round
  trip its two exits. No cell can tell: the cell waits as the diagram
  says, whichever thread runs the other.

```mermaid
sequenceDiagram
  participant A as cell A
  participant S as Bedrock, under the lock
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

- **A pending send is bounded.** A cell has `SYS_SENDS_PENDING_MAX`
  slots. A pending send holds one until withdrawal or until its TAKEN
  or CLOSED reaches the CQ. Count each active per-handle wait and each unposted per-handle
  ROOM separately. For example, two deferred ROOM notes and a new wait
  on the same handle occupy three slots. The cell-wide retry costs no
  slot. At the limit, an ordinary send needing a slot returns `SYS_E_FULL`.
  The limit of 128 matches the language's coroutine table. A pending
  `sendraw` counts even after the call returns. A handle's wait for
  room can keep its slot after the waiting coroutine is canceled. One blocking `select` can ask on several handles.
  A losing case's wait can outlive the choice, but has no value or
  handles to send.
- **Who is told.** TAKEN and CLOSED for a sender name the sender's handle
  and the message's seq, so a runtime that parks a coroutine on a pending
  send finds it by the seq. The handle is the one the send named while it
  is in the sender's table; once it has left, by a drop, a move or the
  cell's end, the event names 0 (`bedrock/mailbox.c`, `sends_forget`), since a
  later capability of the table may have its value after the table has
  gone round its generations (cell/sys.h, `SYS_HANDLE`), and the seq alone
  says which send it was. An event already on the CQ when the handle
  leaves keeps the handle it was written with, as a message's and a
  REVISION's do. Bedrock records the sender's slot and its
  incarnation (section 6) in the message; a sender that has ended, or
  whose slot runs another cell by then, is told nothing. A message Bedrock
  itself queues, a boot message, has no sender and never pends.
- **Attachment handles must be distinct.** Attaching the handle used to
  send, or any handle to the peer endpoint where the message lands,
  returns `SYS_E_INVALID`. A separate transferable handle to the sending
  endpoint may travel in the message. A direction's last RECV parked in its
  own queue could never be taken, so the direction would never close. The rule does not
  reach a cycle through two Channels, each direction's last RECV sitting
  in the other's queue: nobody can take either message, the counts stay
  at one for the capabilities in transit, and neither direction closes;
  sends into them complete until the queues are full and then refuse
  `SYS_E_FULL`, never `SYS_E_CLOSED`, and one that asked for room waits
  for an event that never comes; with a depth below 16 a send past
  the buffer is pending for good, never TAKEN nor CLOSED, until
  `SYS_SENDS_PENDING_MAX` refuses more; and every capability queued
  behind the cycle, a Cell's or a Space's, is held, and so are the two
  Channels, charged as they were when they were made (docs/m6.md decision
  5). Until a cell ends: there Bedrock marks the endpoints that a RECV in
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
  is `SYS_E_CLOSED`, as toward any end Bedrock keeps (section 1), since
  nothing could take it.

## 4) Receiving

### Explicit demand

**Decided, pending implementation.** Apply the
[Channel ownership rule](concurrency.md#receiving-on-a-channel) to every
Mailbox, including nested grants and boot endpoints. Keep the existing
`MSG_RECV` operations. A credit is permission to deliver one message.

| Action | Effect on delivery |
| --- | --- |
| Install a RECV handle | No new credit. Preserve pulls on other handles. |
| Pull one or a bounded batch | Post at most that many messages as CQ space allows. Each post uses one credit. |
| Poll with `SYS_RECV_NOW` | Take available messages after earlier pulls. Leave no new credit. |
| Cancel, move or drop | Retire unused demand belonging to that reader. Never pass it to a replacement handle. |
| Last sender leaves | Drain in order on demand. Complete outstanding pulls with one CLOSED per receiving cell when drained. |
| Last receiver leaves | Discard remaining messages and release their attachments under the existing close rule. |

Keep one taker per cell and endpoint. Aliases share the credit bound
and coordinate which handle owns a pull. A second handle must neither
redirect an outstanding delivery nor cancel it by arriving or leaving.
Keep receiver identity and the sole device reader check as a query
without changing demand. Preserve round robin among eligible cells,
room notifications and the ordering of a send completion before its
conditional reply pull.

Buffering still completes a send up to the declared depth. A rendezvous
completes when a request takes the message into the receiving cell's CQ.
An idle reader supplies no extra capacity. A child still gets its entry
argument directly. Receiving that argument requests nothing on the
handles inside it. Device events and completion notices keep their own
delivery rules.

### Current ABI

Until the [transition](cells_plan.md#explicit-receive-demand) lands,
the following rules describe the two modes implemented by Bedrock.

- **Standing.** Every cell holding RECV on an endpoint starts standing on
  it: messages flow to its CQ as the CQ has room, oldest first. The
  order of one endpoint's messages is promised. Across the endpoints a
  cell holds they come in the order Bedrock served their sends, which a
  program must not rely on: two Channels may take two paths.
  [Channels between machines](concurrency.md#61-channels-between-machines)
- **Counted.** `MSG_RECV` 25: a = the endpoint handle (RECV), b = credits
  to add, 1 to `SYS_CQ_ENTRIES`, c to f = 0; the flags are mutually exclusive.
  `SYS_RECV_COUNTED` with b = 0 makes the cell counted. It preserves
  outstanding credits and the handle their events name. The result shifted
  right one bit identifies the cell's receiver for as long as it holds a
  RECV slot for that endpoint. The number can be reused after the last
  slot leaves. Bit zero certifies the sole, nondelegable reader of a bound
  device port and no credit exists. The receive count includes grants in
  transit and dormant lenders. Bedrock creates the port’s cell-side
  grant once, and this handle cannot be cloned or passed on, so its holder
  can reserve future arrivals on the port. When a handle that issued
  `SYS_RECV_COUNTED` leaves the table, unused credits naming that handle
  expire. Another slot can then read the next message at its own pace.
  `SYS_RECV_CANCEL` with b = 0 clears the cell's credits on that endpoint
  and returns 0. With b in 1 to `SYS_CQ_ENTRIES` it retires up to b unused
  credits naming this handle and returns the actual number removed.
  Events already posted and another handle's pulls are unaffected.
  `SYS_RECV_NOW` polls for up to b queued messages (1 to `SYS_CQ_ENTRIES`).
  Outstanding credits receive first on their existing handle. The result
  counts the further MESSAGE events delivered on the polling handle. With
  none, it returns `SYS_E_CLOSED` if drained and closed, `SYS_E_BUSY`
  if another handle still owns credit, and 0 otherwise. CQ space bounds
  each poll. It leaves no credit and posts no CLOSED of its own.
  `SYS_RECV_IF_SENT`, with b = 1, ties the pull to the latest `MSG_SEND`
  before it in the same doorbell that no such `MSG_RECV` followed yet:
  a pending `SYS_MSG_OFFER` skips the pull even if the offer completes
  before that slot runs. For other sends, the pull is made now when
  that send completed at once (or has
  completed since), and is left on its message when it is pending, made
  as its TAKEN or CLOSED is owed, so that the event is on the CQ ahead of
  any message the pull lets in, unless the handle has left the cell (a
  later capability that took its value is pulled on only if it is to the
  same endpoint) or
  its credits are at the bound by then; behind a refused send, or none,
  the op does nothing. A `WAIT` between the two that parks does not part
  them: the drain that resumes is the same doorbell's. The slot is
  checked as any `MSG_RECV`'s first,
  its handle, rights and credits with this one within the bound. Its
  result is 0 when the pull is not made now, and else any `MSG_RECV`'s
  (0 again when a message that waited used the credit, so the result
  does not tell whether the pull was made: it is made behind a send
  whose result is 0, and by the time a pending post's TAKEN or CLOSED
  is on the CQ), and
  standing or counted the cell stays as it was until the pull is made
  (combining flags is `SYS_E_INVALID`).
  The first `MSG_RECV` a cell makes on an endpoint turns it from standing
  to counted on that endpoint, for good: until it holds no capability on
  the endpoint, after which a capability it gets again starts it standing
  again. Each ordinary counted delivery consumes one credit. A pull that
  adds credits returns the credits
  outstanding once the op has delivered what they let in, or `SYS_E_CLOSED` when the direction is
  closed for receivers and the queue is empty (the credits asked for
  become one CLOSED event instead, section 2), or
  `SYS_E_INVALID` when the outstanding credits would exceed
  `SYS_CQ_ENTRIES`: a cell cannot hold more events than its CQ, so a
  credit is a byte and the bound is the CQ's.
- **A pull costs no exit.** A `MSG_RECV` pushed with `hcall_push` and
  flushed by the next `cell_wait` is one doorbell with the `WAIT`: Bedrock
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
  as delivery fills a CQ. Each message taken advances its endpoint's
  cursor, including a take on a pull or after freeing CQ entries. If two
  takers release several entries without ringing, a subsequent send
  rotates between them for each queued message.
- **A record for a cell and an endpoint**, `struct receiver` in
  `bedrock/cap.h`: how many of the cell's slots hold RECV on the endpoint,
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
  place of a new one, by a walk of that list. For each offered message,
  start just after the cursor and wrap once. Each candidate takes its
  higher-priority events and older eligible messages first. When it takes
  the offered message, the next message starts a new turn. A complete
  pass without a take leaves the message queued. A delivery may add a
  receiver, so the walk looks up the next record by cell index after
  each delivery.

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
  FRAME, SPACES, REVISION, the READY and ENDED of section 6, INPUT), then its
  TAKEN and CLOSED events in the order they arose, then messages, oldest
  first. A reply from a receiver therefore never comes before the TAKEN
  for the send it answers. The unread entries are the cell's: it may
  release one behind the oldest by moving those before it one entry
  toward the newest, which keeps their order (cell/sys.h, "Protocol";
  the language's spawn does, lang/crtbedrock.c).

## 5) Handle rights, moves and loans

`DUPLICATE` authorizes `CAP_CLONE`. The caller chooses a subset of its
rights including at least one object access right. A clone starts without
mappings. On a Space, READ may be attenuated to SNAPSHOT as the sole
access right, with either held delegation right. Writable Memory can yield a READ clone. Memory, Space, Cell,
Display and Instance keep exclusive WRITE on duplication. A [virtual
clipboard](clipboard.md) permits writable clones. Channel handles use SEND
and RECV for access. Either delegation right can be withheld
from a clone. Separate boot grants to the same store still follow the
single-writer convention in [M2](m2.md).

`TRANSFER` authorizes each attachment of `MSG_SEND` or `CELL_FORK`. A
`sys_attachment` names the handle, a delivered-rights mask (or
`SYS_RIGHT_SAME`), and MOVE or LEND. Bedrock checks every
attachment before accepting any of them. An invalid handle, repeated
handle, invalid disposition or excess rights refuse the entire operation.
Accepted moves retire the sender's slot. The receiver gets a new handle
with the requested rights, including any further delegation the sender
authorized. Memory, live Space and Display require READ on transfer.
A snapshot-only Space can transfer SNAPSHOT and held delegation rights.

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
only `CAP_DROP` to abandon the return claim. Bedrock identifies
the claim by lender incarnation, slot and generation. On return it removes
the borrower's mappings, cancels any pending Display presentation, enables
the original handle, and posts one `SYS_EVENT_RETURNED` with that handle in
`endpoint`. The lender maps the object again if it needs an address.
An abandoned claim generates no event. Each cell has room for
`SYS_LOANS_MAX` (32) active loans and outstanding return notices together.
Bedrock keeps the slot reserved until room on the completion queue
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

A Space capability is one object's entry of its holder's share of memory
(cell/sys.h, `SYS_MEMORY_SIZE_MAX`), the sender's while a message carries
it. A clone of
one, and an attachment that is lent or that Bedrock gave the sender at no
charge, its heap's or its store's, are `SYS_E_FULL` past the share; a moved
one takes its charge along. A receiving cell whose share has no room takes
the message with `SYS_E_FULL` in that capability's place in `caps`, and
the capability is released as a drop would release it, so that neither
the sender's share pays for it nor the receiver ends.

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
  holds, in the sender's order; `struct message` in Bedrock carries the
  capabilities the same way, as object and rights each, plus the sender's
  slot, incarnation and handle for TAKEN. The capabilities Bedrock itself
  puts in messages to init (DISPLAY, INPUT, INSTANCE, AGENT, PEER, GPU_RING,
  GPU, WORDS, BINARY) use the array, one each.
- **`SYS_MSG_CAPS` is 8.** A message of the language carries a few
  handles, a request with its reply channel and a Memory object; eight
  keep the event's header at 96 bytes and the payload at 4,000. The
  array is in every event, so a larger number costs every message.

## 6) `CELL_FORK` and the Cell object

```mermaid
sequenceDiagram
  participant P as parent cell
  participant S as Bedrock
  participant K as the new cell
  participant I as init
  P->>S: CELL_FORK entry 1, a payload, two handles
  S->>S: a word, or none#59; a name no live named cell holds, or SYS_E_BUSY#59; a free slot or SYS_E_FULL#59; the handles validated#59; RAM from the binary object#59; entry 1 in the boot info, boot_cap 0#59; the admitted program heap, and its default store or the named table
  S->>K: event 0: SYS_EVENT_MESSAGE, endpoint 0, the payload, the two handles in K's table
  S-->>P: a Cell capability, WRITE
  Note over K: its start: cell_init, in the language the globals' initializers and the first message checked too
  K->>S: CELL_READY, a doorbell of its own
  S-->>P: SYS_EVENT_READY on the Cell handle
  Note over K: runs its entry, boot->entry = 1
  alt K ends: EXIT, a fault, or Bedrock ends it
    S-->>P: SYS_EVENT_ENDED on the Cell handle: its code, and whether it had started
    S->>I: EXITED, the cell's name "parent#1"
  else P drops the Cell capability (or P ends, or the message holding it is discarded)
    S->>K: stopped, as CELL_STOP: SYS_EXIT_STOPPED
    S->>I: EXITED, the cell's name "parent#1"
  end
```

- **`CELL_FORK`** 27: a = the entry index, b = the payload's IPA, c = its
  size, d = the IPA of `sys_attachment[e]` or 0, e = their count, as
  `MSG_SEND`'s message; f = 0, or the IPA of the cell's word,
  `SYS_SPAWN_WORD_MAX` 64 bytes that hold it and its NUL, in RAM's first
  GiB below `SYS_BOOT_END` as an op's buffer is, which
  Bedrock copies whole: 1 to 63 ASCII letters, digits, `-` and `_`. Any
  cell may call it: no Instance handle,
  since a cell starting a cell of its own binary is the language's
  `spawn cell`, not the agent's `START`. Result = a handle to a new Cell object
  with WRITE, or `SYS_E_FULL` with no free slot or object, or when the
  host cannot start its task or supply its thread or RAM, the handles then
  still in the caller's table (docs/m6.md 5), `SYS_E_BUSY`
  when the replicator writes the selected heap or store (docs/kvr.md 2,
  as `CELL_SPAWN` refuses), `SYS_E_INVALID`
  or `SYS_E_BOUNDS` as `MSG_SEND` refuses and for a word not there,
  and `SYS_E_INVALID` when the spawned name would not fit
  `SYS_BOOT_PATH_MAX`, for a word that is none, and for a word from a
  cell spawned without one; and `SYS_E_BUSY` for a name a cell spawned
  with a word that runs or waits holds, the walk of the slots a start
  makes already, the table's id compared at each named one. A name is
  its table. The id hashes the word and the spawner's 16-byte key under
  the spawned-table salt. A direct starter supplies the key in
  `spawn_root`. A named spawner uses its table id. Printed paths may
  coincide across chains. The table belongs to the spawner's store.
  Creating one requires a born owner. A hit must have the same owner,
  with the original-chain exception for pre-owner named tables.
  Both spawn ops require distinct resolved heap and store objects. A named
  one-writer child also requires the table to have no WRITE holder other
  than a replicator watch. A directly started cell or a queued grant can
  hold that WRITE. [Space ownership](store.md#object-0-the-records)
  A cell holds its
  name until it ends: `cell_finish` marks it done before it drops its
  capabilities, so a Channel it held closes after its name is free,
  which is how a spawner learns that it may spawn the name again.
- **`CELL_SPAWN`** 35 selects main in a separately built G binary.
  A child sets `slot` to `SYS_CELL_ANY` and leaves the root-only fields
  of [`struct sys_cell_spawn`](../cell/sys.h) and slot words `c` through
  `f` zero. An Instance handle with WRITE in `instance` selects the
  [root form](m6.md#5-cells-at-run-time), which can specify a runtime.
  The child's `key` holds the two 32-byte digests for code and argument type.
  `names` and `names_count` give the address and count of fixed-width namespace names.
  Both kinds of start can supply one Channel value. A nonzero `payload`
  IPA distinguishes a present empty value from no argument. `bytes` is
  at most 4,000. `caps` addresses `ncaps` attachments, at most eight,
  checked as for `MSG_SEND` with moves only. Independent roots have a
  separate share and cannot take Space attachments. A native root's
  `boot` replaces the payload. A distinct `sync` endpoint may accompany either.
  `name` holds the child's word
  under its caller's name, or is empty for the program's own word or
  none. Flags are zero. Under the lock Bedrock resolves the
  code hash to a trusted binary, checks the
  expected argument type against its trailer, matches the
  supplied names against main's reads and writes, and checks the spawner's
  snapshot and transfer rights. An accepted child runs at entry zero,
  with its argument in the first completion event, endpoint zero. The
  low four bits of `entry_kinds` describe the first attachment, then
  four bits per following attachment. A Channel reports writer, reader
  or duplex. Other attachments report their object kind. Bedrock derives
  these from the transferred rights and objects. It checks the direction
  of a single-end program before admission. A raw Mailbox accepts either
  or both directions, retaining only the rights transferred. The receiver checks the
  record and the kinds of its active fields before importing any handle.
  A refusal leaves the caller's handles intact. A receiver failure
  releases the admitted handles with the cell.
  Its heap key covers the parent chain, word and program
  hash. A named table uses the existing parent-chain and word rule.
  Its Cell object, startup notification and resource share follow the
  function-spawn path, and Bedrock writes the child's slot and incarnation
  to `index` and `incarnation`. [Program lookup](source.md#11-apps-what-a-person-or-an-agent-can-pick)
- **A pristine copy of the binary.** Every cell's binary lives in a Memory
  object of Bedrock's, kept in `struct cell` with its size: `cell_create`
  loads the file into one at boot, and a root's `CELL_SPAWN` has one
  already (its caller's). A function-spawned cell shares its parent's binary object,
  through `bedrock_cell_spawn` and `cell_prepare`: a free slot, its RAM
  cleared, and the binary in it. While the object has no writer, its
  `.text` and `.rodata` are the object's own pages, mapped read and
  execute only into every cell that runs it, and only the rest is copied
  (cell/sys.h, `SYS_BINARY_SHARED`); else the binary is copied whole. Descendants get
  the admitted program heap and, for an unnamed worker, the admitted
  default store, including their rights. These identities survive moving
  a handle and expire when the space is retired. A named child gets its
  table as its store. After a bare fork, descendants use the originals.
  The spawned cell is
  not a client of the compositor. What a spawned entry may touch in the
  shared heap is the language's business (a program of the language
  touches none of it), as it is for two cells of one binary.
- **The boot info** has `uint64_t entry` after `sync`: 0 for a
  booted or loaded cell, the index `CELL_FORK` was given for a spawned one,
  which `cell_main` reads to choose what to run; `boot_cap` is 0 for a
  function-spawned cell, and its `flags` its spawner's `SYS_CELL_DISCARD`, which
  Bedrock keeps in the spawner's slot (`struct cell`, `discard`), since the
  boot info is the cell's to write. Its first message is event 0 of its CQ before it runs, a
  `SYS_EVENT_MESSAGE` with endpoint 0, the payload and the capabilities,
  which `cell_init`'s check of `cq_head` allows (a peer could always send
  before a cell's first instruction).
- **The Cell object**, `SYS_OBJ_CELL` 7, records the slot and its
  **incarnation**, a counter Bedrock bumps every time a cell starts in the
  slot, so that a drop after the slot was reused is a no-op. Every cell
  made at run time has one: its spawner holds a spawned cell's, init a
  root's (docs/m6.md 5). The
  Instance's holder names a cell by it too: the inspector's record says
  it, and `CELL_STOP` and `CELL_PAUSE` by index take it and refuse a cell
  of another (cell/sys.h). Its
  capability has WRITE and TRANSFER. Its owner can move or lend it. The
  last release of ownership ends the cell.
- **Dropping it ends the cell.** `CAP_DROP` of the capability, the end of
  the cell holding it, or the discard of a message carrying it ends the
  spawned cell as `CELL_STOP` does: Bedrock marks it stopping and kicks its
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
  cells ends without recursion. The gateway can `STOP` a spawned cell like
  any other. Once it ends, its Cell retains the result. Dropping the
  handle discards any untaken result.
- **The holder hears the start and the end.** The cell's runtime rings
  `CELL_READY` 28 alone once its start is done: a C program's just before
  `cell_main` (cell/start.S), one in the language just before its entry,
  after its persistent roots and its globals' initializers (lang/emit.c,
  `cell_starts_itself`). The cell whose table then holds the Cell capability
  gets `SYS_EVENT_READY` 8 on it. When the cell ends, by `EXIT`, a fault
  or a stop, the holder gets `SYS_EVENT_ENDED` 9 with a `struct
  sys_ended`: the code, and `SYS_ENDED_READY` when it had rung
  `CELL_READY`. Without that flag the cell ended in its start, which is how a
  spawner learns that a cell it was given never ran its program. One
  event waits per Cell object at most. An `ENDED` folds a `READY` that
  has yet to reach the holder's CQ. The object keeps the event and its holder's
  slot: a capability in transit takes a waiting event to the table it
  enters, and a dropped one hears nothing, its drop having ended the cell
  or found it ended. The events are delivered as the cell's own are,
  when its CQ has room, so they need no table of their own: the holder
  counts the Cell objects in its table with one waiting, and the delivery
  finds them there. Init hears the same of every cell in its `EXITED`,
  whose `SYS_BOOT_EXITED_START` says the cell never rang `CELL_READY`
  (docs/m6.md 5).
- **Publication.** [Cell completion](concurrency.md#cell-completion-and-observation)
  becomes observable after Bedrock reaps the task, releases its Space
  windows and closes its capabilities. Until then `CELL_TAKE` returns
  `SYS_E_AGAIN`, including while the lock is released to reap the task.
  Bedrock records the code on the Cell before it can publish `ENDED` to
  a queue readable on another core. The owner can immediately retry a
  named spawn. A WRITE grant in another table or a queued message can
  still exclude a new writer.
- **Taking the result.** `CELL_TAKE` on the Cell with WRITE takes its
  code once, encoded as `code - SYS_EXIT_FAULTED` to keep errors distinct.
  It returns `SYS_E_CLOSED` after that. While the child runs it returns
  `SYS_E_AGAIN`. The existing `ENDED` wakes the waiter. Posting or reading
  an event never takes the result. An event already posted stays in its
  queue when the handle moves. The result stays on the object. This lets
  [G](lang.md#cells) discard a notice when nobody waits, including a
  folded startup notice, without another queue.

  A supervisor that needs the startup phase must keep the handle until
  it reads `ENDED` or arrange to hand off the phase too. A fault before
  and a fault after `CELL_READY` both yield code −2. If the CQ was full
  and `ENDED` is still pending at transfer, the new holder gets the flag.
  If it was posted, only the old queue has that notice, even when the
  handle moves before anyone reads it. The [ring test](../bedrock/test/ring_test.c)
  exercises both orders after a new occupant takes the worker's slot.

  ```mermaid
  sequenceDiagram
    participant C as Worker
    participant B as Bedrock Cell object
    participant P as Parent
    participant S as Supervisor
    C->>B: exit 7
    P->>B: CELL_TAKE during reap
    B-->>P: SYS_E_AGAIN
    B->>B: Release windows and grants, then retain 7
    B-->>P: ENDED on old handle
    P->>S: Move Cell
    S->>B: CELL_TAKE on new handle
    B-->>S: 9 decodes to Some 7
    S->>B: CELL_TAKE again
    B-->>S: SYS_E_CLOSED gives None
  ```

- **The name** of a spawned cell, in Bedrock's lines, in `EXITED` and in the
  inspector, is its parent's name, `.` and the word for a spawn with
  one, e.g. `/garden/_build/tests/spawn_count.g.bin.fred`. An unnamed
  child appends `#` and its entry index. The store of an unnamed worker
  has READ alone when the binary declares one writer (docs/kv.md 5). A word holds no `.`,
  `/`, `#` or NUL, so a cell names a table only below its own name, and
  only a named cell gives a word, so that no name of a table holds an
  entry index, which a recompile may renumber.
- **The limit.** Live cells are bounded by the machine's memory, which
  Bedrock asks at each start, and by `cells=<n>` (docs/m6.md 5, "How
  many cells"), their indices by `SYS_CELL_INDEX_LIMIT`, and the
  cells that a started cell and those spawned under it are at once by
  their one share of memory, of which a live cell is a megabyte and its
  Cell object an entry (cell/sys.h, `SYS_MEMORY_SIZE_MAX`): the megabyte
  comes back when the cell ends and the entry when its capability is
  dropped (docs/m6.md decision 5), so a program that spawns a worker per
  request and drops each handle spawns without end (tests/churn spawns
  300). Everything a spawn makes is
  counted before the slot is taken, and `SYS_E_FULL` is the answer when
  any of it is missing: the Cell object, charged to the spawner's share, which
  is also what everything the spawned cell makes is charged to for its
  life (docs/m6.md decision 5), a
  Space object for the heap or the store when the binary's has none now (a parent under `fork=` runs on
  forks), and the store's table entries for the two; the makers of those
  die when they cannot, and any cell may `CELL_FORK`. `CELL_SPAWN` is refused
  the same way. What a start wires beyond that, a client's Channel to the
  compositor and an owner's to the replicator, its caller makes before it
  asks: init, which answers the gateway's `START` with any failure there,
  `SYS_E_FULL` or `SYS_E_CLOSED`, the cell ended by the drop of its Cell
  handle if it had started, and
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
| `SYS_OP_CELL_FORK` | 27 | |
| `SYS_OP_CELL_READY` | 28 | section 6 |
| `SYS_OP_CELL_TAKE` | 47 | section 6 |
| `SYS_OP_MSG_WITHDRAW` | 46 | after `INPUT_CARET`, [withdraw an ordinary offer](#withdrawing-an-ordinary-pending-send) |
| `SYS_MSG_NOW` | 1 | `MSG_SEND`'s slot flag, as `SYS_COMMIT_SYNC` is `COMMIT`'s |
| `SYS_MSG_ROOM` | 2 | `MSG_SEND`'s slot flag, the next bit after `SYS_MSG_NOW` |
| `SYS_MSG_OFFER` | 4 | next bit after ROOM, used with ROOM for ordinary sends |
| `SYS_RECV_CANCEL` | 1 | clear all credit or retire a bounded number of unused pulls on the delivery handle |
| `SYS_RECV_IF_SENT` | 2 | `MSG_RECV`'s slot flag, the next bit |
| `SYS_RECV_COUNTED` | 4 | `MSG_RECV`'s slot flag, the next bit |
| `SYS_RECV_NOW` | 8 | `MSG_RECV`'s slot flag, the next bit |
| `SYS_MSG_CAPS` | 8 | section 5 |
| `SYS_MSG_MAX` | 4000 | a page less the 96-byte header |
| `SYS_SENDS_PENDING_MAX` | 128 | section 3 |
| `SYS_EVENT_TAKEN` | 6 | after `SYS_EVENT_REVISION` 5 |
| `SYS_EVENT_CLOSED` | 7 | |
| `SYS_EVENT_READY` | 8 | section 6 |
| `SYS_EVENT_ENDED` | 9 | section 6; its payload a `struct sys_ended`, 16 bytes |
| `SYS_EVENT_ROOM` | 11 | section 3, after `SYS_EVENT_RETURNED` 10 |
| `SYS_OBJ_CELL` | 7 | after `INSTANCE` 6 |
| `SYS_E_CLOSED` | -8 | after `SYS_E_BUSY` -7 |
| `SYS_E_AGAIN` | -10 | section 3, after `SYS_E_DISK_FULL` -9 |

The event, one page, read in place:

```mermaid
flowchart TB
  subgraph page["struct sys_event: 4096 bytes, one CQ entry"]
    H1["0: endpoint, uint64_t#59; the cell's handle named by the event kind, or 0"]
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

## 8) In Bedrock

- **Everything under the one lock** (docs/m3.md 1). TAKEN and CLOSED go
  through `deliver_and_wake` like every event, from the thread that took
  the message or dropped the last holder; a cell asleep in `WAIT` wakes
  for them. The deadlock rule: a cell waiting for TAKEN is a
  cell in `WAIT`, and a run where every live cell waits with no port,
  input, display or flush pending is a deadlock, which a counted cell with
  no credit and a sender pending to it is. A cell flagged to stop counts
  as one that can act, whatever it was doing: the stop makes a waiting
  cell runnable (section 6).
- **`bedrock/cap.h`, `bedrock/cap.c`.** `struct object` holds, for an endpoint, the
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
  takes the depth and usable directions.
- **`bedrock/mailbox.c`.** `op_channel_create`, `op_msg_send` (the validation of
  every handle before the move, the array, NOW, position against depth,
  the pending count, the port's end) and `op_msg_recv`. Clones, spawns, drops
  and cell exit in `bedrock/cell.c` use the same holder and close rules.
  `mailbox_deliver` takes, for
  the cell, the oldest message among the endpoints it is a taker of with
  room, consumes a credit, records the completion (the message now at
  position depth − 1, or the taken one for depth 0) as a TAKEN note for
  its sender and wakes that cell, and emits a CLOSED for a credited,
  closed, drained endpoint. Both `op_msg_send` and the last SEND drop
  offer E's queue in cursor order until it is empty or none can take
  (section 4). Draining a closed queue schedules every remaining credited
  receiver for delivery, including when a later doorbell takes the last
  message. A cell's TAKEN, CLOSED and ROOM notes
  wait in a ring of `SYS_SENDS_PENDING_MAX` in `struct cell`,
  bounded by the pending count they come from; the CLOSED of a credited
  receiver needs no note, since the endpoint's state (closed, empty, a
  credit) is the event until delivery emits it. The walk of the cell's
  records at a doorbell is measured (section 10, and
  docs/measurements/cap-table-growth.md).
- **The cascade.** A count reaching zero for RECV on E marks E for
  discard; a loop takes marked endpoints one at a time until none is
  marked, releasing each queued message's capabilities, which may mark
  more; an endpoint is discarded once, so the loop is bounded by
  the object table's entries. The endpoints that lost their last holder are freed
  after it, each with its peer once that has none either. A Cell capability released this way, or dropped, or
  held by an ending cell, flags and kicks its cell; that cell's own
  `cell_finish` runs on its thread, so no drop runs inside another.
- **`bedrock/main.c`.** The boot Channel, init's boot endpoint and the ports
  on `object_create_channel`, Bedrock's boot messages on `queue_push`;
  Bedrock counts as a holder of SEND, never RECV, on the ends it keeps. The
  binaries into Memory objects at `cell_create`; `bedrock_cell_spawn` starts
  every cell made at run time, a root or a spawn: the binary object, the
  entry, the first message, the name, no client, no fork. `bedrock/inspect.c` names the Cell kind.
- **Fixed limits, static allocation.** The counts, the lists' heads and
  the cursors are in the object table; the receivers' records, with the
  credits and pull handles, in each cell's capability table, as many as
  its slots and three more, for the ports' ends that init is counted on
  before it holds them (`bedrock/main.c`, `give_port`); the notes in
  `struct cell`; the
  binary objects, one per booted binary, each from the pool of the
  objects under 2 MiB, or a mapping of its own for a binary of 2 MiB or
  more. Nothing allocates on the cell-to-Bedrock path.

### Pooled I/O storage

[Pool ownership and admission](#pooled-records-and-progress) are independent
of G Channel placement.

#### Withdrawing an ordinary pending send

`MSG_WITHDRAW` 46 takes a positive sequence in a, with zero flags and
b through f zero. It returns 1 for a successful withdrawal and 0 when
the calling cell has no such pending offer. Repeating it has no effect.
Only `MSG_SEND` with `SYS_MSG_ROOM | SYS_MSG_OFFER` can be withdrawn.
Explicit asynchronous posts stay submitted. A ROOM waiter has no value
in the FIFO.

A polling receive can take the offer even at depth zero. Bedrock's lock
serializes withdrawal with take, entry into the declared buffer and
close. A full receiving CQ leaves a rendezvous pending. Acceptance wins
even if the sender has yet to see TAKEN. After a lost race the sender
waits for the existing TAKEN or CLOSED to determine the result.

**Identity.** Each cell records at most 128 destination object numbers,
one per outstanding offer. Each message names its slot in that table.
Withdrawal checks the slot, sender, incarnation and positive sequence in
the destination FIFO. Each queue contains at most 16 record indices.
A writer may move or disappear. Its new holder gains no authority to
withdraw the offer. Sequences never wrap.

**Order.** With depth two and head 14, the logical positions span the end
of the circular array. The numbers below are private pool indices.

```mermaid
flowchart TD
    A["Slots 14, 15, 0, 1, 2<br/>Buffered 4, 9 · Pending 6, 42, 8"]
    A -->|sender withdraws sequence on record 42| B["Move index 8 from slot 2 to 1<br/>Count 4, head 14"]
    B --> C["Buffered 4, 9 · Pending 6, 8<br/>Dispose of 42 and release it"]
    A -->|reader takes 4| D["Buffered 9, 6 · Pending 42, 8"]
    D -->|reader takes 9| E["Buffered 6, 42 · Pending 8<br/>Too late to withdraw 42"]
```

Save the victim index, shift later indices one logical position toward
the head modulo 16, then decrement the count. At most 15 four-byte
indices move. No allocation, message copy, head change or promotion is
needed. The old tail lies outside the count. Popping that tail would
release the wrong record. Only the saved index is released.

**Retirement.** Withdrawal clears the slot and releases one pending
send without a completion. Bedrock saves the attachments and payer,
unlinks the record, then releases the transferred holds, repays Space
charges and returns loans using the normal discard rules. No handle is
restored into a possibly reused slot. Removing the offer can unblock
ROOM waiters, a cell-wide retry, clipboard output or drained close.
A pending offer never carries a deferred reply pull.

Acceptance and close clear the slot when they queue the ordinary
completion. Its pending charge lasts until CQ publication. Sender exit
preserves queued messages. Its replacement inherits neither authority
to withdraw them nor their completions.

## 9) The runtime and the language

This section describes the runtime today. The next step after
[explicit demand](#explicit-demand) is to [bind each delivery to its
requesting reader](concurrency.md#reader-ownership). The shared credit
limit and one CLOSED per receiving cell are the baseline for the
[independent reader study](cells_plan.md#independent-readers).

- **`cell/cell.h`, `cell/hcall.c`:** `cell_channel_create(depth,
  rights0, rights1, &h1)`; `cell_msg_send(endpoint, payload, size,
  handles, count, flags)`; `cell_msg_send_wait` with the same
  arguments, that send and a `cell_wait` in one doorbell (section 3),
  and `cell_msg_send_pull_wait` with `cell_msg_send_attached`'s, a
  pull between the two with `SYS_RECV_IF_SENT` and the `WAIT`'s deadline;
  `cell_msg_recv(endpoint, credits)`, which
  pushes the `MSG_RECV` with `hcall_push` and lets the next `cell_wait`
  flush it; `cell_cap_clone(handle, rights)`; `cell_fork(entry, payload,
  size, handles, count)`. A message's handles are `e->caps[0]` on.
- **`cell/scene.c`:** the ring sent as a READ clone, the client's handle
  kept with its mapping; the tail from the last frame message; a resource
  sent as a READ clone and the client's handle dropped, so the compositor
  holds READ.
- **G.** [Placement](concurrency.md#channel-placement) chooses the queue
  at creation. The [language contract](lang.md#channels-across-cells)
  defines transfer, cancellation and prefetch. On import the runtime
  currently calls `SYS_RECV_COUNTED` to stop standing delivery. It also
  uses the result to identify aliases and check for a sole device reader.
  [Explicit demand](#explicit-demand) removes the need to switch modes.
- **Aliases.** When a pull's handle leaves, G can reroute unread shared
  deliveries in the cell to a surviving reader and replace unused demand
  there. Explicit polls stay with the polling record. G retries deferred
  readers after draining the CQ.
- **Batching.** On a Channel without aliases, G can combine an immediate
  send, the next receive's credit and `WAIT` if nothing else would run
  or ring first. A pending ordinary send requests its reply only when
  the program reaches `recv`. [Send path](../lang/crtbedrock/send.c)

## 10) Measurements

Follow the [measurement procedure](measurements/README.md#adding-an-entry).
Pair Hello with `./run.sh _build/tests/ping.bin _build/tests/pong.bin`.
Record round-trip time and exits per cell to check that a pull batched
with a wait costs no extra exit. The [original B2 measurements](measurements/lang-b2-mailbox.md)
cover the nested KVM backend. Use matched builds on the current backend
for the [receive transition](cells_plan.md#explicit-receive-demand).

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
   waits, drops its Cell handle, and the console shows Bedrock stopping it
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

## 13) Decisions

The `Decision:` comments in the code describe the shipped rules.
Decision 5 tracks the change to receiving.

1. **A Channel is a pair of endpoints; each direction is a mailbox.**
   `std.mailbox.split` gives two handles over one capability (section 1).
2. **Close by count, drain then CLOSED, no close op.** Bedrock makes every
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
   it: Bedrock cannot see the cell's scheduler, and a rendezvous that waited
   for a coroutine would make a cell's progress depend on another cell's
   program (section 1).
5. **[Explicit demand](#explicit-demand) replaces standing delivery.**
   A cell can forward a reader without consuming its messages.
   [Current ABI](#current-abi) describes the implementation during the transition.
6. **Delegation is explicit.** A transfer moves or lends one handle with
   the rights its sender selects. Duplication checks the object's allowed
   access rights (section 5).
7. **The scene ring's tail goes into the frame message.** The alternative,
   a WRITE clone for Memory objects, would make exclusive WRITE a
   convention again; the compositor reads the ring only at a present,
   which a frame message answers, so the client loses nothing (section 5).
8. **`SYS_MSG_CAPS` is 8**, in every event (section 5).
9. **`CELL_FORK` needs no Instance handle**, takes an entry index, and gives a
   Cell capability with WRITE and TRANSFER, whose drop ends the cell. The heap is
   the binary's, shared, as a second cell of the binary gets it; what an
   entry may touch is the language's (section 6).
10. **A spawned cell's RAM holds its binary's Memory object**, kept per
    cell: its code shared from the object when no one can write it, the
    rest copied; no file is read twice (section 6).
11. **The cascade is a loop**: of endpoints to discard, of slots to drop;
    a stop is a flag and a kick, so no cell's end runs inside another's
    (section 8).
12. **TAKEN is 6 and CLOSED 7**, after REVISION's 5 (section 7).
13. **`SYS_SENDS_PENDING_MAX` is 128**, the language's coroutine table
    (section 3).
14. **A full queue is a refusal, and a sender may ask to be told of
    room.** Bedrock keeps nothing of a refused send but which handles wait,
    and tells all of them to retry on room or close. One told
    alone that did not send would leave the rest waiting beside a free
    slot. Many senders at one full queue are all woken for one slot; a
    fairer hand-out waits for a program that needs it. NOW and ROOM
    compose so that a `select` can wait without committing any send.
    This includes byte-stream ports (section 3).
15. **A stop makes a waiting cell runnable** before waking it, so that the
    deadlock rule counts a cell about to end as one that can act
    (sections 6 and 8).
16. **A spawn is refused up front for everything it makes**, since the
    makers die where they cannot make, and any cell may `CELL_FORK`; a slot a
    cell left, a role cell's too, is reused, the role following the
    capability, not the slot (section 6).
17. **A pull on a closed, drained direction gets its CLOSED as an event**
    beside `SYS_E_CLOSED`, since the runtime's pull is pushed and its
    result unread (sections 2 and 4); a pushed pull's other refusals are a
    bug in the program, which the runtime turns into a fault: Bedrock answers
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
    transit, and unbinds with the last one's release; Bedrock holds SEND and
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
20. **What Bedrock keeps per receiving cell lives in that cell**, a record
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
