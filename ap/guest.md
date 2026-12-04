# Garden AP client

The milestone 13 source owner and the `sys.ap` client share one conversation at a time.
The source owner keeps the graph, verified cache and pins. The AP cell
selects peers, and authenticates and encrypts messages. The
[vault](../docs/vault.md) keeps the Playbit account key and signs the AP
cell's proofs. The AP cell speaks [garden-ap/2](protocol.md) over the
[QUIC cell's public stream interface](../docs/quic.md).

```mermaid
flowchart LR
  M[Mac runner] -->|Device secret| V[Vault cell]
  I[Initramfs] -->|Amazon Root CA 3| A[Garden AP cell]
  D[DHCP resolver] <-->|DNS| Q[QUIC cell]
  V <-->|Proofs and identity| A
  S[Source owner and Pong codec] <-->|Local Channel| A
  A <-->|Authenticated stream| Q[QUIC cell]
  Q <-->|UDP| R[Garden AP server]
  R <-->|Directed envelopes| P[Other Garden]
```

## Run two Gardens

Build Garden with `gmake`. The AP integration tests take a standalone test
peer in `GARDEN_AP_FIXTURE`. It supplies disposable accounts and lets the
harness interrupt and resume the connection. The PQC acceptance reads
the negotiated TLS group from the Go peer for each relay join, blob
upload connection and discovery connection. Build a garden-ap checkout
that includes the [group observations](https://github.com/playbit/garden-ap/pull/6).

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
  python3 tools/sharing/test-ap.py --host "$(ipconfig getifaddr en0)" --provider c
OPENSSL=/opt/homebrew/opt/openssl@3/bin/openssl \
  python3 tools/sharing/test-ap.py --host "$(ipconfig getifaddr en0)" --provider g
```

For the milestone 3 dual-account and server-identity checks, build the Go 1.27.4 fixture from
[garden-ap PR 7](https://github.com/playbit/garden-ap/pull/7). Run both guest
workloads with an OpenSSL that supports ML-DSA and seed-only key output
(tested with 3.6.4).

```sh
export OPENSSL=/opt/homebrew/opt/openssl@3/bin/openssl
host=$(ipconfig getifaddr en0)
python3 tools/sharing/test-ap.py --host "$host" --provider g --pq-server --dual
python3 tests/blob-transfer.py --host "$host" --provider g --pq-server --dual
```

`--pq-server` gives the Go AP an ephemeral ML-DSA-65 TLS certificate and
provisions its public key as the native guest’s trust anchor. The fixture
requests seed-only PKCS#8 output because Go’s loader rejects an ML-DSA
private key containing both its seed and its expanded form. `--dual`
independently selects the account proof used for sign-in and blob upload.

Garden’s AP client defaults to `ap.playbit.garden:443`. It requests Amazon
Root CA 3 from the initramfs asset catalog. The QUIC provider resolves the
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
  _build/apps/gateway.bin _build/apps/source.bin _build/apps/quic.bin _build/apps/gardenap.g.bin \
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
the next Publish or Add. A locked profile accepts another unlock attempt.
The source store remains usable when the adapter closes.

The built-in profile uses UDP 443 for the public relay and
4434 for its blob listener. An explicit profile can name the two ports as
`RELAY-PORT,PUBLIC-BLOB-PORT`. A profile with a public blob port uses opcode 3
and appends the port as a big-endian u16. A relay-only profile uses opcode 1.
The G provider also accepts a securely provisioned ML-DSA-65 public-key
pin in the explicit profile’s certificate argument. Supply a PEM
`PUBLIC KEY` or DER SubjectPublicKeyInfo obtained from the operator. Restart the development instance to change its
endpoint, relay pin or read-origin pin. The profile tool checks this selection
before asking the vault to unlock or deposit a key.
Set `GARDEN_BLOB_CA` when the read origin has its own certificate or pin. The profile writer then emits opcode 4, with the read trust anchor,
its big-endian u16 length, and the blob port appended in that order. Both
anchors must fit in the same 3,978-byte provisioning message. Each ML-DSA
pin occupies 72 bytes, allowing independent relay and read-origin pins
alongside a full hostname and account enrollment. With a blob port,
the vault signs the upload proof for `garden-blob/2`. The AP cell closes the upload
connection on account replacement or sign-out. It discovers the read base
separately over `garden-info/1` at profile unlock and relay reconnect. Its
profile space remembers up to eight providers, keyed by the verified TLS
name, blob port and CA. A signed-out reader tries that base first, including
after reboot while the AP is offline. When it cannot open an unpinned
descriptor there, it checks for a new base once and retries if the base
changed. If that origin cannot open the payload, the current fetch fails and
the reader checks for a new base for the next whole fetch. The descriptor
and payload of a successful fetch always come from the same origin.

A profile upgraded to `ap.playbit.garden` needs to discover the HTTPS blob
origin once under the new TLS name. With the blob service enabled, open
Garden on a network allowed to reach UDP 4434 so it can cache the origin.
Until then, sign-in can succeed on UDP 443 while Add fails for a program
that needs an uncached asset. After discovery, the guest can read missing
assets from any network that can reach the cached HTTPS origin.

For a cold read the native guest negotiates `h3` with the advertised HTTPS
origin and requests the descriptor and payload without credentials. An
origin at the profile's TLS name can use the configured IP. Other names
resolve in the guest. The guest checks the TLS certificate
against the read hostname and the independently configured read CA. Profiles that omit a separate
read CA use the AP profile's CA for both hostnames. The browser host supplies anonymous read bodies
over its dedicated port. Both paths use the filesystem's descriptor, length
and SHA-256 checks before publishing the local record.
[Discovery and object format](protocol.md#retained-blobs-over-garden-blob2)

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
When both are present, AP proves its current identity on a separate
`garden-ap/2` connection. The source connection can publish and fetch
while the selected store is active.

```mermaid
sequenceDiagram
    participant Owner
    participant AP as Local AP cell
    participant Relay
    participant KVR
    Owner->>AP: Account generation and logical ID
    AP->>Relay: Sign in and join derived store topic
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
· [Byte vectors](testdata/v2.json)

Use the test relay from the two-Garden recipe above. The first command
runs the byte vectors, including a maximum-size frame and a bad final tag.
The last boots three guests with disposable accounts and a fixture KVR
endpoint. It checks the other-account sender, concurrent source transfer,
an 8,193-byte frame both ways, B's reconnect and replacement of A's
account with traffic queued. It uses the packaged G QUIC provider by default.
Pass `--provider c` to run it with the C provider. The slow-stream cell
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
private macOS Keychain group. The vault opens offline. If a restored disk has lost its
device secret, the vault stays locked and Home opens signed out. The
original device secret opens the earlier credential until a reset commits.
Home asks before resetting. If replica cleanup is pending, Home offers
to retry sign-in with the key already entered.
To sign in from Home, enter the email and paste the key into **Account key**.
The field accepts the 23-character Playbit account key or the 136 lowercase
hex digits of a recovered `GAC1` package. Home masks both forms and sends
the credential directly to the vault. The AP receives the email and slot.

Only Home and the AP cell receive the account Channel. Home deposits the
account key with the vault and submits a generation and a key slot with
each attempt. The AP cell offers a confirmed identity after SignedIn and
keeps it only on confirmation of the same pending generation. Cancel
retires that offer and its keys. Sign out forgets the identity and its
keys and retires the sharing conversation. Local source, installed
versions and pins belong to the source owner.

Headless Gardens can include Join with Resume in the early prefix. When Home
manages the account, the guest sends Resume alone and checks the account
epoch on the authenticated stream before submitting Join.

The AP cell keeps its resume token in memory. A disconnect starts a new
connection, peer ID, sequence and membership view. A denied token triggers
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
    Account->>Vault: SignAccount with slot, peer name, protocol, selector and nonce
    Vault-->>Account: Proof and canonical account ID for a dual credential
    Account->>Relay: Signed proof
    Relay->>Directory: Resolve email and read verifier and status
    Directory-->>Relay: Account ID, current public key and status
    Relay->>Relay: Verify signed email challenge
    Relay-->>Account: SignedIn with canonical ID, peer, token and display label
    Account-->>Home: Offer for this attempt
    Home->>Account: Confirm current attempt
    Account->>Vault: Put the identity naming the slot
    Account-->>Home: Display identity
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
signed-out Garden discovers the independent read origin, reboots with the
AP stopped, and fetches both immutable objects from its cached base. The
fixture also exercises empty and shared payloads and failed verification.
When the AP advertises a new origin, the running reader recovers after the
old origin loses its payload or its descriptor.
