# Garden AP wire protocol 1

Negotiate exactly `garden-ap/1` over server-authenticated QUIC with TLS 1.3.
Use a configured lowercase ASCII DNS name, verify its certificate and send
that name in SNI. The server accepts its configured name only. A new
incompatible protocol selects a new ALPN, independently of Garden images,
Pong records and Playbit AP versions. Client bidirectional stream 0 carries the entire session. Its framed
Identify can travel in QUIC 0-RTT on reconnect. All other client frames
require a verified handshake. Additional streams and datagrams are unused.

Every frame is a four-byte unsigned big-endian length, then one opcode byte
and its body. Length includes the opcode. Admit 1 through 16,441 bytes before
allocating. All integers are big-endian, fields below are raw bytes in order,
and an opcode admits only the stated lengths and state. A parser must handle
fragmented and coalesced frames. Malformed frames, unexpected operations,
stream end, reset and connection loss end the session. There is one topic per
connection at a time. Use Leave to switch or another connection for parallel
subscriptions.

| Operation | Direction | Body |
| --- | --- | --- |
| `0x01` Identify | C → AP | account ID (16) |
| `0x02` Challenge | AP → C | random nonce (32) |
| `0x03` Proof | C → AP | Ed25519 signature (64) |
| `0x04` Welcome | AP → C | fresh random nonzero peer ID (16) |
| `0x05` IdentifyEmail | C → AP | normalized email (1–254) |
| `0x06` Identity | AP → C | canonical account ID (16), display label (1–254) |
| `0x07` Denied | AP → C | empty |
| `0x10` Join | C → AP | topic (32) |
| `0x11` Snapshot | AP → C | zero or more (peer ID 16, account ID 16) pairs |
| `0x12` Present | AP → C | peer ID (16), account ID (16) |
| `0x13` Gone | AP → C | peer ID (16) |
| `0x14` Leave | C → AP | empty |
| `0x15` Left | AP → C | empty |
| `0x20` Send | C → AP | destination (16), sequence (8), ciphertext and tag (16 to 16,400) |
| `0x21` Delivery | AP → C | authenticated sender peer ID (16), followed by the complete Send body |
| `0x22` Accepted | AP → C | sequence (8) |
| `0x23` Unavailable | AP → C | sequence (8) |

## Authentication

The client sends Identify first. Every well-formed ID gets the same 32-byte
challenge shape. The AP holds it on that connection for one proof. Sign the
exact concatenation below. Quoted labels are ASCII, and `00` is one zero byte.

```text
"garden.ap.login.v1" || 00 || verified DNS name || 00 || account ID || nonce
```

The client derives the 32-byte Ed25519 seed using HKDF-SHA256 with the raw
16-byte Playbit account secret as input, salt `app.playbit.account-key.v1`
and info `app.playbit.account.signing.v1` (both ASCII without terminator).
Verify under the active account key. Reject wrong, inactive or absent keys
with the same application close 2. One authentication attempt, with a
10-second deadline including stream opening, consumes the challenge. Welcome
binds the account to this peer for this connection. Reconnecting always
requires a fresh challenge. The AP closes the connection with code 5 if admission expires or is revoked.
The client retains its own account key.

### Reconnecting to a shared topic

Home remembers the signed-in account locally. To resume publishing or
fetching, Garden uses its canonical account ID and the topic it wishes to
join. A cached early-data ticket lets the first flight carry the framed
Identify (21 bytes, including its length prefix).

```mermaid
sequenceDiagram
    participant G as Garden
    participant R as Garden AP
    participant D as Account authority
    G->>R: ClientHello + 0-RTT Identify
    R-->>G: Server handshake flight + fresh Challenge
    G->>R: Finished, then Proof + Join in one stream write
    R->>D: Read current public key and status
    D-->>R: Account records
    R-->>G: Welcome (new peer ID), then Snapshot
```

| Path | Client flights through the first Snapshot | Ideal client–AP round trips |
| --- | --- | --- |
| Early Identify accepted | ClientHello + Identify, then Finished + Proof/Join | 2 |
| Cold connection or declined early data | Handshake, Identify, then Proof/Join | 3 |
| Client that waits for Welcome before sending Join | Handshake, Identify, Proof, then Join | 4 |

These counts assume a lossless path without a QUIC Retry or a new DNS lookup.
The database read and endpoint processing add elapsed time within those
flights. The AP also supports clients that send Join after receiving Welcome.

Only the ID-form Identify is replay-safe. An early Identify elicits one
fresh random challenge on that connection. The AP waits for the handshake
before reading the proof or looking up an account. It verifies the signature
and admits the account before processing the queued Join. A TLS ticket
grants transport resumption alone. Each admission still receives a fresh
peer ID, current revocation checks, and a new membership snapshot.
After Welcome, Garden gives the Snapshot its own ten-second read deadline.
IdentifyEmail uses a fresh, fully handshaken connection.

