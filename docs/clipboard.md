# The desktop clipboard

A clipboard offer lists items in order. Each item lists its representations in order. A representation has an exact UTF-8 type identifier and either eager bytes or a provider that can produce those bytes. Reading the offer's types never runs a provider. An offer with zero items clears the clipboard. Each item must declare at least one format. An empty representation completes successfully with zero bytes. A provider that has exited returns a failure.

The desktop's clipboard cell owns eager bytes in session RAM. The compositor publishes the selected bytes of a selectable scene group on Command-C. It routes the other copy and paste actions to the client with focus. On a Mac, init retains the root clipboard grant and gives the service a read/write clone without delegation rights. The service opens its own channel session with `std.clipboard.device.open` and holds the typed device while serving clients. The Mac runner exposes that device on virtio console port 7, named `garden-clipboard`. On physical hardware the same desktop protocol works locally.

The optional `virt clipboard` grant accepts `READ`, `WRITE`, or both.
`READ` authorizes native import and reading a representation from that
session’s snapshot. `WRITE` authorizes native publication and answering
requests for the publisher’s own promised representations. A write-only
publisher receives those requests on its session channel. A holder with
`DUPLICATE` may clone any subset of its access rights, including `WRITE`.
A grant without `DUPLICATE` opens one session at a time, and moving,
lending or dropping that grant closes its session. Bedrock enforces
the grant on outgoing requests, and the Mac matches replies to the session,
offer and representation it requested.

```mermaid
sequenceDiagram
    participant M as Mac runner
    participant C as Compositor
    participant A as Focused client
    participant S as Clipboard service
    M->>C: Physical Command-V with one-use ticket
    C->>A: Key at focused node with ticket
    A->>S: Paste into current field
    S->>M: Import ticket
    M-->>S: Ordered items and available types
    A->>S: Read a selected representation
    S->>M: Read the original offer, item and type
    M-->>S: Bytes followed by completion, or failure
    S-->>A: Result for the original field
```

## Mac transport

The fixed fields, limits and operation numbers are in [cell/clipboard.h](../cell/clipboard.h). One frame is at most 4,000 bytes. It begins with a big-endian 16-bit count of all following bytes and a little-endian 64-bit session chosen by Bedrock. Bedrock removes the session before delivering a packet to a cell. On session close it sends the session alone. Every clipboard packet begins with an operation byte, a 32-bit request, a 64-bit offer, and 16-bit item and format indices, all little endian. The format index is relative to its item.

