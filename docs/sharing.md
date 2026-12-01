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

**Mutable stores can use the same relay later.** Subscribe to a store's topic
before asking a present peer for a snapshot. Accept live committed records,
with original clocks and tombstones, during catch-up. Apply both through
Garden's existing merge rule and owner path. After a gap, reconnect or root
mismatch, compare roots and pull differing subtrees again. A caught-up edit
can reach another peer in one relay delivery. Measure commit-to-remote-apply
latency on the actual link. Store subscriptions and conflict resolution are
independent of adding Pong by hash. [Tree pull](kvts.md) · [Replicator and live owners](kvr.md)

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