When the AP declines early data, Garden sends Identify on stream 0 after
the handshake. This delivers one Identify to the application. Loss recovery
uses QUIC stream offsets to suppress duplicates. The native provider's
tickets live in bounded memory and are scoped to the server identity, trust
anchor, protocol, and caller's account context. Restarting the provider
starts with a cold connection. [QUIC early data](https://www.rfc-editor.org/rfc/rfc9001.html#section-4.6)

## Membership and routing

A Join atomically enqueues the joining peer's snapshot and adds its
membership. The snapshot excludes self. Its entries are unordered and unique
by peer. Every later presence change and delivery follows it in relay order.
A peer sees Present before the first delivery from that identity. Two
connections for one account have distinct IDs. Leave or disconnect removes
the peer. Left acknowledges removal and delimits the old topic on the
leaving stream. A full room or invalid request ends the session (close 1).

```mermaid
sequenceDiagram
    participant A as Alice
    participant R as Garden AP
    participant B as Bob
    A->>R: Join
    R-->>A: Snapshot (empty)
    B->>R: Join
    R-->>B: Snapshot (Alice)
    R-->>A: Present (Bob)
    A->>R: Send to all
    R-->>B: Delivery from Alice
    R-->>A: Accepted
    B->>R: Send to Alice
    R-->>A: Delivery from Bob
    R-->>B: Accepted
```

Destination zero fans out to every other member. A nonzero destination selects
one other current peer on the sender's topic. Self, absent peers and a full
destination queue yield Unavailable. The AP supplies the sender from the
connection. The send sequence starts at 1 and increases by exactly one per
Send on the connection, including refusals and topic switches. Close before
overflow. Gaps in the observed sequence can be sends to other recipients.
Accepted for a broadcast permits zero recipients and synchronously queues
delivery or evicts a lagging recipient. It never promises receipt or storage.
The sender gets one result per valid Send, in order.

A relay may refuse new connections at capacity (close 4) or disconnect a slow
receiver (close 3). Any close, EOF, reset or timeout is a gap for the
application. Stop applying the old conversation, authenticate again, obtain a
new snapshot and reconcile. Restart loses all membership and queued messages.

## Source-hash envelopes

Let R be the **raw** 32 bytes of the main source hash.

```text
topic = SHA256("garden.ap.source.topic.v1" || 00 || R)
key = HKDF-SHA256(IKM=R, salt="garden.ap.source.key.v1", info=senderPeerID, L=32)
nonce = 00000000 || sequence_u64be
AAD = "garden.ap.envelope.v1" || 00 || topic || senderPeerID || destination || sequence_u64be
body = AES-256-GCM(key, nonce, plaintext, AAD) ciphertext || 16-byte tag
```

The nonce prefix is four zero bytes. A message's identity is the sender peer
ID and sequence. The sender advances the counter once per encryption and
terminates the connection on an uncertain write. Fresh peer IDs separate
sender keys across connections and restarts. The receiver verifies topic,
sender, destination, sequence and tag before consuming up to 16 KiB of
plaintext. Only a root holder can derive the key. All root holders can read
a captured conversation. Peer attribution comes from the authenticated AP.
The relay sees identities, membership, sizes, sequence and timing. Root and
payload bytes stay at the endpoints. The source-hash derivation is for public
source sharing. A private store needs its own invitation secret.

The fixed [v1 examples](testdata/v1.json) include all prefixes, a login
transcript and signature, a join cut, both routes and authenticated ciphertext.
Their [Node generator](testdata/vectors.mjs) runs independently of the Go
client and service.

## Sign in from Home

An email sign-in uses IdentifyEmail (05) in place of Identify. Its body is
the normalized Playbit email (1–254 UTF-8 bytes, folding ASCII A–Z to a–z).
The relay issues
the same Challenge for every well-formed email. The client signs
`"garden.ap.email.v1" || 00 || verified DNS name || 00 || email || 00 || nonce`
with the existing account signing key and sends Proof. On success the ordinary
Welcome is followed by Identity (06), the canonical 16-byte account ID and
1–254 bytes of display name or the confirmed email. Unknown email, wrong key
and expired or missing verifier all receive Denied (07, empty). A stream loss
before both success frames leaves the profile untouched. No topic is joined.

The AP verifies the signed challenge against the current account key. It closes
active sessions with code 5 if the key is revoked, changes, or can no longer be
verified. Reconnecting requires proof of a fresh challenge.
