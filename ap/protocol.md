# Garden AP wire protocol

## AP session, `garden-ap/3`

A Garden instance initiates one server-authenticated QUIC v1 connection to
the AP on UDP 443, sends the configured DNS name in SNI and verifies its
certificate. Negotiate TLS 1.3 with X25519MLKEM768 (`0x11ec`) on every AP
connection, including resumption. The public HTTP/3 read origin negotiates
its own key exchange. [Hybrid TLS group](https://www.rfc-editor.org/rfc/rfc10024#section-4)

Client bidirectional stream 0 carries account admission and renewal. After
admission the client opens a bidirectional stream per topic, upload or
service conversation. Its first frame is Join, PUT or
[OpenService](#service-streams). Each can finish independently.
Closing stream 0 ends the authenticated session and all its streams.

The [relay](https://github.com/playbit/garden-ap/pull/18) grants up to 128
concurrent client-initiated bidirectional streams per connection, including
stream 0. Only stream 0 has a fixed assignment. A client must respect the
stream credit advertised by its peer. An older relay may grant fewer streams.

With at least five streams of credit the native guest can keep discovery,
its selected store and Source joined while a retained upload waits for
bytes. It opens more within the relay's credit and [its own
limits](../docs/quic.md#stream-capacity).

### Frames

A four-byte unsigned big-endian length counts the opcode byte and its body.
Integers below are unsigned big-endian. Numbers in parentheses are byte
widths. Parse fragmented and coalesced frames. Check the opcode, state and
opcode-specific length before allocating. Reject malformed frames, unexpected operations and topic mismatches on the
affected stream. Failure of the control stream closes the session.

| Opcode | Direction | Operation and body, in wire order |
| --- | --- | --- |
| 0x01 | C → AP | SignIn(offered features 4, email 1–254) |
| 0x02 | AP → C | Challenge(nonce 32) |
| 0x03 | C → AP | Proof(account signature, 64 or 3,374 bytes) |
| 0x04 | AP → C | SignedIn(enabled features 4, account ID 16, token 32, display label 1–254) |
| 0x05 | C → AP | Resume(offered features 4, token 32) |
| 0x06 | AP → C | Resumed(enabled features 4) |
| 0x07 | AP → C | Denied() |
| 0x08 | AP → C | Token(token 32), after a fresh account check |
| 0x09 | AP → C | Incompatible(required features 4) |
| 0x10 | C → AP | Join(topic 32) |
| 0x11 | AP → C | Joined(topic 32, own peer ID 16, zero or more member records) |
| 0x12 | AP → C | Presence(topic 32, one member record) |
| 0x14 | C → AP | Leave(topic 32) |
| 0x15 | AP → C | Left(topic 32) |
| 0x20 | C → AP | Send(topic 32, destination 16, sequence 8, ciphertext, GCM tag 16) |
| 0x21 | AP → C | Message(topic 32, sender peer ID 16, destination 16, sequence 8, ciphertext, GCM tag 16) |
| 0x22 | AP → C | Accepted(sequence 8) |
| 0x23 | AP → C | Unavailable(sequence 8) |
| 0x40 | C → AP | OpenService(name 1–64) |
| 0x41 | AP → C | ServiceOpened() |
| 0x42 | AP → C | ServiceUnavailable() |
| 0x43 | AP → C | ServiceDenied() |
| 0x44 | AP → C | ServiceBusy() |

Feature masks are unsigned 32-bit big-endian integers. Zero implements the
whole baseline described here. Offer features again on Resume. Ignore unknown
offered bits. The enabled mask is the intersection of offered and supported
features. If any required feature is missing, return Incompatible and end
admission. A feature never grants account privileges.

### Service streams

A service is a program the AP is configured to reach, named for its
protocol and version, such as `playbit.host/1`. Feature bit 0
(`0x00000001`) enables them. Without it, leave sign-in and the baseline
operations alone and report the service unavailable locally. An AP with
no configured service does not enable the feature.

After admission a client opens a fresh bidirectional stream with
OpenService and waits for the answer before sending anything else.
ServiceOpened hands both directions to the service: what follows is its
bytes, without AP frames. The other three answers end the stream.

| Answer | Meaning |
| --- | --- |
| ServiceUnavailable | The AP has no such service, could not reach it or got no valid answer within five seconds |
| ServiceDenied | The service refuses this account |
| ServiceBusy | The service, or the AP's own stream limit, has no room now |

The name is an exact match against the configured names. It never
selects a network destination. Reset only this stream with code 1 when
the request is malformed or the feature was not negotiated. Service
streams never open in early data.

```mermaid
sequenceDiagram
    participant G as Signed-in Garden
    participant A as AP
    participant S as Configured service
    G->>A: OpenService(playbit.host/1) on a new stream
    A->>S: connect, 01 and account ID
    S-->>A: 41
    A-->>G: ServiceOpened
    G->>A: Service bytes
    A->>S: Forward with backpressure
    S-->>A: Reply bytes
    A-->>G: Forward with backpressure
    Note over A,S: The admission ends: the AP closes this connection
```

Either direction can end alone. A client FIN reaches the service as the
end of its input while the reply continues, and the reverse. A client
reset closes the service's connection. The AP resets the stream with
code 3 when bytes may have been lost, for example when the service dies
with input unread. A service that leaves a 16 KiB block of input waiting
for five seconds loses the stream the same way, because those bytes hold
credit the account's other streams share.

A client may read as slowly as it likes. Unread replies hold the
connection's receive credit. A client must size its connection window so
that it keeps granting credit to its other streams while every open
service stream is unread. After the reply ends, end the request too. The
stream keeps its place until both have ended.

A service authorizes its own operations. Losing the stream says nothing
about an operation the service accepted: a client reconnects, opens again
and asks. There is no general RPC envelope, service catalog or feature
bit per service.

#### The service's side

The AP connects to the service's Unix stream socket once per opened
stream. Permission to use the socket is the trust boundary, so keep it
between the AP and the service alone.

```text
AP to service   01 || canonical account ID (16) || the client's bytes
service to AP   41, 42, 43 or 44 || the reply's bytes, after 41 only
```

The one-byte answers are the opcodes above. The account is the one this
connection was admitted as. The sign-in proof and resume token stay in
the AP. The connection lives no longer than the admission: sign-out,
expiry, a replaced key, revocation and loss of the QUIC connection all
close it. A service must see that its connection is still open before it
starts an operation with an effect.

A service that answers before the request ends must end its reply, then
read and discard input until it ends. Closing or stalling with input
unread can lose the reply.

### Email sign-in

On a verified handshake, send the Playbit email as UTF-8, folding ASCII A–Z
to a–z. Every well-formed email gets the same Challenge shape. Generate a
fresh random nonce, bound to one proof on this connection. The client signs
the following transcript according to its enrolled credential. Labels are ASCII,
and `00` is one zero byte.

```text
"garden.ap.email.v2" || 00 || verified DNS name || 00 || normalized email || 00 || nonce
```

Derive the 32-byte Ed25519 seed with HKDF-SHA256 from the raw 16-byte
Playbit account secret, salt `app.playbit.account-key.v1` and info
`app.playbit.account.signing.v1`. Both labels are ASCII without terminators.
Apply the [account authority checks](#sign-in-from-home). Allow one
admission attempt within ten seconds of connection arrival. On success,
SignedIn gives Home the canonical account ID, display label and a resume token. Only a complete success reply confirms
the identity. Unknown email, bad proof and failed account checks yield the
same terminal Denied reply. Wait for SignedIn before joining.

#### Account proof suites

The account authority selects the suite by storing one complete public
credential. A 32-byte public key selects the existing Ed25519 proof over
the protocol transcript. Its signature is 64 bytes. An enrolled dual
credential selects the following fixed-width encoding. All fields are raw
bytes. The ASCII domain is `garden.ap.account-proof.v1`.

```text
verifier  = 01 || Ed25519 public key (32) || ML-DSA-65 public key (1952)
digest    = SHA-256(domain || 00 || canonical account ID (16) || verifier || transcript)
proof     = 01 || Ed25519 signature (64) || ML-DSA-65 signature (3309)
```

Both signatures cover the same 32-byte digest. ML-DSA-65 uses FIPS 204
pure mode with the domain as its context, without a terminating zero.
The shared control stream uses the email transcript above, which includes
the verified server name and its fresh nonce. In a PROOF frame the size
prefix is 65 or 3,375 bytes including the opcode.

Generate an independent 32-byte ML-DSA seed at enrollment. Recover the
canonical account ID and both signing keys from the authenticated account
credential before issuing a dual proof. Verify both signatures against
the full stored verifier, including its suite byte. An unknown encoding,
incomplete proof or suite mismatch denies admission. A change to either
key invalidates outstanding admission under the existing deadline.
The sign-in reply must match the enrolled canonical account ID.
[Deterministic account proof](testdata/account-proof-v1.json)

The AP cell uses authenticated QUIC connections and streams. A server
Challenge supplies freshness without a TLS exporter.
[C caller ABI](../cell/quic.h) · [G caller bindings](../src/std/quic.g) ·
[Guest provider](../src/sys/quic.g)

### Token lifetime and reconnect

A token is 32 cryptographically random bytes. Treat it as a bearer credential.
Scope cached tokens and QUIC tickets to the AP identity, trust anchor, ALPN
and local account. Signing out clears the client's resumption credentials.
A token can expire, be evicted or become invalid when the AP restarts.

The grant expires at the earlier of the account admission deadline or 60
seconds from the start of the last successful account check. Resume never
extends that deadline. A missing, expired or invalid token gets terminal
Denied. For live sessions, recheck at 45 seconds from the start of the previous
check. A fresh account check may renew a live session and issue a replacement
Token. Earlier tokens retain their original expiry. Clients keep the most
recent token for the account and AP. A revoked account,
replaced key, expired grant or failed recheck closes affected sessions with
code 5. After Denied, a client can try a fresh email proof.

With a valid token and an eligible hybrid TLS ticket, the first flight can
carry one 41-byte Resume frame on stream 0. Its four-byte length is 37.
Only this frame is eligible for 0-RTT. Revalidate the token and its expiry
after verifying the client Finished. An early flight alone cannot consume a
token, create membership, start an upload or send an authenticated reply.
The client must wait for SignedIn or Resumed before opening any operation
stream. The AP must wait for both Finished and successful admission before
dispatching operations. QUIC can buffer bytes on other streams while this
check runs. Buffered bytes confer no authority.

```mermaid
sequenceDiagram
    participant C as Garden
    participant R as AP
    C->>R: ClientHello and early Resume on stream 0
    R-->>C: Server handshake flight
    C->>R: Finished
    R-->>C: Resumed on stream 0
    C->>R: Join on a new topic stream
    R-->>C: Joined with own sender ID and current members
```

The token also works after a full handshake. The native G provider delivers
the prefix in 1-RTT when early data is declined. Let the provider deliver
the prefix once. On terminal Denied, discard the rejected token and sign in on
a fresh connection. A successful reconnect always starts a new sequence and
needs a fresh membership view. Any gap requires application reconciliation.
[Provider behavior](../docs/quic.md#caller-contract) ·
[QUIC early-data replay](https://www.rfc-editor.org/rfc/rfc9001.html#section-9.2)

### Topic membership

A member record is exactly `peerID[16] || accountID[16] || state_u8`.
State 1 means present and 0 means absent. Reject other values.
Joined and Presence use the same record. Joined carries the topic once for
its entire list, followed by the joining member’s freshly assigned nonzero peer ID.
Its length is `49 + 33 × memberCount`, including the opcode. An empty room returns
the topic and own peer ID.

Join is valid while outside a topic. In one ordered relay operation, capture
the other current members and add the joining peer. Send Joined with those
members, unordered, unique by peer ID and all present. Existing members
receive Presence with the joining member's record. Each new membership receives a distinct peer ID, including a rejoin on the same connection. Queue Joined before subsequent events for
that subscriber. Introduce a sender via Joined or Presence before its first
Message. Only members of this topic observe its presence changes.

Leave names the active topic. Remove the peer, publish its absent record to
the remaining members, and send Left to the departing peer after its last
frame for that membership. Ending the stream also removes the peer. Open a
new stream for a new membership, including a rejoin of the same topic. A room admits up to 32 peers, so Joined carries at most 31 other
members. A full room closes with code 1. A relay at connection capacity
closes with code 4.

### Messages and streaming fan-out

Expect most pub/sub payloads to be under 100 bytes. A live update can
occasionally carry a few megabytes inline, for example when the update is
a complete structured document. For bulk data, store the object in the
global blob store and publish its 32-byte Blob ID. Once the publisher has
a retention receipt, subscribers can fetch the object independently, even
after the publisher goes offline. [Retained blob protocol](#retained-blobs)

One logical message occupies one Send frame and one Message frame per
recipient. Write the length prefix and routing fields once, followed by the
ciphertext and one 16-byte tag. An empty message still carries the tag.
QUIC delivers an ordered byte stream. Any field, including the tag, can
straddle reads. The sender, relay and receiver can each choose their own
I/O buffer size. [QUIC stream semantics](https://www.rfc-editor.org/rfc/rfc9000.html#section-2.2)

Let `total` be the plaintext length, also the ciphertext length. Derive it
from the frame prefix. Send has length `73 + total`. Message has length
`89 + total` because the AP adds the authenticated sender's 16-byte peer ID.
Both must fit in u32. The common payload range is **0 through 4,294,967,206
bytes** (`UINT32_MAX − 89`). Reject a Send outside this range before routing.
Check the minimum length before subtraction and do frame-size arithmetic in
u64, including the four-byte prefix when counting bytes on the stream.

The sender starts its u64 sequence at 1 and increments it once per Send,
including refused sends on that membership. Close before sequence
wrap or after an uncertain write. The sender/sequence pair identifies the
message, supplies the nonce and correlates the send result. Gaps at a
receiver can be sends to other peers.

After checking the Send header, the relay captures its recipients and reserves
the Message's place on their streams in one ordered relay operation. Destination
zero selects all other current members. A nonzero destination selects one
other peer in the topic. Later joins, including rejoins by the same peer,
receive none of this message. For each selected writer, emit the Message
header and forward exactly `total + 16` envelope bytes as they arrive.
Finish the frame before writing any later message, presence change or
control reply on that stream.

Bound queued bytes per recipient and use QUIC flow control when a forwarding
budget is exhausted. At most eight frames may be queued after the active
frame for a recipient. A recipient that stalls an active write for five
seconds closes with code 3. A wait for bytes from the sender is separate
from this deadline.

Refuse a unicast to self, an absent peer or a full destination queue with
Unavailable. For broadcast, evict a recipient with a full queue and continue
for the others. Drain even a refused Send through its tag before parsing
another frame. Once a Message has begun on an output stream, either finish
it or terminate that stream. For example, if the sender disconnects mid-body,
drop untouched reservations and terminate membership streams whose writers have already
started that incomplete frame. A later Presence or Left cannot interrupt its
body. A recipient requesting Leave gets Left after any Message already in
progress for that membership.

Return one result per complete Send in sequence order. A unicast that loses
its recipient before the relay queues the complete frame gets Unavailable.
Accepted means the relay queued the complete Message for the remaining
recipients. A broadcast can succeed with none. A relay restart loses
membership and queued bytes.

### Source-hash envelope and QUIC packet protection

Let R be the raw 32-byte main source hash. Source topics and signing keys
keep their existing derivations. Use the following bytes for v2 messages.

```text
topic = SHA256("garden.ap.source.topic.v1" || 00 || R)
key = HKDF-SHA256(IKM=R, salt="garden.ap.source.key.v2", info=senderPeerID, L=32)
nonce = 00000000 || sequence_u64be
AAD = "garden.ap.envelope.v2" || 00 || topic || senderPeerID || destination || sequence_u64be || total_u32be
ciphertext, tag = AES-256-GCM(key, nonce, plaintext, AAD)
```

The nonce starts with four zero bytes. Use one GCM context for the message.
The sender supplies the AAD, encrypts successive input bytes, writes the
ciphertext as it becomes available, then appends the final tag. The relay
only reads the routing fields and copies the envelope. The receiver checks
the topic, sender and destination (self or zero), then incrementally decrypts
the declared ciphertext into private staging, such as a temporary file.
Publish the staged result only after verifying the final tag. Discard it
on truncation or tag failure. Neither endpoint needs a message-sized RAM
buffer. An endpoint using a one-shot AEAD API needs an incremental GCM
implementation to support this path. [AES-GCM](https://csrc.nist.gov/pubs/sp/800/38/d/final)

Fresh peer IDs separate keys across memberships.
All holders of R can read captured envelopes. Sender attribution comes from
the relay. For a selected account store, the transport secret is the HKDF
input and `garden.store.envelope.v1` is the salt. The receiver requires
unicast from its one admitted peer. [Store secret, topic and admission](../docs/sharing.md#select-the-replica-and-find-the-peer)

QUIC v1 encrypts and authenticates packets carrying STREAM data. There is
no per-stream plaintext mode. The relay removes incoming QUIC protection
while the application envelope stays encrypted. With N members including
the sender, a broadcast writes to N−1 other membership streams. Each destination
connection has its own packet keys, packet numbers and loss recovery. The relay can reuse the
envelope bytes across all of them. Each outgoing QUIC packet still needs
protection for its destination. Linux `io_uring` zero-copy sends can avoid
a user-to-kernel copy of a finished UDP buffer where supported. Reuse that
buffer only after its completion notification. This optimization is local
to a transport implementation.
[QUIC packet protection](https://www.rfc-editor.org/rfc/rfc9001.html#section-5) ·
[Linux zero-copy sends](https://man7.org/linux/man-pages/man3/io_uring_prep_send_zc.3.html)

The [wire vectors](testdata/v3.json) include complete frames, the login
transcript, both envelope routes and a multi-megabyte example. The
[Node generator](testdata/vectors.mjs) is independent of the Go and G codecs.

### Sign in from Home

The AP verifies the signed challenge against the current account key. It closes
active sessions with code 5 if the key is revoked, changes, or can no longer be
verified. Reconnect with a valid resume token. Without one, or after Denied,
open a fresh connection and sign a new challenge.


## Retained blobs

A signed-in client opens a stream and sends PUT. The AP uses the session's
account and rechecks admission before publication. A reset releases this
operation. Other uploads and memberships on the connection keep their own
stream state. Readers need only a Blob ID and the profile’s HTTPS origin.

| Opcode (hex) | Direction | Body |
| --- | --- | --- |
| 31 PUT | C → AP | Blob ID, canonical 64-byte descriptor |
| 32 OFFSET | AP → C | Next payload byte offset, unsigned 64-bit big-endian |
| 34 COMMIT | C → AP | Empty |
| 35 RETAINED | AP → C | Verified and durably retained Blob ID |
| 39 INTEGRITY, 3a FULL, 3b BUSY | AP → C | Empty, terminal |

After OFFSET, send exactly the remaining payload bytes, then the framed
COMMIT. An empty payload has no intervening bytes. The descriptor retains its
canonical little-endian fields. Repeat PUT on a fresh stream after interruption.
[Descriptor layout and vectors](../docs/store.md#private-records-and-local-blobs)

```mermaid
sequenceDiagram
    participant U as Signed-in Garden
    participant A as AP on UDP 443
    participant B as Storage
    participant D as HTTP/3 CDN
    participant R as Signed-out Garden
    U->>A: PUT on new stream of existing session
    A-->>U: Durable OFFSET
    U->>A: Remaining payload and COMMIT
    A->>B: Publish verified payload then descriptor
    A->>D: Check descriptor and payload availability
    A-->>U: RETAINED with Blob ID
    R->>D: GET descriptor by Blob ID
    R->>D: GET payload by digest
    R->>R: Verify descriptor, length and digest, then seal
```

The public profile configures `https://blob.garden`. Self-hosted and fixture
profiles supply their own HTTPS origin and trust anchor. Both signed-in and
signed-out readers can fetch on first launch while the AP is offline.

**Anonymous reads.** Append a slash and the Garden Base58 encoding of the
full 32-byte digest to the base, preserving its path prefix. Native clients
use HTTP/3 and verify the origin's TLS name. Request the identity encoding.
A Blob ID addresses the 64-byte canonical descriptor. Verify its magic
and SHA-256, then fetch the payload under the descriptor's digest from the
same base. Check its exact length and hash before sealing with the original
timestamps. A client that already knows the payload digest can fetch it
directly. The object namespace contains only complete, verified bytes.

For a public range export the publisher divides the payload into 2 MiB
chunks. It publishes the chunks, the ordered manifest, then the v2
descriptor, waiting for RETAINED on each PUT. Each PUT carries an ordinary
zero-time v1 descriptor for the object being uploaded. The raw object's
digest addresses its bytes at the same anonymous GET endpoint. The publisher
returns the digest of the raw v2 descriptor as the range ID. Readers obtain
this ID from their caller and authenticate each link before reading bytes.
[Range descriptor and manifest](../docs/store.md#public-range-descriptor-v2)

**Durable publication.** Resume a matching PUT from its reported OFFSET.
A retry may start at a smaller offset, including zero. A bucket-backed AP
hashes the incoming bytes as it uploads each private multipart part. After
the bucket accepts a part, the AP saves its ETag, end offset and running
SHA-256 state together. A restart resumes at that boundary. At COMMIT the
AP checks the whole SHA-256, including the saved prefix, and the length.
A disk-backed AP can rehash its private staging file at COMMIT. Publish the payload
before the descriptor. Confirm both are available through the configured
base before replying RETAINED. A retry after a lost receipt returns the same
ID. RETAINED carries no read URL. A guest records a reacquisition origin
only after verifying the descriptor and payload there.
The descriptor has a 64-bit payload length. A provider can return FULL when
storage is exhausted or BUSY when competing work prevents admission. If the
connection closes before RETAINED, a later PUT can reuse the provider's
durable prefix or recover its receipt. The guest applies
network idle deadlines and allows a responding provider time to verify and
commit a large object. The upload requires continued account authorization.

After a restart the filesystem waits for a new export request. Repeating
the export can resume from the provider's OFFSET. The Garden reboot
fixture tracks one job, bound to the ID, account, provider TLS
name, port and trust anchor. It seals the bytes first and synchronously
commits the pending job before connecting. Unlocking the same account on
reboot reopens the local pin and retries. Only a matching RETAINED over
that authenticated stream permits the uploader to commit the receipt and
release its upload pin. Other local obligations still hold. The filesystem
can retire an unheld public cache record under disk pressure. It keeps the
Blob ID and verified read base, and can fetch both objects while the
publisher and AP are offline. [Local retention](../docs/file_system.md#sharing-and-retention)
