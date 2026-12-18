# Syscalls: the operations a cell asks of Bedrock

A cell asks Bedrock for everything through its ring. This page lists every
operation, what it needs and where it is explained. The arguments,
results, limits and records are defined in [cell/sys.h](../cell/sys.h),
which both sides include. When this page and the header disagree, the
header is right.

## 1) The ring

A call is a 64-byte `struct sys_slot`: an op number, flags and the
scalar arguments `a` to `f`. A pointer argument is an IPA in the cell's
first GiB of RAM. The cell writes slots, advances `head` and rings the
doorbell. Bedrock serves every pending slot in order, writes each `result`
and replies. A result of zero or more is a value or a handle. A negative
result is a `SYS_E_*` error. An argument or flag the op does not define
must be zero, otherwise `SYS_E_INVALID`.

Asynchronous news arrives on the completion queue as a `struct
sys_event`: messages, `COMMITTED`, `FRAME`, `INPUT`, `REVISION`,
`TAKEN`, `CLOSED`, `READY`, `ENDED`, `RETURNED`, `ROOM` and
[`SPACES`](kvr.md#discover-committed-stores). `WAIT` is the one
op that can block. With the queue empty, the cell stops at that slot
until an event arrives, or until the clock reaches the deadline the
`WAIT` gave, if it gave one.

```mermaid
sequenceDiagram
  participant C as cell
  participant S as Bedrock
  C->>C: write slots, advance head
  C->>S: doorbell
  S->>S: serve slots [tail, head) in order
  S-->>C: reply, results in the slots
  S-)C: events on the CQ, then cq_head
  C->>C: read events in place, advance cq_tail
```

The protocol comment in `cell/sys.h` sets the order of events and the
memory barriers. [Operations and the CQ](m1.md#23-operations) ·
[Waiting and waking](m3.md#2-waiting-and-waking) ·
[Mailbox semantics](mailbox.md)

A handle names a slot of the cell's capability table and the slot's
generation. Its rights decide what the ops can do with it. "Needs" in the
tables below names the object and right an op checks. An em dash means
any cell may call it.

## 2) The operations

Ops are numbered in the order they were added. The tables group them by
what they do.

### Basics

| op | name | needs | does | more |
|---|---|---|---|---|
| 0 | `NOP` | — | nothing; the round-trip benchmark | |
| 1 | `WRITE` | — | writes up to 4 KiB to the cell's log, a line whole | |
| 2 | `EXIT` | — | ends the cell with a code | [Cells at run time](m6.md#5-cells-at-run-time) |
| 3 | `CLOCK` | — | the monotonic clock in ns | [The clock](time.md#1-the-clock) |
| 4 | `PANIC` | — | hands Bedrock a `sys_fault` record, ends the cell | |
| 24 | `TIME` | — | the wall clock in ns, and the time zone if asked | [The clock](time.md#1-the-clock) |
| 33 | `RANDOM` | — | up to 256 bytes of kernel entropy | [Boot and authority](quic.md#boot-and-authority) |

The 4 KiB limit applies per submission-ring slot. The C and G runtimes split
larger writes into consecutive chunks. A direct caller keeps each chunk's
bytes valid until its slot completes. An oversized slot returns
`SYS_E_INVALID` and writes no bytes. A caller that batches writes must
inspect the slot result to detect that error.

### Memory and stacks

| op | name | needs | does | more |
|---|---|---|---|---|
| 5 | `MEM_CREATE` | — | a new zeroed Memory object | [Operations](m1.md#23-operations) |
| 6 | `MEM_MAP` | Memory | maps it in the window region, or gives its size | [The cell runtime](m1.md#25-the-cell-runtime) |
| 39 | `MEM_COPY` | Memory, READ or WRITE | copies up to 64 KiB between the object and RAM without a window | |
| 32 | `STACK_MAP` | — | backs pages of a data stack, at most 256 at a time | [The fault path](stacks.md#4-the-fault-path) |
| 30 | `STACK_UNMAP` | — | gives back a page range of a stack | [The fault path](stacks.md#4-the-fault-path) |

### Capabilities and messages

| op | name | needs | does | more |
|---|---|---|---|---|
| 7 | `CHANNEL_CREATE` | — | two endpoints, a depth and each one's rights | [The ABI](mailbox.md#7-the-abi) |
| 8 | `MSG_SEND` | Channel, SEND | up to 4,000 bytes and 8 attachments | [Sending](mailbox.md#3-sending-depth-pending-sends-taken) |
| 46 | `MSG_WITHDRAW` | caller's pending offer sequence | withdraws an unaccepted ordinary send | [Withdrawal](mailbox.md#withdrawing-an-ordinary-pending-send) |
| 25 | `MSG_RECV` | Channel, RECV | identifies a receiver, adds or cancels credits, or polls for queued messages | [Receiving](mailbox.md#4-receiving) |
| 9 | `WAIT` | — | blocks for an unread event or a change to an observed CQ head, with an optional deadline | [Waiting and waking](m3.md#2-waiting-and-waking) |
| 26 | `CAP_CLONE` | DUPLICATE | a second handle with a subset of the rights | [Rights, moves and loans](mailbox.md#5-handle-rights-moves-and-loans) |
| 10 | `CAP_DROP` | any handle | releases it and removes its mappings | [Holders and the close rule](mailbox.md#2-holders-and-the-close-rule) |

### Spaces: the store

| op | name | needs | does | more |
|---|---|---|---|---|
| 11 | `SPACE_CREATE` | owner Space, WRITE | a new space, born at the first `COMMIT` that names it | [Operations](m2.md#5-operations) |
| 12 | `SPACE_OPEN` | owner Space; init's Instance WRITE for roots; none for the replicator | a space by id or label, or a fresh temporary root for init | [Operations](m2.md#5-operations) |
| 13 | `SPACE_MAP` | Space | maps blocks live, or read-only at the committed revision | [Operations](m2.md#5-operations) |
| 37 | `SPACE_PREPARE` | a mapped window, writable for a write | prepares its block for a write or read and returns any fill error | [Operations](m2.md#5-operations) |
| 14 | `SPACE_GROW` | Space, WRITE | adds blocks | [Operations](m2.md#5-operations) |
| 36 | `SPACE_DISCARD` | Space, WRITE | zeroes block ranges until the next commit | [Writing](store.md#writing) |
| 31 | `SPACE_UNMAP` | Space | removes its windows, keeps the handle | [Operations](m2.md#5-operations) |
| 15 | `COMMIT` | Space, WRITE | publishes and retires spaces in one generation | [Writing](store.md#writing) |

### Display, input and clipboard

| op | name | needs | does | more |
|---|---|---|---|---|
| 16 | `DISPLAY_INFO` | Display | the mode and buffers | [The Display](m4.md#51-bedrock-the-display) |
| 17 | `DISPLAY_MAP` | Display, WRITE | maps frame buffer 0 or 1 | [The Display](m4.md#51-bedrock-the-display) |
| 18 | `DISPLAY_PRESENT` | Display, WRITE | shows a buffer at the next vblank | [The Display](m4.md#51-bedrock-the-display) |
| 20 | `INPUT_WRITE` | Input, WRITE | injects input records as a device would | [Live input](m6.md#4-live-input) |
| 34 | `CLIPBOARD_OPEN` | Clipboard | opens a session channel to the host clipboard | [The desktop clipboard](clipboard.md) |
| 45 | `INPUT_CARET` | Input, current READ holder | reports field kind, generation and a normalized caret rectangle to the host | [Live input](m6.md#4-live-input) |

### Cells and the instance

| op | name | needs | does | more |
|---|---|---|---|---|
| 27 | `CELL_FORK` | — | a new cell from this cell's binary at an entry; nothing of this cell's memory is copied | [`CELL_FORK` and the Cell object](mailbox.md#6-cell_fork-and-the-cell-object) |
| 35 | `CELL_SPAWN` | — for a child; Instance, WRITE for a root | a child by prepared entry or code hash, or an independent root by prepared entry or binary Memory | [Cells at run time](m6.md#5-cells-at-run-time) · [Where A8g and G2 meet](source-build.md#where-a8g-and-g2-meet) |
| 28 | `CELL_READY` | — | the runtime says the cell's start is done, once | [`CELL_FORK` and the Cell object](mailbox.md#6-cell_fork-and-the-cell-object) |
| 47 | `CELL_TAKE` | Cell, WRITE | takes the end code once | [Cell results](mailbox.md#6-cell_fork-and-the-cell-object) |
| 22 | `CELL_STOP` | Instance, WRITE | ends a cell | [Cells at run time](m6.md#5-cells-at-run-time) |
| 29 | `CELL_PAUSE` | Cell or Instance, WRITE | pauses or resumes a cell | [Cells at run time](m6.md#5-cells-at-run-time) |
| 23 | `INSTANCE_INSPECT` | Instance, READ | inspects cells, capabilities, spaces, the display and recent cell output | [The inspector](m6.md#6-the-inspector) |
| 19 | `INSTANCE_HALT` | Instance, WRITE | ends the run, or restarts Bedrock into the boot space | [The port](m6.md#2-the-port) |

### Programs

| op | name | needs | does | more |
|---|---|---|---|---|
| 38 | `PROGRAM_ASSETS` | Instance, WRITE | a boot catalog binary's image, or binds its blob catalog | |
| 40 | `PROGRAM_RESOLVE` | — | returns a private reply channel on an unselected boot miss when the caller accepts a Program | [Legacy request](source-build.md#where-a8g-and-g2-meet) |
| 41 | `PROGRAM_PUBLISH` | init's Instance, WRITE | adds a frozen image to the catalog | [Where A8g and G2 meet](source-build.md#where-a8g-and-g2-meet) |
| 42 | `ASSETS_BIND` | Instance, WRITE; a blob table with WRITE and no other capability | appends Spaces, the image's catalog, init's own frozen catalog with exclusive READ and DELEGATE and no bindings, and buffered, binder-owned pager SEND endpoints to the table, up to 60; Bedrock holds them while it lives, and the share that takes the frozen table pays one object for each | [Executables with blob constants](source-build.md#executables-with-blob-constants) |
| 43 | `ASSET_OPEN` | a blob table, READ | a READ handle to a bound catalog or Space | [Executables with blob constants](source-build.md#executables-with-blob-constants) |
| 44 | `ASSET_PAGE` | fault slot and a pager bound to the running cell's asset table | requests a block-aligned byte offset and parks for a verified read-only Space | [First touch](file_system.md#first-touch-of-a-public-range) |
| 48 | `PROGRAM_IMAGE` | init's Instance, WRITE | looks up a live image by exact identity or checks and holds frozen bytes and assets | [Executable lifetime](system.md#executable-lifetime) |
| 49 | `PROGRAM_SELECT` | init's Instance, WRITE | verifies the table of Images and direct indexes and returns a Program for entry zero | [Executable lifetime](system.md#executable-lifetime) |

## 3) Errors

| value | name | means |
|---|---|---|
| -1 | `SYS_E_INVALID` | a bad argument, flag or handle |
| -2 | `SYS_E_UNSUPPORTED` | an unknown op |
| -3 | `SYS_E_BOUNDS` | an IPA range outside the cell's RAM |
| -4 | `SYS_E_IO` | the host failed, or a block failed its hash |
| -5 | `SYS_E_FULL` | no room: a slot, an object, a queue, a share or the machine |
| -6 | `SYS_E_RIGHTS` | the handle lacks the right |
| -7 | `SYS_E_BUSY` | another writer holds the space or table |
| -8 | `SYS_E_CLOSED` | the other side of a channel has no holder, or a Cell result was taken |
| -9 | `SYS_E_DISK_FULL` | the store refused admission for want of disk, reported with `SYS_REPORT_DISK_FULL` |
| -10 | `SYS_E_AGAIN` | a `MSG_SEND` that asked for room found none; a `SYS_EVENT_ROOM` says when to send again. For a running Cell, wait for `ENDED` |
| -11 | `SYS_E_NO_PROGRAM` | an unselected caller's bare `CELL_SPAWN` missed the boot catalog before admission |

## 4) Who calls them

C programs call through [cell/cell.h](../cell/cell.h): `hcall` for one op,
`hcall_push` and `hcall_flush` for a batch in one doorbell, and wrappers
such as `cell_mem_create`. It wraps the CQ as well.
G programs reach them through the compiler's builtins.
[The ABI, generated](lang.md#the-abi-generated) · [Data stacks](stacks.md#6-the-bedrock-boundary)

Bedrock serves every op in `dispatch` in [bedrock/cell.c](../bedrock/cell.c).