- **Import.** A physical, non-repeating Command-V in the key Garden window arms a random nonzero 32-bit ticket for one second and records the pasteboard generation. The native input report carries the ticket in the resolved key record, alongside physical code and logical v. The input port accepts this field and `INPUT_WRITE` requires it to be zero. The focused target supplies the ticket as a little-endian 64-bit body in `IMPORT`, with offer zero. The host consumes it once and checks the key window and generation. A successful import returns the manifest with the request ID and a new offer ID. Its representations are promises, including types unknown to Garden. The adapter checks the original item’s generation at every read. [AppKit pasteboard items](https://developer.apple.com/documentation/appkit/nspasteboarditem)
- **Publish a manifest.** A nonzero request and offer identify a staged publication. `BEGIN` carries the 16-bit item count. Each `FORMAT` carries a mode byte (0 eager, 1 promised) and the exact type bytes. Eager formats immediately follow their declaration with zero or more nonempty `DATA` chunks and one `END_DATA`. `PUBLISH` commits a fully formed offer. The host answers a Garden publication with `DONE` and a one-byte status. For native publication it registers AppKit data providers in the item's original format order. Destination-based file promises require a separate destination/fulfillment operation and are a follow-up.
- **Read.** `READ` selects an offer, item, and format. A successful response contains zero or more `DATA` chunks and `END_DATA`. An unsuccessful response is `DONE` with stale, provider gone, too large, denied, or invalid. Native changes are checked before and after retrieving item data. A native data provider uses high-bit request IDs so its reply can arrive while AppKit is waiting. Garden clients use low-half nonzero IDs. Every response identifies its original request, offer, item, and format. An AppKit provider waits up to five seconds for Garden to complete its reply. A timeout leaves that native representation unavailable. The host sends an empty `CANCEL` identifying the original session, request, offer, item and format, so a late reply cannot consume a slot or complete another request. A completed reply wins a concurrent timeout or release. [AppKit data providers](https://developer.apple.com/documentation/appkit/nspasteboarditemdataprovider)
- **Release.** A session can release an imported snapshot. When AppKit retires a Garden provider the host reports `RELEASE` for its published offer. It also drops imports and in-progress transfers on session close. Already published eager data belongs to the pasteboard.

## Garden clients

The packaged `clipboard=` role and the [G desktop root](source.md#8-init-and-the-root-function)
select the same `sys.clipboard.main`. Init alone holds the service’s
administration channel. It grants Home one private channel. A source
boot requires a [verified clipboard build](source-build.md#the-private-compiler-endpoint)
for device access. Compiler-free boots use the local session.
A program launched by `garden start HASH LABEL clipboard` or
`garden load BINARY clipboard` obtains its independent channel using
`std.clipboard.open`. Add `client` to receive the scene channel too. A
headless provider keeps its channel, memory and outstanding promises across
compositor recovery. Init gives a replacement desktop client a new channel.
Init reserves one port for Home and admits up to 14 other clients. When Home owns
the display, its compositor publishes through Home’s port. A standalone compositor
claims one ordinary port with a four-byte request on its private display boot
endpoint. Init creates a one-shot inbox for the grant and moves its receive handle
onto that display endpoint. The display boot handle, the grant inbox and the
clipboard port cannot be transferred out of that incarnation. Init offers it once
per display incarnation when the session clipboard is available. If admission
fails, init sends a CLIENT clipboard reply with the negative error and no
handles. A full display boot queue delays the reply until the display reads
or exits. The compositor reports a refusal and keeps drawing. A start request
with every client port occupied returns `SYS_E_FULL`. The private
client endpoints stay in the receiving cell. When it closes its port or
exits, the service retires the reader and returns the slot to init.
Each port is bound to one client's offer and request numbers. The session
service assigns internal identities before forwarding to other participants.

The service processes each peer's requests in order. Its four buffered
messages leave space for a pending send, so a slow reader waits for data
without truncating a transfer. Each chunk is checked against its original
offer before it is copied. A request addressed to a provider can queue while
the provider is paused. Up to eight reads can be in flight. Further requests
return the size-limit status.

A replacement remains staged while the host validates and publishes it. The
old offer and its providers stay active until the host confirms the new one.
Concurrent publications and exhausted request slots return a limit. A host
rejection releases the candidate so the publisher can retry. Each peer drains
its own bounded queue of provider requests and completion notices. Each
accepted request reserves its terminal reply, and each live native snapshot
reserves its release. Native requests to import, read, release, or commit an
offer share one ordered queue. A paste after releasing a snapshot can reuse
that capacity. Retiring a provider can return its port to init while
readers are paused. Queued receipts belong to their recipient’s incarnation.

```mermaid
sequenceDiagram
    participant A as Publishing cell
    participant S as Session clipboard
    participant R as Reading cell
    A->>S: Stage item formats, eager bytes and promises
    A->>S: Publish offer
    R->>S: Enumerate
    S-->>R: Ordered item and format identifiers
    R->>S: Read one promised representation
    S->>A: Read original offer, item and format
    A-->>S: Bytes and end of data
    S-->>R: Bytes and end of data
```

## Acceptance on macOS

`gmake test-clipboard-macos` drives the production bridge with a native source and reader in separate processes and a unique private pasteboard. The fixture uses two items with different ordered type lists, embedded zeros and a 262,147-byte promised value that crosses Bedrock’s output ring four times. It checks callback counts after enumeration and after a selective read, repopulates the pasteboard from the imported bytes with promises, and verifies a native reader obtains every original byte. It also checks a replaced generation, focus loss and an unarmed Paste. Eight consecutive native requests time out after partial data. The test checks each cancellation, sends late replies, then reads an external replacement through the same session.

`python3 tools/test-clipboard-roundtrip.py` drives the same fixture through the running Garden desktop. It builds an isolated `ClipboardTest.app` using the production VM runner, window and bridge. Its test-only keyboard driver supplies key-window state inside the fixture, dispatches synthetic AppKit events to the background window’s responder and acknowledges delivery. This test needs an unlocked macOS session. The test selects a private pasteboard with a UUID in `GARDEN_TEST_PASTEBOARD`. The regular Garden.app always uses the system pasteboard. The driver simulates focus loss with the window’s resign-key notification and replaces the source in a separate test. Both invalidate an outstanding read.

`python3 tests/desktop-start.py` types in the source-booted Home composer,
copies, clears and pastes the text, then clears it again. After a display
fault the replacement Home pastes the same text from the surviving service.
A second fault leaves eight reads pending until the provider stops. The
reader then receives all eight provider-loss replies. The test also stages
an edited service and checks that a managed boot refuses it.
Add `--native` to inspect the device holders and read back text from a
private AppKit pasteboard. This publication test works while the display sleeps.

`python3 tests/desktop/clipboard.py` boots offscreen, where the virtual clipboard device is absent. It publishes eager text, empty bytes and a promise and reads all three locally. A separate provider publishes the same fixture. The test faults the running compositor, then reads all three representations from the restarted client. After the provider exits, its promise reports provider loss and both eager values remain available. A paused reader and an independent reader each verify a 32-format manifest and 100,001-byte eager and promised values. A paused provider can also be replaced while eight reads are outstanding.

`python3 tests/desktop/clipboard-admission.py` fills all 14 ordinary ports in an offscreen instance. Each client reads a service response. Further starts return `SYS_E_FULL` without creating a cell. The standalone display receives the same refusal on its boot channel, with no grant handles. Init admits a replacement provider while a paused reader holds eight outstanding requests to its predecessor. The reader receives all eight provider-loss replies when it resumes.

`./run.sh _build/tests/clipboard_snapshots.g.bin` exercises the session dispatcher on Garden. Two imports from the same client remain independently readable and private to that client. At the eight-snapshot limit, a new physical paste follows the preceding release and arrives ahead of a subsequent publication. All seven retained snapshots and the replacement remain readable. Client exit releases its snapshots and any native offer that arrives afterward.

`./run.sh _build/tests/clipboard_commit.g.bin` rejects a publication at route capacity and at the native adapter, reads its predecessor's promise after each failure, then accepts a retry. It also exercises timeout cancellation, whole-offer release and late replies from the former provider.

`./run.sh _build/tests/clipboard_receipts.g.bin` pauses an old reader during both local and native publication, reads a promise from the accepted native offer, and checks receipt order for a publisher whose own queue is full. It also closes and reuses a slot while its former writer is runnable, with the replacement writer starting in both possible orders.

The Bedrock rights test boots a small root cell on a private named
pasteboard. It exercises READ, WRITE and combined device clones, denied
operations in each direction, and closure when an attenuated grant is
dropped with a full queue of deferred sends. It checks the close event for
each accepted send. Run after building the image.

```sh
gmake _build/ClipboardTest.app.ok
GARDEN_TEST_PASTEBOARD="$(uuidgen)" _build/ClipboardTest.app/Contents/MacOS/GardenVM \
  _build/linux/Image _build/initramfs.cpio \
  'console=hvc0 share=garden first=0 -- /garden/_build/tests/clipboardrights.bin' \
  2048 4 "share=$PWD" disk=_build/store.img incognito=1 gpu=1 display=320x200 background=1
```
