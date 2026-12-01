# Garden AP client

The milestone 13 source owner and the `sys.ap` client share one conversation at a time.
The source owner keeps the graph, verified cache and pins. The AP cell
keeps the Playbit credential, selects peers, and authenticates and encrypts
messages. It speaks [garden-ap/2](protocol.md) over the
[QUIC cell's public stream interface](../docs/quic.md).

```mermaid
flowchart LR
  M[Mac runner] -->|Profile unlock key| A[Garden AP cell]
  V[Encrypted record on guest disk] --> A
  S[Source owner and Pong codec] <-->|Local Channel| A
  A <-->|Authenticated stream| Q[QUIC cell]
  Q <-->|UDP| R[Garden AP server]
  R <-->|Directed envelopes| P[Other Garden]
```

## Run two Gardens

Build Garden with `gmake`. The AP integration tests take a standalone test
peer in `GARDEN_AP_FIXTURE`. It supplies disposable accounts and lets the
harness interrupt and resume the connection. To use the Playbit fixture,
run these commands in a garden-ap checkout:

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

For a named profile, boot the gateway, source owner, transport and AP cell.
Assign the profile port explicitly to the AP client. Init gives the AP
client receive access to that port, one source Channel and permission to
request QUIC connections. It gives UDP to the transport cell.

```sh
_build/garden boot -n alice offscreen=1 service=0 gateway=0 source=1 quic=2 quic_client=3 peer=3 \
  _build/apps/gateway.bin _build/apps/source.bin _build/apps/quic.bin _build/apps/gardenap.g.bin
node host/macos/profile.mjs _build/alice.account \
  "$PRIVATE_DIR/alice.unlock" "$ACCOUNT_ID_HEX" "$PRIVATE_SEED_FILE" "$EMAIL"
```

The default profile resolves `ap.garden.playbit.app` on the host and sends its IPv4 address and DNS name to the guest. The guest verifies the public chain against Amazon Root CA 3, checks the name during TLS, and signs the same name in the account challenge. Run the profile command again on the next boot to refresh DNS. A custom test relay takes four additional arguments after the socket, `HOST PORT TLS-NAME CA-PEM`. The Go host client defaults to the same public endpoint using the system trust store.

Use an owner-only directory for the host unlock file and a mode-0600
seed file containing the 16-byte Playbit account secret in hex. Enrollment
creates the 32-byte host unlock key exclusively. Supplying the same account ID, seed and unlock key with a
corrected email replaces the saved selector and preserves the display label.
On subsequent boots, omit the account ID, seed file and email. The cell reports `Garden AP profile unlocked` after checking
the tag and committing a first enrollment. Socket write completion alone
does not establish that the guest accepted the profile.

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

An explicit profile can name the two listener ports as
`RELAY-PORT,PUBLIC-BLOB-PORT`. A profile with a public blob port uses opcode 3
and appends the port as a big-endian u16. A relay-only profile uses opcode 1. With that port configured, the AP cell opens
`garden-blob/2` streams for the filesystem. Upload uses a blob login proof.
Download is anonymous. The filesystem receives stream endpoints while the
AP cell keeps the account credential. It closes the upload connection on
account replacement or sign-out.

## Account custody and vault direction

The guest signs the Garden login proof. The AP cell stores the encrypted
credential in a variable-sized persistent root of its named profile. Its
object blocks stay on this replica. The root table contains the object
reference. The Mac supplies an unlock key over the profile port at boot.
The binary, source graph and kernel command line contain no account secret.
A host process able to control this VM or read both the disk and its
unlock key can access the credential.

The standalone Mac app creates a mode-0600 unlock key in its own profile.
The AP cell unlocks offline and accepts DNS updates on the profile port.
If a restored disk has lost its host unlock key, Home opens signed out. A
new sign-in must prove the Playbit key and be confirmed before the cell
replaces the old encrypted credential. A canceled or refused sign-in leaves
that credential recoverable with the original host key.
Only Home and the AP cell receive the account Channel. Home submits a
generation with each attempt. The AP cell offers a confirmed identity after
SignedIn and saves it only on confirmation of the same pending generation.
Cancel retires that offer. Sign out empties the credential root and retires
the sharing conversation. Local source, installed versions and pins belong
to the source owner.

The original CLI enrollment object is 80 bytes. It contains a
32-byte random enrollment salt followed by AES-256-GCM ciphertext and
tag over the 16-byte account ID and 16-byte account secret. Its encryption
key is HMAC-SHA256(host unlock key, salt). Each newly sealed record gets
a fresh salt. The nonce is 11 zero bytes followed by 01 and the associated
data is the ASCII string `garden.ap.profile.v1`. A v2 enrollment appends the
display label, a zero byte and the normalized sign-in email to the plaintext.
Headless enrollment uses an empty label. Home derives its salt by HMAC with
the unlock key over `garden.ap.profile.salt.v1`, the fresh SignedIn peer ID
and the complete plaintext. CLI reprovisioning checks the enrolled account
and secret. A selector correction uses the first 16 bytes of the new enrollment salt in place of the peer ID. Older credentials still unlock. A confirmed email stored as the
old display label can be used for sign-in. For an older ID-only profile,
supply the email on reenrollment or sign in from Home.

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
    participant Account as Garden AP cell
    participant Relay as Garden relay
    participant Directory as Account authority
    Home->>Account: Email, account key, attempt
    Account->>Relay: SignIn
    Relay-->>Account: Fresh challenge
    Account->>Relay: Signed proof
    Relay->>Directory: Resolve email and read verifier and status
    Directory-->>Relay: Account ID, current public key and status
    Relay->>Relay: Verify signed email challenge
    Relay-->>Account: SignedIn with canonical ID, peer, token and display label
    Account-->>Home: Offer for this attempt
    Home->>Account: Confirm current attempt
    Account->>Account: Commit encrypted credential
    Account-->>Home: Display identity
```

The standalone runner delivers the unlock key on console port 6. Home reads Paste actions through the desktop clipboard service.
A named VM keeps a network device across staged-root restarts, and init
grants the UDP endpoint to a root that names a QUIC provider.
In a named VM, the supervisor opens port 6 when the root names Garden AP
or the explicit boot assigns the peer port to the QUIC client. The named
profile socket (`<name>.account`) supplies only that port. The raw peer
socket (`<name>.peer.sock`) supplies only port 2, including across restarts.

The Home acceptance boots a real desktop with a local relay and disposable
identities. It exercises the form, interrupted admission, retry, local
persistence and a second sign-in.

```sh
python3 tools/sharing/test-home-signin.py --host "$(ipconfig getifaddr en0)"
```

Garden's planned vault occupies a dedicated disk partition or segment.
On hardware, Garden prompts locally and derives the vault unlock key from
the password with a per-vault salt and a memory-hard password hash. The
format must retain the salt and KDF parameters. Argon2id provides a
specified derivation and interoperability vectors. In a VM, the host
stores a random unlock key and provides it at boot without a guest password
prompt. The Playbit credential lives inside the unlocked vault in both
forms. Disk layout, hardware KDF tuning, recovery and rotation remain
design work. [Argon2 specification](https://www.rfc-editor.org/rfc/rfc9106.html)

## Retained blob acceptance

With the same test peer, run the two-store acceptance from Garden:

```sh
OPENSSL=/opt/homebrew/opt/openssl@3/bin/openssl \
  python3 tests/blob-transfer.py --host "$(ipconfig getifaddr en0)"
```

It interrupts a PUT, restarts the provider, shuts down the publisher and
checks that a fresh signed-out Garden can fetch and verify the bytes.
