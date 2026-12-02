# Sharing a Garden program by source hash

**Design for milestone 13.** A person shares the source hash of
`app.pong.main`. A second Garden obtains the G program that hash identifies,
builds it, and runs it. Once added, it runs with the author offline. The
direct-link path runs today, with a replica-local source cache and pins.
Host clients use the [Garden access point](../ap/protocol.md) to discover
peers and exchange encrypted messages. The [QUIC stream service](quic.md)
connects a Garden caller to an authenticated host peer. Two Gardens signed
in with distinct Playbit accounts can use the [Garden AP client](../ap/guest.md)
to fetch both versions of Pong through the relay.
[Two-instance recipe](running.md#share-a-program-between-two-gardens) ·
[Frame contract and fixtures](source-pack.md) · [Source identity](source.md#sharing-source-by-hash)
· [Implementation plan](sharing_plan.md)

## Follow one hash

A share carries the full SHA-256 of the main definition, including its kind
byte in the hashed bytes. On **Share**, the author's Garden pins that root
and offers its reachable objects. On **Add**, the recipient checks local
storage first. A direct link already identifies a peer. Over the internet,
both Gardens derive the same topic ID from the root with a public,
Garden-specific domain separator. The AP routes on that ID. The root stays
inside the peer conversation. An online holder can serve a published root.
When every holder is offline, a first fetch waits or can be retried. An
always-on Garden can pin and serve selected roots using the same protocol.

```mermaid
sequenceDiagram
  participant A as Author's Garden
  participant L as Garden link or AP relay
  participant B as Friend's Garden
  B->>L: Request the main source hash
  L->>A: Deliver request
  A->>L: Inventory of reachable objects in batches
  L->>B: Deliver inventory
  B->>L: Missing entries in inventory order
  L->>A: Deliver selections
  A->>L: Stream selected objects packed together
  L->>B: Deliver bytes
  B->>B: Verify objects, program and reachable asset inventory
  B->>B: Ask sys.fs to retain each payload, then pin, build and start
```

**One graph walk serves transfer and collection.** Read the outgoing hashes
from the existing object format. A definition group reaches its canonical
text objects and external dependencies. A selector reaches its group.
A zero hash on an edge within a recursive group is resolved by member name
inside that group. Visit each physical object once. A main hash brings in
the functions and types it uses. Its enclosing namespace and the author's
other apps need no transfer. Keep the full names for the compiler and check
each binding against the source hash it claims. [Object layout](store.md#the-source-graph)

**Local retention.** Look up an object by its hash in the authored graph and a
replica-local cache of verified objects. Preserve the existing authored
store and its historical commits. A cache eviction in replicated root 0
would emit a deletion to other Gardens. Put fetched bytes, installed pins
and interrupted fetch state in local storage. Bound pending fetches and their
bytes, and protect their accepted objects while they can resume. Publish
the installed pin only after the receiver's own walk finds every required
object and validates the root as a program. A collection traces installed,
published and active roots before reclaiming unreachable cache entries.
Serialize collection with pin changes and writes in the owner cell. Removing
one version of Pong preserves everything still reachable from another.
[KVT deletion semantics](kvt.md) · [Large media blobs](blobs.md)

**Packs on the wire.** The provider walks locally from the requested root
and offers bounded batches of hashes and encoded sizes. The receiver returns
one bitmap after the last batch, in inventory order. The provider streams
the selected objects as length-delimited records, with identity unambiguous
from the batch and selection. Pipeline batches so graph depth does not cost
a round trip per dependency. Check sizes before buffering and hash each
complete object, including its kind, before storing it. Reject malformed
objects, mismatched bindings and an incomplete graph. Duplicates are harmless.
On interruption, repeat inventory using the verified objects already on disk.
A different peer can use a different packing order for the same root.

Start with whole objects. Measure bytes, round trips and time for a cold fetch,
an edit with many shared dependencies and an interrupted fetch before adding
compression or deltas. A pack has no durable identity in Garden. Git's fetch
negotiation, Cursor's account of remote graph walks, and walgit's reusable
packs explain the trade between network trips and pack construction.
[Git fetch protocol](https://git-scm.com/docs/gitprotocol-pack) ·
[Git at any scale](https://cursor.com/blog/git-at-any-scale) ·
[walgit](https://github.com/tobi/walgit)

## The Garden access point

Garden specifies the [open AP wire protocol](../ap/protocol.md). Clients and
servers can ship independently. A client authenticates the configured DNS name
and proves its account key by signing a fresh challenge. The server checks that
proof against its account authority. Playbit operates one implementation.

| Client operation | Observable behavior |
| --- | --- |
| Authenticate | The AP verifies an account proof on a server-authenticated QUIC connection and binds a peer identity to that connection. |
| Join a topic | The client receives an initial membership snapshot and subsequent joins and leaves in order. Disconnect or leave removes membership. |
| Send on a joined topic | Deliver an opaque body to its members or one current member. The AP supplies the sender identity. A directed pack reaches only its requester. |

A join establishes where live delivery begins. An acknowledgement means
the AP accepted work. Peers detect disconnects or gaps, rejoin and reconcile.
Bound members, frame lengths and queued bytes. A slow recipient can lose its
subscription and recover while other peers continue. Restarting the AP
drops connections and ephemeral membership. Peers retain all durable data.
The AP sees peer identities, routing, timing and sizes. For Pong the two
clients derive a message key separately from the topic ID, using the shared
root and a distinct domain label. Bind sender, destination and message
identity into authenticated encryption. Knowing a public root permits reading
and serving it. Private stores use an invitation secret independent of their
store ID, with store write authority checked at the endpoints. Publish exact
encodings, key derivations and interoperability vectors with the first client.
[MQTT topics](https://mqtt.org/mqtt-specification/) ·
[ZeroMQ snapshot and live update pattern](https://zguide.zeromq.org/docs/chapter5/)

## Account sync for one selected store

**Milestone 13 proposal.** Two instances signed in to the same account each
select the vault's account-item tree. A marked data item written on A can
be read on B, and a marked signing key can sign on B. Both instances can
edit offline. The vault owns the choice of rows, their opaque names and their
sealing. The replicator sees KVT leaves containing ciphertext or tombstones.
Filesystem membership and source publication have their own protocols.
[Acceptance matrix](sharing_plan.md#acceptance-for-one-account-store) ·
[Vault step 5](vault_plan.md#5-add-the-account-tier-and-sync) ·
[Filesystem membership](file_system_plan.md#7-share-an-encrypted-filesystem-between-accounts)

### Select the replica and find the peer

Today an operator runs `garden link a b` to join two Mac peer sockets.
KVR exchanges `HELLO` with the two disk identities. The lower identity
leads a round over committed, non-private root-0 trees found by scanning
local spaces. It sends `OPEN(space id)` and gets `HAVE` or `NONE`. Each
side pulls in turn. Init's matching default store labels produce matching
space IDs. An absent space is skipped. Later commits trigger `REVISION`
and root-change hints. The operator's link admits the peer to all matching
trees discovered this way, irrespective of either account. AP source sharing
does authenticate accounts, but selects a publisher by source hash and can
connect different accounts. [KVR rounds and discovery](kvr.md#3-the-replicator) ·
[AP source discovery](../ap/guest.md#discovery-and-recovery)

For account sync, init gives the vault a local selection Channel to the
replicator. After confirmed sign-in, the vault opens or creates the account
tree on this instance and grants access to that one tree. It can do this on
a fresh B before B has written an item. On restart the owner reopens the
replica belonging to the confirmed account and grants it again. A peer
message cannot create a local selection. The grant covers only the account
tree. [Local binding](kvr.md#one-selected-replica)

Both instances need the same logical store ID even when their local space
IDs differ. For this caller use the first 16 bytes of
`SHA256("garden.store.v1" || 00 || canonicalAccountID[16] || "vault.account.v1")`.
Labels are ASCII and `00` is one zero byte. Use this logical ID in `OPEN`
and `CHANGED`. It identifies a tree and conveys no rights.

For the selected store, `sys.ap` requests a transport secret from the
vault's account compartment. Using the Home-deposited key for this
sign-in, the compartment computes
`HMAC-SHA256(accountKey, "garden.store.transport.v1" || 00 || logicalID)`.
Use `SHA256("garden.store.topic.v1" || 00 || transportSecret)` as the AP
topic. For each sender use the AP envelope with the transport secret as
HKDF input, salt `garden.store.envelope.v1`, and the sender's AP peer ID
as info. Keep the existing nonce, authenticated routing fields and tag.
Only the AP client needs the transport secret. The vault's row key uses
its own reserved derivation. Record byte vectors with the first adapter.
[AP envelope](../ap/protocol.md#source-hash-envelope-and-quic-packet-protection)

Use a dedicated `garden-ap/2` connection, since one connection can join
one topic. Join only when the local selection matches the admitted account
and current sign-in generation. Process the ordered `Joined` snapshot
and `Presence` updates. Choose another present peer whose AP-supplied
account ID equals the locally confirmed canonical ID.
Peer IDs identify connections and change on reconnect. Send store frames
only by unicast. On receive require the current account generation, selected
topic, selected sender, its same-account membership, self as destination
and a verified envelope. An email, a claimed account ID or knowledge of
the topic cannot admit a peer. If several eligible peers are present,
wait until the membership identifies a single pair.
[AP membership and directed delivery](../ap/protocol.md#topic-membership)

### Reconcile two replicas

```mermaid
sequenceDiagram
    participant A as Instance A (lower disk identity)
    participant R as Garden AP
    participant B as Instance B
    A->>R: Join selected store topic after admission
    R-->>A: Joined, room empty
    B->>R: Join same topic after admission
    R-->>B: Joined, A present with canonical account ID
    R-->>A: Presence, B present with canonical account ID
    Note over A,B: Each checks membership. All following arrows use directed envelopes via the AP.
    A->>B: HELLO with disk identity and version
    B->>A: HELLO with disk identity and version
    A->>B: OPEN selected store
    B-->>A: HAVE
    A->>B: PULL with committed root and tree fingerprint
    B-->>A: ROOT, then requested differing members or snapshot leaves
    A->>B: BYE
    Note over A: Finish local apply and wait for any outstanding owner ACK
    A->>B: OVER
    B->>A: Pull in reverse from A's current committed snapshot
    B->>A: OVER after local apply
    Note over A,B: Exchange current roots. Repeat on mismatch or a new revision.
```

Subscribe before the first snapshot. Send one bounded KVR or KVTS frame
per authenticated message. Stage at most `KVTS_FRAME_MAX` bytes and verify
the tag before feeding a frame to the engine. The source adapter's 4 KiB
record buffer is too small for a maximum KVTS leaf. Reject malformed or
out-of-turn input by ending this conversation. AP `Accepted` acknowledges
relay queuing. An applied batch requires the owner's successful commit and
ACK. [KVTS frames and limits](kvts.md#2-the-frames) · [Live apply](kvr.md#5-owners)

The vault tree is its own inventory, with one leaf per row. Source packs
inventory the objects reachable from a hash. The paired filesystem builds
a temporary tree of granted edit records and transfers the missing records
after comparison. Account sync can serve its leaves directly.
[Paired filesystem inventory](kvts.md#paired-filesystem-inventory)

KVTS serves one committed snapshot per pull, skips subtrees with equal
hash and extent, and streams leaves to an empty replica. Each direction
keeps entries present only at the receiver. For a shared row, the higher
hybrid logical clock wins, then the higher leaf hash on a tie. Keep the
winning leaf's original clock. This applies to tombstones too.
A write committed during a pull raises
`REVISION`. Keep the latest committed root pending and send `CHANGED`.
After both turns, exchange fresh roots using `CHANGED` even if the last hint
had the same value. Only matching current roots with no pending revision
establish catch-up. Later commits trigger another round. A later live path
can push committed leaves through the same merge during catch-up. Measure
commit-to-remote-apply latency on the link before adding it.
[Tree merge](kvt.md#4-diff-and-merge) ·
[KVTS inventory](kvts.md#3-the-puller)

On peer departure, drop the pair's partial frames, snapshots and remembered
roots. Keep committed rows, including a live owner's committed batches
whose ACK was lost. A surviving subscriber can wait for fresh `Presence`.
On stream loss, `Unavailable`, a delivery timeout, a local queue gap or a
refused apply, close the affected connection. Rejoin with bounded backoff
while selected and admitted. The reconnecting end gets a fresh peer ID
and membership snapshot. Start both pulls for the new pair even if neither
side writes again. A jump in AP send sequence alone can be a send to
another destination. Recovery reads the current trees on both disks.

### Sign-out and the authority gate

Sign-out and account replacement retire the local selection. First fence
the old account generation at the AP, replicator and owner. Stop new sends
and applies, close the conversation, cancel or finish any outstanding owner
batch against the old replica, and release its watches and snapshots. Bind
every queued apply, ACK and retry to its original selection. Sign-out must
also complete offline.

The owner then removes its local replica reference and retires the **whole
space** in the same local commit. The vault drops the tier key and access
to the credential that could rederive it. The AP drops the old transport
and resume credentials. Acknowledge sign-out only after local cleanup is
durable. If those steps span commits, record the pending sign-out
durably first and finish it on restart before offering either account's
items or rejoining. Emit no KVT delete, tombstone or empty replacement tree.
B sees a peer leave and keeps its rows. An edit that existed only on A is
discarded with A's replica. A later confirmed sign-in on A can select an
empty replica and pull B's rows. [Local space retirement](kvr.md#one-selected-replica)

**Gate before vault step 5.** Confirm with the production account authority
owner what enrollment, verification, recovery and backups retain. The AP
must get the canonical account ID, current Ed25519 public verifier and
admission status. The authority and relay must hold no account secret or
recoverable material from which the account key or vault tier key can be
derived. Check rotation and revocation invalidate admission under the old
key. A successful challenge or a disposable fixture proves only admission.
Record the authority owner's confirmation before implementing vault step 5.
A changed account key requires resealing the rows under the vault plan.
[Sign-in proof and key derivation](../ap/protocol.md#email-sign-in) ·
[Vault key assumption](vault_plan.md#5-add-the-account-tier-and-sync)

## The QUIC cell

Linux supplies UDP. A networked test boot attaches a virtio NIC and passes complete IPv4
datagrams and peer addresses over a Channel.
Init grants the UDP channel to the `quic` system cell. The cell manages timers,
TLS peer verification, flow control and connection state. Any cell can read
kernel entropy with `randombytes`. A caller
with a connection capability can open streams and receive incoming streams.
A stream carries ordered bytes in both directions, reports backpressure,
supports a clean end to one direction and reports reset or connection loss.
The public [stream ABI and G bindings](quic.md) carry requests, data and
endpoint capabilities in Garden Channel messages. The AP client owns the
account, subscriptions and peer envelopes.

The G provider runs the same host interoperability suite as the temporary
ngtcp2 and wolfSSL provider. Its transport consumes datagrams, monotonic
time and certificate-verification time independently of the cell dispatcher.
RFC vectors exercise the handshake, packet keys, acknowledgements, loss and
stream flow control. The final cutover uses the unchanged AP client for a
two-account Pong transfer, including resumption and offline launch. At that
point the C provider, guest dependencies and temporary build and policy
exceptions can be removed together.
[ngtcp2 embedding guide](https://nghttp2.org/ngtcp2/programmers-guide.html) ·
[QUIC transport](https://www.rfc-editor.org/rfc/rfc9000.html) ·
[TLS for QUIC](https://www.rfc-editor.org/rfc/rfc9001.html) ·
[Loss recovery](https://www.rfc-editor.org/rfc/rfc9002.html)
