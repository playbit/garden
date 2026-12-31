# Garden AP client

The milestone 13 source owner and the `sys.ap` client share one conversation at a time.
The source owner keeps the graph, verified cache and pins. The AP cell
selects peers, and authenticates and encrypts messages. The
[vault](../docs/vault.md) keeps the Playbit account key and signs the AP
cell's proofs. The AP cell speaks [garden-ap/3](protocol.md) over the
[QUIC cell's public stream interface](../docs/quic.md).

The publisher reserves one requester at a time. If the requester stays
on the topic but sends no WANT within 30 seconds of the last OFFER batch,
the next GET can take its place. A late WANT from the old requester is
ignored. The deadline does not cover sending the inventory or the PACKs.

```mermaid
flowchart LR
  M[Mac runner] -->|Device secret| V[Vault cell]
  I[Initramfs] -->|Amazon Root CA 4| A[Garden AP cell]
  D[DHCP resolver] <-->|DNS| Q[QUIC cell]
  V <-->|Proofs and identity| A
  S[Source owner and Pong codec] <-->|Local Channel| A
  F[Filesystem] <-->|Retained PUT or read| A
  A <-->|Connections and streams| Q[QUIC cell]
  Q <-->|One authenticated connection over UDP 443| R[Garden AP server]
  Q <-->|Signed-out HTTP/3 reads| CDN[blob.garden]
  R -->|Payload then descriptor| B[Private bucket]
  CDN -->|Read on cache miss| B
  R <-->|Directed envelopes| P[Other Garden]
```

## Run two Gardens

Build Garden and its tests with `gmake full`. The AP integration tests take a standalone test
peer in `GARDEN_AP_FIXTURE`. It supplies disposable accounts and lets the
harness interrupt and resume the connection. The PQC acceptance reads
the negotiated TLS group and which connection owns each topic stream.
Build the fixture from the garden-ap revision paired with this Garden build.

```sh
mkdir -p _build
go test -c -o _build/ap-fixture .
export GARDEN_AP_FIXTURE="$PWD/_build/ap-fixture"
```

Back in the Garden checkout, run the acceptance with the Mac's IPv4 address on the
interface reachable by VZ NAT and OpenSSL 3. Each run starts a test AP
with fresh identities and an ephemeral port, and creates two named stores.

```sh
OPENSSL=/opt/homebrew/opt/openssl@3/bin/openssl \
  python3 tools/sharing/test-ap.py --host "$(ipconfig getifaddr en0)"
```

For the milestone 3 dual-account and server-identity checks, build the Go 1.27.4 fixture from
[garden-ap PR 7](https://github.com/playbit/garden-ap/pull/7). Run both guest
workloads with an OpenSSL that supports ML-DSA and seed-only key output
(tested with 3.6.4).

```sh
export OPENSSL=/opt/homebrew/opt/openssl@3/bin/openssl
host=$(ipconfig getifaddr en0)
python3 tools/sharing/test-ap.py --host "$host" --pq-server --dual
python3 tests/blob-transfer.py --host "$host" --pq-server --dual
```

`--pq-server` gives the Go AP an ephemeral ML-DSA-65 TLS certificate and
provisions its public key as the native guest’s trust anchor. The fixture
requests seed-only PKCS#8 output because Go’s loader rejects an ML-DSA
private key containing both its seed and its expanded form. `--dual`
independently selects the account proof used for sign-in and blob upload.

Garden’s AP client defaults to `ap.playbit.garden:443`. It requests Amazon
Root CA 4 (P-384) from the initramfs blob catalog. It anchors both the AP
and the blob.garden read origin. The QUIC provider resolves the
hostname with the DNS server from the guest's DHCP lease and checks the
server's certificate chain and hostname. The AP client signs that same name
in the account challenge. Home and the vault start offline. Once the network
is available, a new sign-in can resolve and connect in the running Garden.

For headless enrollment or a custom relay, boot a named instance with
`apsetup=1`. Init gives its gateway a send-only Channel to the AP client.
The profile tool sends provisioning records on the local agent socket.
The QUIC cell holds UDP and the vault cell holds the unlock port.

```sh
_build/garden boot -n alice offscreen=1 service=0 gateway=0 source=1 quic=2 gardenap=3 apsetup=1 vault=4 \
  _build/apps/gateway.g.bin _build/apps/source.bin _build/apps/quicprovider.g.bin _build/apps/gardenap.g.bin \
  _build/apps/vault.g.bin
node host/macos/profile.mjs _build/alice.sock \
  "$PRIVATE_DIR/alice.secret" "$ACCOUNT_ID_HEX" "$PRIVATE_SEED_FILE" "$EMAIL"
```

A custom relay takes four additional arguments after the socket,
`IPv4-OR-TLS-NAME PORT TLS-NAME CA-PEM`. Supplying the TLS name as the
address requests guest DNS. A named instance using the built-in profile
can unlock its vault with `node host/macos/profile.mjs _build/alice.vault "$PRIVATE_DIR/alice.secret"`.

Use an owner-only directory for the device secret's file and a mode-0600
credential file containing the 16-byte Playbit account secret in hex, or
a recovered dual account package encoded in hex. A dual package is the four
ASCII bytes `GAC1`, the canonical 16-byte account ID, the 16-byte classical
secret and the independent 32-byte ML-DSA seed, in that order. The fixture
operator provisions the matching public verifier at the AP. The tool
writes the device secret to the vault's socket, `<name>.vault`, and waits
for the vault's answer. Enrollment creates the 32-byte device secret
exclusively when the file is missing, deposits the account key with the
vault and has the AP cell sign in through the relay, which must be
reachable. The cell reports `Garden AP enrolled`, or `Garden AP enrollment
refused` with nothing kept, and then `Garden AP profile unlocked`. On
subsequent boots, omit the account ID, seed file and email. When the
device secret does not open the vault, the tool exits 2 and the cell
reports `Garden AP profile locked`. With the built-in profile, retry on the vault socket.
The vault signals the AP cell when it opens, so Home and headless instances
can reload the remembered identity in the same boot.

On the author run `_build/garden src -n alice publish "$ROOT"`. On the
other Garden run `_build/garden src -n bob add "$ROOT"`, then
`_build/garden src -n bob status "$ROOT"`. Publish and a cache-miss Add select the active topic. An Add that finds
the program locally leaves the prior topic and uses the installed copy. The source owner can pin multiple versions on disk.
A completed Add builds and runs offline with `_build/garden run -n bob -w 3 "$ROOT"`.

## Discovery and recovery

The recipient broadcasts encrypted ASCII `?2` on join and
when a peer appears. A publisher on this root replies with a directed
encrypted ASCII `H2`. The recipient selects the first responding v2 peer and
starts a fresh inventory. Both endpoints send each [source-pack v2
record](../docs/source-pack.md) as one directed authenticated payload.
The adapter waits for Accepted before sending the next source record. If the
recipient queue is full, it retries the refused record with a fresh sequence
for up to five seconds. A publisher serves one active requester. Concurrent requests from other
peers receive a directed REFUSED. Membership changes, stream loss, relay
restart or an unavailable destination terminate that conversation. After
rejoining, an outstanding Add starts a fresh inventory from the verified
objects in the recipient's store. Three consecutive unsuccessful admissions
mark an outstanding Publish or Add as failed and return the adapter to waiting for
the next Publish or Add. When the AP requires a feature this Garden lacks,
Home shows **Update Garden** on the restored account and on remote sharing
requests. The saved account and installed pins remain usable offline. Garden
retries admission after an account change or reboot. A locked profile accepts
another unlock attempt.
The source store remains usable when the adapter closes.

An explicit development profile can pin the AP's ML-DSA-65 public key.
Pass its authenticated PEM public key or DER SubjectPublicKeyInfo as the
certificate argument. Each pin occupies 72 bytes in the profile. The
profile tool checks the selected endpoint and trust anchors before unlocking
or depositing an account key. Changing the selection requires a fresh boot.

The built-in profile supplies the read origin, `https://blob.garden`,
so a signed-out Garden can fetch a blob on its first launch with the AP offline.
Existing public upload jobs and receipts keep their original provider ID across
the move to the single connection. On an upload the AP cell writes the PUT
frame header before granting the stream to the filesystem.
For a custom profile set `GARDEN_BLOB_READ_BASE` to the absolute HTTPS base and
`GARDEN_BLOB_CA` when the read origin has a separate trust anchor. To upgrade a
self-hosted profile that used separate AP and blob ports, set
`GARDEN_UPLOAD_ID_PORT` to its original blob port every time you provision that
profile. For example, an old `443,4434` profile uses AP port `443` with
`GARDEN_UPLOAD_ID_PORT=4434`. Keep the original AP TLS name and trust anchor.
Those three values identify stored upload jobs and receipts. The AP port is the
only upload destination. The identity port defaults to the AP port for custom
hosts and to 4434 for the public AP on 443.

In a custom agent setup record (opcode 6), the optional enrollment is followed
by the read trust anchor and its big-endian u16 length, the ASCII read base
and its big-endian u16 length, then the nonzero big-endian u16 identity
port. Both the AP and read anchor accept a DER certificate or the 72-byte
pin `GRDNPIN1 || SHA-512(DER SubjectPublicKeyInfo)` for an ML-DSA-65
leaf key. For either field, the profile tool accepts a certificate or an
ML-DSA-65 public key in PEM or DER and encodes the appropriate wire form. A zero-length read anchor reuses
the AP anchor. The complete record fits in 3,978 bytes.

For a cold read the native guest negotiates `h3` with that origin and
requests the descriptor and payload without credentials. The filesystem
serializes reads. Each GET gets a new bidirectional stream on the same
connection until GOAWAY, an error or two seconds of inactivity. If reuse
fails before the filesystem receives a body, the client can retry once on a
fresh connection. A non-success HTTP status does not trigger this retry.
The filesystem can separately retry an unavailable descriptor at the
current read base when it has a saved origin.

An origin at the profile's TLS name can use the configured IP. Other names
resolve in the guest. The guest checks the TLS certificate
against the read hostname and the independently configured read CA. Profiles that omit a separate
read CA use the AP profile's CA for both hostnames. The browser host supplies anonymous read bodies
over its dedicated port. Both paths use the filesystem's descriptor, length
and SHA-256 checks before publishing the local record.
[Read origin and object format](protocol.md#retained-blobs)

## Instance discovery

The [AP cell](../src/sys/ap/instances.g) joins one topic per signed-in
instance, even without Home, a gateway or a selected store. Discovery's
first Open also handles a restored account. [Five client streams](protocol.md#ap-session-garden-ap3)
let this membership survive a concurrent Source fetch, store exchange and PUT.
The relay must grant that credit before the guest can use it.

```mermaid
sequenceDiagram
    participant A as Home A's AP cell
    participant R as Relay
    participant B as Headless B's AP cell
    participant H as Home A
    B->>R: Join account topic
    R-->>B: Joined with peer A and own peer B
    R-->>A: Presence adds peer B
    B->>R: Broadcast sealed boot ID b
    R-->>A: Message from peer B
    A-->>H: View with local a and remote b
    A->>R: Send sealed boot ID a to peer B
    R-->>B: Message from peer A
    R-->>A: Presence removes B on departure
    A-->>H: View with local a
```

Ask the vault to derive a secret over ASCII `garden.instances.v1`, a
zero byte and the canonical account ID. Reuse the link topic hash and
envelope with that separate secret. Announce a 16-byte ID, the first
half of HMAC-SHA256 keyed by 32 random bytes over the account ID. Keep
the random bytes in the AP cell for this run. A restart of that cell
would change the ID. If roots need to replace it within one boot, let
the first cell supply the random bytes once. The store identity in
`std.instance.identity` survives reboots. The vault's instance key also
survives. Neither identifies a boot. A host name, configuration and
physical machine can each describe many boots.

Apply Joined and Presence to the existing peer table. Bind a peer only
on a verified announcement from the confirmed account. Rebuild the view
from current bindings, deduplicating IDs while old and new streams overlap.
Discard all remote bindings on a gap. A fresh snapshot and announcements
recover them. There is no directory, heartbeat, replica selection, agent
request or new relay operation.

The [View](../src/std/instances.g) is a complete replacement
with the local account generation, connection state and up to 32 IDs,
local first when enrolled. Updates can coalesce. Online means joined.
An ID can still be in flight. A disconnected Home keeps just its local
row, marked offline. Other Homes can still list a silent peer until the
relay detects loss. Each coalesced MEMBERS update on Home's private
account Channel carries the whole view.
A future consumer should get a read-only Channel of the same values,
without sign-in commands. Home tracks continuous presence by full ID and
generation. An eight-digit display prefix never selects an instance.
Losing a selected row returns to Instances. A placer must separately
obtain authority and have the destination verify the intended boot on
the authenticated operation. Same-account software can claim another
ID. A listing by itself proves neither authority nor readiness.

Run with the [fixture](#run-two-gardens) exported. The harness provisions
disposable accounts on the local relay, checks both Home scene trees,
checks three headless views, holds an upload while Source and replication
run, and saves connected and offline screenshots in `_build/`.

```sh
./run.sh incognito=1 _build/tests/instances.g.bin
python3 tools/sharing/test-instances.py --host "$(ipconfig getifaddr en0)"
```

[Costs, contention and failure detection](../docs/measurements/instance-presence.md)

## One selected store

The owner sends the AP cell a 24-byte local selection, a little-endian
account generation followed by the 16-byte logical store ID. An empty
message or the last writer closing withdraws it. The initial confirmed
profile uses generation one. A subsequent change of identity advances
the generation. A selection for the next generation can arrive before AP
receives confirmation from the vault. It stays inert until the confirmed
generation and logical ID both match. AP keeps the confirmed selection while
a replacement is pending and resumes it after a definite vault refusal.
The owner gives the snapshot grant and APPLY endpoint directly to KVR.

In the second AP boot message the optional byte writer at slot 1 carries
Pair and End to KVR. The optional byte reader at slot 2 receives selections.
When both are present, AP joins the selected store on its own stream on the
authenticated connection. The source topic and a retained upload can each
use another stream at the same time.

```mermaid
sequenceDiagram
    participant Owner
    participant AP as Local AP cell
    participant Relay
    participant KVR
    Owner->>AP: Account generation and logical ID
    AP->>Relay: Join derived store topic on a new stream
    Relay-->>AP: Joined and ordered Presence
    AP->>KVR: Pair with account and pair generations, peer IDs and fresh endpoint
    KVR->>AP: One frame on the endpoint
    AP->>Relay: Directed authenticated Send
    Relay->>AP: Directed Message from the selected peer
    AP->>KVR: Verified frame
    Relay-->>AP: Peer departure
    AP->>KVR: End pair generation and retire endpoint
```

The AP admits one other present peer with the confirmed canonical account
ID. It waits while that choice is ambiguous. Received plaintext stays in
private Memory until the final tag verifies. Frames through 4,000 bytes
cross the local endpoint inline. Larger frames cross as a little-endian
length and one read-only Memory gift, up to 1,050,118 bytes.
[Derivations and membership](../docs/sharing.md#select-the-replica-and-find-the-peer)
· [Byte vectors](testdata/v3.json)

Use the test relay from the two-Garden recipe above. The first command
runs the byte vectors, including a maximum-size frame and a bad final tag.
The last boots three guests with disposable accounts and a fixture KVR
endpoint. It checks the other-account sender, concurrent source transfer,
an 8,193-byte frame both ways, B's reconnect and replacement of A's
account with traffic queued. The slow-stream cell
transmits a maximum-size frame across four three-second backpressure waits,
then drains a slow unrelated broadcast while the selected pair stays active.

```sh
./run.sh incognito=1 _build/tests/ap_store_vector.g.bin
./run.sh incognito=1 quic=0 quic_client=1 _build/apps/quicprovider.g.bin _build/tests/ap_store_slow.g.bin
OPENSSL=/opt/homebrew/opt/openssl@3/bin/openssl \
  python3 tools/sharing/test-ap-store.py --host "$(ipconfig getifaddr en0)"
```

## Channels between instances

[`sys.ap.channel.serve`](../src/sys/ap/channel.g) takes a vault link,
a shared 32-byte rendezvous name and one local link port. Use a
buffered Channel of depth one for the near port's ready writer. It uses
`sys.ap.link.borrow` for a stream and its connection generation on the
confirmed account. The link occupies one stream.
Stream 0 remains with the control reader. There is no new relay
operation. The first caller is the two-instance test. Home does not
open a link on sign-in.

Both vaults derive a secret under the account key. Each member chooses
a fresh random 16-byte nonce per link. Use the existing
[AP envelope](protocol.md#source-hash-envelope-and-quic-packet-protection)
with these derivations. Labels are ASCII and 00 is one zero byte.

```text
secret = HMAC-SHA256(accountKey, "garden.link.transport.v1" || 00 || canonicalAccountID || name)
topic  = SHA256("garden.link.topic.v1" || 00 || secret)
pair   = HMAC-SHA256(secret, nearNonce || farNonce)
key    = HKDF-SHA256(IKM=secret or pair, salt="garden.link.envelope.v1", info=senderPeerID, L=32)
```

Select the sole other current member with the confirmed account ID.
Wait on absence or ambiguity. Drain unrelated traffic. Accept only
verified unicast to self from the selected member. Under the secret
each sends Hello, one byte (near 1, far 0) and its nonce. Require the
opposite role and a distinct nonzero nonce. Pinning the first valid
Hello starts a 30-second limit for confirmation. Under the pair key
the near side sends ASCII `!`. Far waits for its link cell to start
its term before replying with `!`, which starts the near side's term.
Each then relays one link frame per envelope. Rejoin repeats this
exchange with fresh AP peer IDs and the original two nonces. A different
nonce cannot replace a pinned peer. An account fence or dropping the
serving task retires the link.

At a frame boundary the client can wait for the link cell and QUIC
together. It can have four Send receipts outstanding. A relay receipt
frees a Send slot. Only Taken acknowledges local delivery.

```mermaid
sequenceDiagram
  participant L as Link cell
  participant A as AP client
  participant Q as QUIC stream
  A->>Q: WAIT_READ
  L->>A: Prefix for record 1
  A->>Q: INTERRUPT
  Q-->>A: WAIT_READ reply with bytes or AGAIN
  A->>Q: Sealed Prefix
  L->>A: Tail for record 1
  A->>Q: Sealed Tail
```

If the AP fails to answer a Join, acknowledge a Send or finish an
incoming frame within five seconds, the owner can retire that connection.
Reports about an older connection cannot close a newer one. After six
quiet seconds on an established link with no receipt due, try a fresh
Join. Once a peer is pinned, allow ten seconds to replace the stream
on that connection. A local stream grant to another caller cannot
prove the AP acknowledged the old stream's reset. If replacement times
out, retire the connection. This can also interrupt other streams under
sustained contention. Initial competition for a slot cannot trigger a
redial. Reconnecting does not extend the Channel lease.

This has the selected store's trust model. The relay supplies unique
membership IDs, account attribution and routing. It sees sizes and
timing. The account key stays in the vault. Another holder of that key
can derive the secret. Later compromise of the key can expose a recorded
conversation. The link does not authenticate a hardware identity.

With the [Go fixture](#run-two-gardens) built and exported, run

```sh
OPENSSL=/opt/homebrew/opt/openssl@3/bin/openssl \
  python3 tools/sharing/test-ap-link.py --host "$(ipconfig getifaddr en0)"
```

Add `--benchmark` for 512 records or `--sustained` for 8,192 records
(31.25 MiB). Both run three fresh pairs without cuts or restart.
Each pair warms up with small and split records, then times 100 sequential
round trips. The console reports their mean and nearest-rank p50, p95
and p99 in µs. A separate timer spans the first 4,000-byte send through
the final count returned after Pong verifies every record. The default
acceptance keeps the 64-record transfer.

This boots separate Ping and Pong instances, interrupts UDP, replaces
both AP connections, restarts the AP without notice and admits a third
guest on a second account to the same topic. The test also observes
an idle service joining a separate topic before canceling it.
It measures the live Channels and cuts both directions and each
direction alone through lease expiry. [Channel rules](../docs/concurrency.md#across-two-instances)

## Opening a provider service

The AP cell offers the [named services](protocol.md#service-streams) feature
in SignIn and in Resume. [service.g](../src/sys/ap/service.g) opens one
conversation on a stream of the confirmed account's connection, through
[the link owner](../src/sys/ap/link.g). It checks the account epoch before the
open, before every write and once the answer is there.

```mermaid
sequenceDiagram
  participant H as Home
  participant A as AP cell
  participant R as Garden AP
  participant P as Provider
  H->>A: Open, account generation
  A->>R: OpenService playbit.host/1, on a new stream
  R->>P: acting account
  P-->>R: opened
  R-->>A: ServiceOpened
  A-->>H: Opened, account, tx, rx
  H->>P: bytes on tx, until Home drops it
  P-->>H: bytes on rx, until the reply or the connection ends
```

A program never gets a stream of the connection or picks a service. It gets a
Channel of [std.service.Open](../src/std/service.g), and whoever grants the
Channel has picked the service. The `hosting` slot of the AP cell's boot
grants is for `playbit.host/1`.

- **One at a time.** A second Open on a Channel waits for the first
  conversation to end. A stalled reader holds back only its own conversation,
  and loses what it has not read when the connection ends.
- **The account.** An Open names the account generation it is meant for. The
  answer is Changed when another account is current. A conversation ends with
  its admission: on sign-out, account change, revocation or loss.
- **Retries.** The AP cell repeats no conversation. Offline, or a closed `rx`,
  says nothing about what the provider has accepted. Ask it before starting
  something again.
- **Unsupported.** The AP does not know the feature or has no services.

The [hosting client](../docs/machines_plan.md#26-playbits-cloud) carries
all initial service traffic here. HTTP/3 reads from `blob.garden` remain
independent. The control and discovery streams leave 30 of the QUIC provider's
[32 streams](../docs/quic.md#stream-capacity), which services, Source, the
store and uploads share.

[test-ap-service.py](../tools/sharing/test-ap-service.py) runs the AP cell
against the test peer's services. [test-ap-store.py](../tools/sharing/test-ap-store.py)
holds a conversation beside discovery, Source, the store and an upload.

## Account custody

The vault signs the Garden login proof. The AP cell holds the account ID,
the display label and the email, and names two key items it never reads:
the account key and the signing seed. The binary, source graph, kernel
command line and disk image contain no account secret in the clear. A
host process able to control this VM, or to read both the disk and the
device secret, can use the credential.
[Keys, items and what is stored](../docs/vault.md)

The signed standalone Mac app keeps the profile's device secret in its
private macOS Keychain group. The vault opens offline. If a restored disk has lost its
device secret, the vault stays locked and Home opens signed out. The
original device secret opens the earlier credential until a reset commits.
Home asks before resetting. If replica cleanup is pending, Home offers
to retry sign-in with the key already entered.
To sign in from Home, enter the email and paste the key into **Account key**.
The field accepts the 23-character Playbit account key or the 136 lowercase
hex digits of a recovered `GAC1` package. Home masks both forms and sends
the credential directly to the vault. The AP receives the email and slot.

Home also gets a writer for [service streams](protocol.md#service-streams)
to the hosting service (`std.service.Open`). The AP cell names the service
and the account. Only Home and the AP cell receive the account Channel. Home deposits the
account key with the vault and submits a generation and a key slot with
each attempt. The AP cell offers a confirmed identity after SignedIn and
keeps it only on confirmation of the same pending generation. Cancel
retires that offer and its keys. Sign out forgets the identity and its
keys and retires the sharing conversation. Local source, installed
versions and pins belong to the source owner.

Stream 0 admits the account and receives renewal tokens. The only early
request is Resume. After admission the AP cell opens each topic or upload
stream on the same connection. It keeps the resume token in memory. Each
rejoin gets a fresh sender ID, sequence and membership view. A denied token triggers
email sign-in on a fresh connection. Sign-out clears the account and retires
the private scope used for QUIC tickets.

```mermaid
sequenceDiagram
    participant Home
    participant Vault as Vault cell
    participant Account as Garden AP cell
    participant Relay as Garden relay
    participant Directory as Account authority
    Home->>Vault: Account key, under the attempt's slot
    Home->>Account: Email, slot, attempt
    Account->>Relay: SignIn
    Relay-->>Account: Fresh challenge
    Account->>Vault: SignAccount with slot, server name, email and nonce
    Vault-->>Account: Proof and canonical account ID for a dual credential
    Account->>Relay: Signed proof
    Relay->>Directory: Resolve email and read verifier and status
    Directory-->>Relay: Account ID, current public key and status
    Relay->>Relay: Verify signed email challenge
    Relay-->>Account: SignedIn with enabled features, account ID, token and display label
    Account-->>Home: Offer for this attempt
    Home->>Account: Confirm current attempt
    Account->>Vault: Put the identity naming the slot
    Account-->>Home: Display identity
    Account->>Relay: Join a topic on a new stream
    Relay-->>Account: Joined with a fresh peer ID and current members
```

The standalone runner delivers the device secret on console port 9. A named
VM exposes that port on `<name>.vault` and the raw peer port (2) on
`<name>.peer.sock`. The selected-store replicator and AP talk over guest
Channels. A named VM keeps its network device across staged-root restarts.
Init grants UDP to the root's QUIC provider.

The Home acceptance boots a real desktop with a local relay and disposable
identities. It exercises the form, interrupted admission, retry, local
persistence, a second sign-in, a device secret that does not open the
vault, and a reset. The restart acceptance faults Home, signs in from
its replacement with typed keys and scans the disk. The headless
acceptance replaces a credential, cuts power around the confirming write
and ends the vault's cell.

```sh
python3 tools/sharing/test-home-signin.py --host "$(ipconfig getifaddr en0)"
gmake _build/offline-network.cpio
python3 tools/sharing/test-home-signin.py --network fixture --host "$(ipconfig getifaddr en0)"
python3 tools/sharing/test-home-signin.py --network public
python3 tools/sharing/test-home-restart.py --host "$(ipconfig getifaddr en0)"
python3 tools/sharing/test-vault.py --host "$(ipconfig getifaddr en0)"
```

The network tests boot from the image without a host share and bring up
Ethernet after Home reports an offline sign-in. The fixture then admits its
disposable account. The public check expects the live AP to refuse the
synthetic identity after DNS and TLS succeed. To verify a real admission,
add `--public-account-stdin` and pass an authorized test account as a JSON
object with `email` and `account_key` on standard input. Home signs out
after admission and the harness removes the temporary store.

## Retained blob acceptance

With the same test peer, run the two-store acceptance from Garden:

```sh
OPENSSL=/opt/homebrew/opt/openssl@3/bin/openssl \
  python3 tests/blob-transfer.py --host "$(ipconfig getifaddr en0)"
```

It interrupts a PUT, restarts the provider, and reopens the receipt. A
fresh signed-out Garden fetches both immutable objects over HTTP/3 from the
configured base with the AP stopped. The fixture also exercises empty and shared
payloads, selected public cache retirement and a verified refetch, failed verification, and a signed-out upload request while the AP is
reachable. For the file-backed model fixture, repeat the command with
`--size-mib 1` or `--size-bytes 1048613`.
