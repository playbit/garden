# Garden AP client

The milestone 13 source owner and the `sys.ap` client share one conversation at a time.
The source owner keeps the graph, verified cache and pins. The AP cell
keeps the Playbit credential, selects peers, and authenticates and encrypts
messages. It speaks [garden-ap/1](protocol.md) over the
[QUIC cell's public stream interface](../docs/quic.md).

```mermaid
flowchart LR
  M[Mac profile unlock key] -->|Local input port| A[Garden AP cell]
  V[Encrypted record on guest disk] --> A
  S[Source owner and Pong codec] <-->|Local Channel| A
  A <-->|Authenticated stream| Q[QUIC cell]
  Q <-->|UDP| R[Garden AP server]
  R <-->|Directed envelopes| P[Other Garden]
```

## Run two Gardens

Build with `gmake`. Run the acceptance with the Mac's IPv4 address on the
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
node host/macos/profile.mjs _build/alice.peer.sock \
  "$PRIVATE_DIR/alice.unlock" "$ACCOUNT_ID_HEX" "$PRIVATE_SEED_FILE"
```

The default profile resolves `ap.garden.playbit.app` on the host and sends its IPv4 address and DNS name to the guest. The guest verifies the public chain against Amazon Root CA 3, checks the name during TLS, and signs the same name in the account challenge. Run the profile command again on the next boot to refresh DNS. A custom test relay takes four additional arguments after the socket, `HOST PORT TLS-NAME CA-PEM`. The Go host client defaults to the same public endpoint using the system trust store.

Use an owner-only directory for the host unlock file and a mode-0600
seed file containing the 16-byte Playbit account secret in hex. Enrollment
creates the 32-byte host unlock key exclusively. Retrying with the same
credential and key is supported. On subsequent boots, omit the account ID
and seed file. The cell reports `Garden AP profile unlocked` after checking
the tag and committing a first enrollment. Socket write completion alone
does not establish that the guest accepted the profile.

On the author run `_build/garden src -n alice publish "$ROOT"`. On the
other Garden run `_build/garden src -n bob add "$ROOT"`, then
`_build/garden src -n bob status "$ROOT"`. Publish and a cache-miss Add select the active topic. An Add that finds
the program locally leaves the prior topic and uses the installed copy. The source owner can pin multiple versions on disk.
A completed Add builds and runs offline with `_build/garden run -n bob -w 3 "$ROOT"`.

## Discovery and recovery

The recipient broadcasts one encrypted ASCII question mark on join and
when a peer appears. A publisher on this root replies with a directed
encrypted ASCII H. The recipient selects the first responding peer and
starts a fresh inventory. Both endpoints send each [source-pack v1
record](../docs/source-pack.md) as one directed authenticated payload.
A publisher serves one active requester. Concurrent requests from other
peers receive a directed REFUSED. Membership changes, stream loss, relay
restart or an unavailable destination terminate that conversation. After
rejoining, an outstanding Add starts a fresh inventory from the verified
objects in the recipient's store. Three consecutive unsuccessful admissions
mark an outstanding Add as failed and return the adapter to waiting for
the next Publish or Add. A locked profile accepts another unlock attempt.
The source store remains usable when the adapter closes.

## Account custody and vault direction

The guest signs the Garden login proof. The AP cell stores the encrypted
credential in a variable-sized persistent root of its named profile. Its
object blocks stay on this replica. The root table contains the object
reference. The Mac supplies an unlock key over the profile port at boot.
The binary, source graph and kernel command line contain no account secret.
A host process able to control this VM or read both the disk and its
unlock key can access the credential.

For this VM adapter the encrypted object is 80 bytes. It contains a
32-byte random enrollment salt followed by AES-256-GCM ciphertext and
tag over the 16-byte account ID and 16-byte account secret. Its encryption
key is HMAC-SHA256(host unlock key, salt). Each newly sealed record gets
a fresh salt. The nonce is 11 zero bytes followed by 01 and the associated
data is the ASCII string `garden.ap.profile.v1`. An existing authenticated
record accepts only its enrolled account and secret.

Garden's planned vault occupies a dedicated disk partition or segment.
On hardware, Garden prompts locally and derives the vault unlock key from
the password with a per-vault salt and a memory-hard password hash. The
format must retain the salt and KDF parameters. Argon2id provides a
specified derivation and interoperability vectors. In a VM, the host
stores a random unlock key and provides it at boot without a guest password
prompt. The Playbit credential lives inside the unlocked vault in both
forms. Disk layout, hardware KDF tuning, recovery and rotation remain
design work. [Argon2 specification](https://www.rfc-editor.org/rfc/rfc9106.html)
