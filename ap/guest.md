# Garden AP client

The milestone 13 source owner and the `sys.ap` client share one conversation at a time.
The source owner keeps the graph, verified cache and pins. The AP cell
selects peers, and authenticates and encrypts messages. The
[vault](../docs/vault.md) keeps the Playbit account key and signs the AP
cell's proofs. The AP cell speaks [garden-ap/3](protocol.md) over the
[QUIC cell's public stream interface](../docs/quic.md).

```mermaid
flowchart LR
  M[Mac runner] -->|Device secret| V[Vault cell]
  M -->|AP and CDN profiles| A[Garden AP cell]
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

Build Garden with `gmake`. The AP integration tests take a standalone test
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
  python3 tools/sharing/test-ap.py --host "$(ipconfig getifaddr en0)" --provider g
```

For a named profile, boot the gateway, source owner, transport, AP cell
and vault. Assign the profile port explicitly to the AP client. Init gives
the AP client receive access to that port, one source Channel, its vault
compartment and permission to request QUIC connections. It gives UDP to
the transport cell and the vault port to the vault.

```sh
_build/garden boot -n alice offscreen=1 service=0 gateway=0 source=1 quic=2 quic_client=3 peer=3 vault=4 \
  _build/apps/gateway.bin _build/apps/source.bin _build/apps/quicprovider.g.bin _build/apps/gardenap.g.bin \
  _build/apps/vault.g.bin
node host/macos/profile.mjs _build/alice.account \
  "$PRIVATE_DIR/alice.secret" "$ACCOUNT_ID_HEX" "$PRIVATE_SEED_FILE" "$EMAIL"
```

The default profile sends `ap.playbit.garden`, UDP port 443 and a zero IPv4 address.
The guest resolves the name when opening the AP connection. Garden.app also supplies
an IPv4 address when its host resolver succeeds. A signed-out Garden can open its
profile and read from the CDN while the AP is offline. The guest verifies the AP
chain against Amazon Root CA 3, checks the name during TLS and signs the same name
in the account challenge. A custom test relay takes four additional arguments
after the socket, `HOST PORT TLS-NAME CA-PEM`. The Go host client defaults to the
same public endpoint using the system trust store.

Use an owner-only directory for the device secret's file and a mode-0600
seed file containing the 16-byte Playbit account secret in hex. The tool
writes the device secret to the vault's socket, `<name>.vault`, and waits
for the vault's answer. Enrollment creates the 32-byte device secret
exclusively when the file is missing, deposits the account key with the
vault and has the AP cell sign in through the relay, which must be
reachable. The cell reports `Garden AP enrolled`, or `Garden AP enrollment
refused` with nothing kept, and then `Garden AP profile unlocked`. On
subsequent boots, omit the account ID, seed file and email. When the
device secret does not open the vault, the tool exits 2 and the cell
reports `Garden AP profile locked`.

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
the next Publish or Add. A locked profile accepts another unlock attempt.
The source store remains usable when the adapter closes.

Garden.app and the short-form profile use UDP 443 on `ap.playbit.garden`.
The profile also supplies the read origin, `https://blob.garden` in the
public build. For a custom profile set `GARDEN_BLOB_READ_BASE` to the
absolute HTTPS base and `GARDEN_BLOB_CA` when the read origin has a
separate trust anchor. In profile opcode 5, append the read CA in DER and
its big-endian u16 length, followed by the ASCII read base and its
big-endian u16 length. Both follow the optional enrollment. The complete
record fits in 3,980 bytes.

For a cold read the native guest negotiates `h3` with that origin and
requests the descriptor and payload without credentials. An
origin at the profile's TLS name can use the configured IP. Other names
resolve in the guest. The guest checks the TLS certificate
against the read hostname and the independently configured read CA. Profiles that omit a separate
read CA use the AP profile's CA for both hostnames. The browser host supplies anonymous read bodies
over its dedicated port. Both paths use the filesystem's descriptor, length
and SHA-256 checks before publishing the local record.
[Read origin and object format](protocol.md#retained-blobs)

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
./run.sh incognito=1 _build/tests/apstorevector.g.bin
./run.sh incognito=1 quic=0 quic_client=1 _build/apps/quicprovider.g.bin _build/tests/apstoreslow.g.bin
OPENSSL=/opt/homebrew/opt/openssl@3/bin/openssl \
  python3 tools/sharing/test-ap-store.py --host "$(ipconfig getifaddr en0)"
```

## Account custody

The vault signs the Garden login proof. The AP cell holds the account ID,
the display label and the email, and names two key items it never reads:
the account key and the signing seed. The binary, source graph, kernel
command line and disk image contain no account secret in the clear. A
host process able to control this VM, or to read both the disk and the
device secret, can use the credential.
[Keys, items and what is stored](../docs/vault.md)

The signed standalone Mac app keeps the profile's device secret in its
private macOS Keychain group. The vault opens offline, and the AP cell
accepts DNS updates on the profile port. If a restored disk has lost its
device secret, the vault stays locked and Home opens signed out. The
original device secret opens the earlier credential until a reset commits.
Home asks before resetting. If replica cleanup is pending, Home offers
to retry sign-in with the key already entered.
Only Home and the AP cell receive the account Channel. Home deposits the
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
    Account->>Vault: Transcript
    Vault-->>Account: Signature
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

The standalone runner delivers the relay's name and trust anchor on console port 6 and the device secret on port 9. Home reads Paste actions through the desktop clipboard service.
A named VM keeps a network device across staged-root restarts, and init
grants the UDP endpoint to a root that names a QUIC provider.
In a named VM, the supervisor opens port 6 when the root names Garden AP
or the explicit boot assigns the peer port to the QUIC client, and port 9
when it names the vault. The named profile socket (`<name>.account`)
supplies only port 6 and the vault's (`<name>.vault`) only port 9. The raw
peer socket (`<name>.peer.sock`) supplies only port 2, including across
restarts.

The Home acceptance boots a real desktop with a local relay and disposable
identities. It exercises the form, interrupted admission, retry, local
persistence, a second sign-in, a device secret that does not open the
vault, and a reset. The restart acceptance faults Home, signs in from
its replacement with typed keys and scans the disk. The headless
acceptance replaces a credential, cuts power around the confirming write
and ends the vault's cell.

```sh
python3 tools/sharing/test-home-signin.py --host "$(ipconfig getifaddr en0)"
python3 tools/sharing/test-home-restart.py --host "$(ipconfig getifaddr en0)"
python3 tools/sharing/test-vault.py --host "$(ipconfig getifaddr en0)"
```

## Retained blob acceptance

With the same test peer, run the two-store acceptance from Garden:

```sh
OPENSSL=/opt/homebrew/opt/openssl@3/bin/openssl \
  python3 tests/blob-transfer.py --host "$(ipconfig getifaddr en0)" --provider g --size-mib 1
```

It interrupts a PUT, restarts the provider, and reopens the receipt. A
fresh signed-out Garden fetches both immutable objects over HTTP/3 from the
configured base with the AP stopped. The
fixture also exercises empty and shared payloads and failed verification.
