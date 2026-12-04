# Garden AP wire protocol

Garden uses separate QUIC listeners for source sharing and retained blobs.
Each listener negotiates its protocol by exact ALPN.
Garden clients require the TLS 1.3 group X25519MLKEM768 (`0x11ec`) for
`garden-ap/2`, `garden-blob/2` and `garden-info/1`. A resumed connection
also makes a fresh hybrid exchange. Only a ticket issued under the hybrid
policy can carry an early relay prefix. The advertised public HTTP/3 read
origin negotiates its own key exchange. [RFC 10024](https://datatracker.ietf.org/doc/html/rfc10024#section-4)

## Relay, `garden-ap/2`

Use server-authenticated QUIC v1 with TLS 1.3. The client sends the configured
lowercase ASCII DNS name in SNI and verifies its certificate. The relay
accepts its configured name. Client bidirectional stream 0 carries the session.
A connection has one active topic. Parallel subscriptions use separate connections.

### Frames

A four-byte unsigned big-endian length counts the opcode byte and its body.
Integers below are unsigned big-endian. Numbers in parentheses are byte
widths. Parse fragmented and coalesced frames. Check the opcode, state and
opcode-specific length before allocating. A malformed frame, unexpected
operation or topic mismatch closes the connection with application code 1.

| Opcode | Direction | Operation and body, in wire order |
| --- | --- | --- |
| 0x01 | C → AP | SignIn(email 1–254) |
| 0x02 | AP → C | Challenge(nonce 32) |
| 0x03 | C → AP | Proof(account signature) |
| 0x04 | AP → C | SignedIn(account ID 16, peer ID 16, token 32, display label 1–254) |
| 0x05 | C → AP | Resume(token 32) |
| 0x06 | AP → C | Resumed(peer ID 16) |
| 0x07 | AP → C | Denied() |
| 0x08 | AP → C | Token(token 32), after a fresh account check |
| 0x10 | C → AP | Join(topic 32) |
| 0x11 | AP → C | Joined(topic 32, zero or more member records) |
| 0x12 | AP → C | Presence(topic 32, one member record) |
| 0x14 | C → AP | Leave(topic 32) |
| 0x15 | AP → C | Left(topic 32) |
| 0x20 | C → AP | Send(topic 32, destination 16, sequence 8, ciphertext, GCM tag 16) |
| 0x21 | AP → C | Message(topic 32, sender peer ID 16, destination 16, sequence 8, ciphertext, GCM tag 16) |
| 0x22 | AP → C | Accepted(sequence 8) |
| 0x23 | AP → C | Unavailable(sequence 8) |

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
SignedIn gives Home the canonical account ID, display label, a fresh random
nonzero peer ID and a resume token. Only a complete success reply confirms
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
The relay transcript above includes the normalized email. The blob
transcript below includes the canonical binary account ID. Each includes
the verified server name and its fresh nonce. In a PROOF frame the size
prefix is 65 or 3,375 bytes including the opcode.

Generate an independent 32-byte ML-DSA seed at enrollment. Recover the
canonical account ID and both signing keys from the authenticated account
credential before issuing a dual proof. Verify both signatures against
the full stored verifier, including its suite byte. An unknown encoding,
incomplete proof or suite mismatch denies admission. A change to either
key invalidates outstanding admission under the existing deadline.
The sign-in reply must match the enrolled canonical account ID.
[Deterministic relay and blob examples](testdata/account-proof-v1.json)

Both guest providers expose the same connection and stream operations to
the AP cell. Neither exposes a TLS exporter. A server Challenge supplies
freshness using that existing interface.
[C caller ABI](../cell/quic.h) · [G caller bindings](../src/std/quic.g) ·
[C provider](../apps/quic.c) · [G provider](../src/sys/quic.g)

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

With a valid token and a TLS early-data ticket, the first flight can carry
Resume and, optionally, one Join. The two framed requests together are 74
bytes, within the providers' 256-byte prefix. These are the only permitted
early operations, in that order. Stage the request privately. After the
server verifies the client Finished, revalidate the token and its expiry,
assign a fresh peer ID, send Resumed and process the staged Join exactly
once on this connection. Early bytes alone cannot publish presence, consume
a token, route a message or produce an authenticated reply. A replay that
never finishes the handshake has no observable room effects.

```mermaid
sequenceDiagram
    participant C as Garden
    participant R as Relay
    participant P as Other topic members
    C->>R: ClientHello + early Resume and Join
    R-->>C: Server handshake flight
    C->>R: Finished
    R-->>C: Resumed, Joined(topic, members)
    R-->>P: Presence(topic, joining member)
```

The token also works after a full handshake. The native G provider delivers
the prefix in 1-RTT when early data is declined. The temporary C provider
always sends the prefix after verification. Let the provider deliver the
prefix once. On terminal Denied, discard the rejected token and sign in on
a fresh connection. A successful reconnect always starts a new sequence and
needs a fresh membership view. Any gap requires application reconciliation.
[Provider behavior](../docs/quic.md#caller-contract) ·
[QUIC early-data replay](https://www.rfc-editor.org/rfc/rfc9001.html#section-9.2)

### Topic membership

A member record is exactly `peerID[16] || accountID[16] || state_u8`.
State 1 means present and 0 means absent. Reject other values.
Joined and Presence use the same record. Joined carries the topic once for
its entire list. Its length is exactly `33 + 33 × memberCount`, including
the opcode. An empty room returns Joined with just the topic.

Join is valid while outside a topic. In one ordered relay operation, capture
the other current members and add the joining peer. Send Joined with those
members, unordered, unique by peer ID and all present. Existing members
receive Presence with the joining member's record. Two connections for one
account have different peer IDs. Queue Joined before subsequent events for
that subscriber. Introduce a sender via Joined or Presence before its first
Message. Only members of this topic observe its presence changes.

Leave names the active topic. Remove the peer, publish its absent record to
the remaining members, and send Left to the departing peer after its last
frame for that membership. Disconnect also removes the peer. Wait for Left
before joining again, even when rejoining the same topic. A room admits up to 32 peers, so Joined carries at most 31 other
members. A full room closes with code 1. A relay at connection capacity
closes with code 4.

### Messages and streaming fan-out

Expect most pub/sub payloads to be under 100 bytes. A live update can
occasionally carry a few megabytes inline, for example when the update is
a complete structured document. For bulk data, store the object in the
global blob store and publish its 32-byte Blob ID. Once the publisher has
a retention receipt, subscribers can fetch the object independently, even
after the publisher goes offline. [Retained blob protocol](#retained-blobs-over-garden-blob2)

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
including refused sends and across topic switches. Close before sequence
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
drop untouched reservations and terminate sessions whose writers have already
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

Fresh peer IDs separate keys across sessions.
All holders of R can read captured envelopes. Sender attribution comes from
the relay. For a selected account store, the transport secret is the HKDF
input and `garden.store.envelope.v1` is the salt. The receiver requires
unicast from its one admitted peer. [Store secret, topic and admission](../docs/sharing.md#select-the-replica-and-find-the-peer)

QUIC v1 encrypts and authenticates packets carrying STREAM data. There is
no per-stream plaintext mode. The relay removes incoming QUIC protection
while the application envelope stays encrypted. With N members including
the sender, a broadcast has N−1 outgoing connections, each with its own
packet keys, packet numbers and loss recovery. The relay can reuse the
envelope bytes across all of them. Each outgoing QUIC packet still needs
protection for its destination. Linux `io_uring` zero-copy sends can avoid
a user-to-kernel copy of a finished UDP buffer where supported. Reuse that
buffer only after its completion notification. This optimization is local
to a transport implementation.
[QUIC packet protection](https://www.rfc-editor.org/rfc/rfc9001.html#section-5) ·
[Linux zero-copy sends](https://man7.org/linux/man-pages/man3/io_uring_prep_send_zc.3.html)

The [wire vectors](testdata/v2.json) include complete frames, the login
transcript, both envelope routes and a multi-megabyte example. The
[Node generator](testdata/vectors.mjs) is independent of the Go and G codecs.

### Sign in from Home

The AP verifies the signed challenge against the current account key. It closes
active sessions with code 5 if the key is revoked, changes, or can no longer be
verified. Reconnect with a valid resume token. Without one, or after Denied,
open a fresh connection and sign a new challenge.


## Retained blobs over `garden-blob/2`

A dedicated listener negotiates `garden-blob/2` over fully handshaken,
server-authenticated QUIC. One bidirectional stream 0 carries one operation.
It uses the frame prefix and TLS name checks above. The first frame is GET or Identify by account ID. For PUT the client uses its enrolled account credential and the transcript
 `"garden.blob.login.v2" || 00 || verified DNS name || 00 || account ID || nonce`.
The provider verifies this blob-specific transcript before sending Welcome.
Email sign-in belongs to the relay. Account expiry and rechecks cover this connection.
A first-frame PUT receives Denied. A reader supplies only the 32-byte Blob ID.

| Opcode | Direction | Body |
| --- | --- | --- |
| 01 Identify | C → P | 16-byte account ID |
| 02 Challenge | P → C | fresh 32-byte nonce |
| 03 Proof | C → P | Account signature for the blob challenge |
| 04 Welcome | P → C | 16-byte peer ID |
| 07 Denied | P → C | empty |
| 30 GET | C → P | Blob ID |
| 31 PUT | C → P after Welcome | Blob ID, canonical 64-byte descriptor |
| 32 OFFSET | P → C | next payload byte offset, unsigned 64-bit big-endian |
| 34 COMMIT | C → P | empty |
| 35 RETAINED | P → C | verified and durably retained Blob ID |
| 36 DESCRIPTOR | P → C | canonical descriptor |
| 37 END | P → C | Blob ID |
| 38 MISSING, 39 INTEGRITY, 3a FULL, 3b BUSY | P → C | empty, terminal |

Opcodes are hexadecimal. The descriptor retains its canonical little-endian
fields. A PUT sends exactly length minus OFFSET raw bytes and then a framed COMMIT.
A GET receives exactly length raw bytes after DESCRIPTOR and then a framed END.
An empty body has no intervening bytes. OFFSET resumes a PUT on a new connection.
GET has no range operation. The provider knows the ID, descriptor, cleartext
bytes and upload account. Namespace information stays with the filesystem.
[Descriptor layout and vectors](../docs/store.md#private-records-and-local-blobs)

```mermaid
sequenceDiagram
    participant U as Signed-in Garden
    participant P as Provider
    participant D as Public HTTPS origin
    participant R as Signed-out Garden
    U->>U: Seal local copy
    U->>P: Identify, fresh proof, then PUT(id, descriptor)
    P-->>U: OFFSET of the resumable prefix
    U->>P: Remaining raw payload bytes
    Note over P,D: Bucket providers stream private multipart parts and checkpoint progress
    U->>P: COMMIT
    P->>P: Verify exact length and whole SHA-256, recheck admission
    P->>D: Publish payload by digest, then descriptor by ID
    P->>D: Check descriptor and payload through advertised base
    P-->>U: RETAINED(id)
    U->>U: Record receipt
    R->>P: Discover HTTPS base over garden-info/1
    P-->>R: Read base
    Note over P,R: Reader caches base and AP can stop
    R->>D: GET descriptor by Base58 ID over HTTP/3
    R->>D: GET payload by Base58 digest over HTTP/3
    R->>R: Verify ID, length and digest before local seal
```

**Discovery.** A provider configured for public reads also offers
`garden-info/1` on its blob listener. Verify the AP certificate and use
the first client-initiated bidirectional stream after the handshake.
A request is `00 00 00 01 01`. The reply uses the same big-endian
four-byte length prefix, opcode `02`, and 1–1024 ASCII bytes holding the
absolute HTTPS base. The length includes the opcode. Discovery requires
no account proof. The read origin requires a DNS hostname covered by the
origin certificate. IP literals are unsupported. Cache the last verified
base by AP name, blob port and trust anchor. Garden source-sharing requests carry a payload digest and
size. The recipient uses its configured provider's advertised base.

**Anonymous reads.** Append a slash and the Garden Base58 encoding of the
full 32-byte digest to the base, preserving its path prefix. Native clients
use HTTP/3 and verify the origin's TLS name. Request the identity encoding.
A Blob ID addresses the 64-byte canonical descriptor. Verify its magic
and SHA-256, then fetch the payload under the descriptor's digest from the
same base. Check its exact length and hash before sealing with the original
timestamps. A client that already knows the payload digest can fetch it
directly. The object namespace contains only complete, verified bytes.

**Durable publication.** Resume a matching PUT from its reported OFFSET.
A retry may start at a smaller offset, including zero. A bucket-backed AP
hashes the incoming bytes as it uploads each private multipart part. After
the bucket accepts a part, the AP saves its ETag, end offset and running
SHA-256 state together. A restart resumes at that boundary. At COMMIT the
AP checks the whole SHA-256, including the saved prefix, and the length.
A disk-backed AP can rehash its private staging file at COMMIT. Publish the payload
before the descriptor. Confirm both are available through the advertised
base before replying RETAINED. A retry after a lost receipt returns the same
ID. The rollout retains anonymous `garden-blob/2` GET for existing clients.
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
release its upload pin. Other local obligations still hold. Step 1 retains
sealed records permanently, so this fixture releases the logical pin and
leaves physical reclamation to the local filesystem owner. The remote copy
remains independently fetchable while the publisher is offline.
