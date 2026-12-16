# Post-quantum cryptography migration

The first post-quantum change in milestone 13 is hybrid key exchange on
Garden-to-AP QUIC. An observer can record a connection today and keep it
for years. A relay can likewise retain encrypted filesystem keys. Migrate
those two uses first. Use ML-DSA for new signing roles. Require both
signatures wherever an existing role needs a dual-signature transition.
Reserve the decision on a hash-based release key for the targets on which
Garden controls the update verifier.

The December 2, 2026 joint statement urges faster migration and identifies
no specific broken algorithm. The UK NCSC assessed the published lattice
research as posing no practical threat to ML-KEM or ML-DSA.
[CISA joint statement](https://www.cisa.gov/news-events/news/joint-statement-recent-advances-cryptographic-and-cybersecurity-capabilities) ·
[White House copy (PDF)](https://www.whitehouse.gov/wp-content/uploads/2026/12/Encryption-Statement.pdf) ·
[NCSC assessment](https://www.ncsc.gov.uk/news/ncsc-statement-on-recent-post-quantum-cryptography-research)

## 1. Garden-to-AP QUIC

Require the TLS 1.3 group **X25519MLKEM768** for the packaged G guest's
`garden-ap/3` connection. This
combines X25519 and ML-KEM-768 so the exchange remains confidential while
either component holds. Enable the group on the Go AP first, then ship
the guest requirement. Each provider must enforce it or refuse those
connections. HTTP/3 reads from the configured public origin have their
own TLS policy. The AP certificate and account proof still authenticate
peers with classical signatures at this stage. [Current guest profile](quic.md#native-g-provider) ·
[AP protocols](../ap/protocol.md) · [TLS group and wire encoding](https://datatracker.ietf.org/doc/html/rfc10024#section-4.1)

**Accept**

- Run two real G guests against the independent Go AP. Sign in, transfer
  a source root and upload a blob on the same connection. Observe group
  `0x11ec` on both endpoints and on a resumed AP
  connection with a fresh hybrid exchange. Pass the ML-KEM known-answer
  vectors and compare the TLS encoding with the Go peer. [ML-KEM standard](https://csrc.nist.gov/pubs/fips/203/final)
- Exercise a fragmented ClientHello (the client share alone is 1,216 bytes),
  QUIC Retry and handshake packet loss. Record handshake bytes, elapsed time
  and peak provider memory against the classical baseline. The 256 KiB
  echo must reach 128 KiB/s. Peak provider memory must stay at or below
  64 MiB in both the bulk and four-connection runs. [QUIC budgets](quic.md#native-g-provider)
- A classical-only AP, an invalid certificate or a wrong DNS name fails
  before admission. A ticket from a classical session cannot authorize
  early data under the new policy. With an eligible ticket, replaying the
  early prefix leaves relay membership unchanged until the server verifies
  the client's Finished. [Two-Garden fixture](../ap/guest.md#run-two-gardens) ·
  [Resumption contract](../ap/protocol.md#token-lifetime-and-reconnect)
- Before requiring the group in a guest release, confirm that the deployed
  AP negotiates it with Garden's trust anchor and authenticated sharing
  and PUT both work on that connection. Qualify the separate CDN using HTTP/3.

## 2. Private filesystem membership

Deliver hybrid recipient key wrapping **in filesystem step 7**, before
personal data uses the format. The owner wraps each fresh epoch secret to
each enrolled device with HPKE base mode using MLKEM768-X25519 (X-Wing),
HKDF-SHA256 and AES-256-GCM. Both private components are required to open
a wrap. Version 1 pins the reviewed draft encodings and has a 1,169-byte
wire record. [Vault wrapping profile](vault.md#filesystem-membership-keys)
The TLS combiner depends on the handshake transcript and is specific to
TLS. Use ML-DSA for the new owner and writer signing roles. Keep epoch
secrets and device private keys in the filesystem's vault compartment.
[Step 7 acceptance](file_system_plan.md#7-share-an-encrypted-filesystem-between-accounts) ·
[TLS combiner scope](https://datatracker.ietf.org/doc/html/rfc10024#section-6) ·
[ML-DSA](https://csrc.nist.gov/pubs/fips/204/final)

The account introduction below applies to account-bound invitations.
For [offline founding](spaces.md#permanent-identity), bind the first
policy to the exact foundation and device credentials. Test the same
writer and recipient proofs without an account attestation. Verify
[signer replacement](spaces.md#replacing-the-signer) separately from
account key rotation. Apply the [format checks](#format-compatibility)
to foundations and transitions before use.

```mermaid
flowchart LR
    O["Owner vault"] -->|"Targeted signed offer"| B["Recipient"]
    B -->|"Explicit signed acceptance"| P["Playbit"]
    P -->|"Signed verifiers bound to the exact offer"| B
    B -->|"Receipt and device possession proof"| O
    O -->|"Wrap epoch key for Ben's enrolled device"| R["Relay or retained store"]
    R -->|"Authenticated wrap"| V["Ben's vault"]
    V -->|"Working key"| F["Ben's filesystem cell"]
    R -->|"Encrypted records and blobs"| F
```

**Accept**

- An independent implementation opens Garden's wrap and Garden opens its
  fixture for the same enrolled keys and context. The enrolled device
  opens a retained file offline after restart.
  Substituting the device, filesystem, epoch, key use or suite version,
  or supplying only one private component, yields no usable epoch key.
- Playbit issues an account-key attestation only after the named recipient
  explicitly accepts the owner-signed offer. A different authenticated
  account, bootstrap, issuer, offer nonce or substituted signing key cannot
  start device enrollment. A fresh challenge requires the recipient's
  unwrapping, writer and account keys. Enrollment alone leaves file access
  closed until the owner publishes policy and recipient wraps.
- Create and write a filesystem offline under founder key A. Rotate to B
  before the first share. After the named recipient accepts, use the
  Playbit-attested B to recertify the original founding device. The reader
  must open the earlier files and reject a different device, account or
  genesis head. After another founder rotation, regenerate the delivery
  offline and reopen the same history on a replacement device.
- Save another file without changing membership and export a fresh delivery.
  Remove its last complete group or swap two complete groups. The reader
  must refuse both packages, accept the intact retry and reopen the new
  file offline. [Signed delivery inventory](store.md#private-membership-records)
- Anyone with the recipient public key can produce a wrap. Supply a valid
  wrap of a different secret for the right recipient and epoch. The vault
  must reject it against the owner's signed commitment before installing
  a key. Check the chosen ML-DSA parameters against independent vectors
  and reject an owner-policy signature presented as a writer signature.
- Remove one account and rotate the epoch. Every continuing device opens
  a new file. The relay, a nonmember and every removed device fail with
  the retained wraps and ciphertext, even if the removed device kept its
  old keys. A replacement device recovers the authorized history from its
  own wraps. A forged owner transition or writer signature advances no
  durable head. Exercise the step 7 offline-writer and revocation cases.
- Import a folder from Personal into Team with a link to a target outside
  the copy. The operation returns `Denied`, leaves the old Team binding
  intact across reboot and makes no request for that target. Remove the
  outside link and retry. The Team reader opens the remapped internal link.

## 3. AP and account authentication

Playbit enrolls, rotates and recovers the account credential. The AP verifies
one sign-in challenge on stream 0 of the v3 connection. An enrolled account
must supply both Ed25519 and ML-DSA-65 signatures over the same account,
verifier and challenge. Accounts with an existing Ed25519-only verifier can
still sign in with their current key. Sharing and uploads use the admitted
connection. [Playbit account authority](https://github.com/playbit/archipelago/pull/1160) ·
[Garden AP verifier](https://github.com/playbit/garden-ap/pull/7)

Migrate the AP's TLS authentication with the operator of its trust anchor.
[AP login proof](../ap/protocol.md#email-sign-in) ·
[Account key custody](sharing.md#sign-out-and-the-authority-gate)

**Accept**

- Enroll, sign in, upload, rotate, recover on a new device and revoke a
  disposable account. Verify that the AP checks both signatures against the
  account’s public verifier and rejects a proof for another account, server
  name or challenge. After cutover, an old credential or incomplete dual
  proof fails. Revocation invalidates sessions and resume tokens within the
  [existing admission deadline](../ap/protocol.md#token-lifetime-and-reconnect).
- On a fresh guest, verify a PQ handshake signature using a chain with PQ
  signatures back to the configured anchor or a securely provisioned
  pinned key. Reject a classical-only path under the new policy, including
  when a cached ticket predates cutover. Verify the guest still rejects a wrong
  hostname or untrusted signer. Record account and server cutover separately.

## 4. Published symbols

Defer this milestone until Garden defines who owns a published name,
who may update it and how a new follower authenticates its publisher key.
People can already install source by hash and run the pinned revision offline.
[Published-name design questions](project.md#7-open-questions)

Once that design is in place, use ML-DSA to sign the publisher's binding
of an owned symbol to an available source hash. Include the version
and signed update order so a follower can detect replay after restart.
[Published symbols and boot by hash](source_plan.md#sharing-and-boot-from-a-source-root)

**Accept** Publish two revisions, follow the second and reboot. Replaying
the first, substituting another hash or signing with another publisher's
key leaves the follower's head intact. Install the first revision explicitly
by hash with no publisher signature and reopen it offline.

## 5. Garden release signing

When Garden distributes updates under its own offline release key, evaluate
SLH-DSA for the release manifest. Its hash-based design gives that key a
different security assumption from the online ML-DSA keys. Identify where
each target first authenticates the Garden verifier. macOS authenticates
the distributed app through Developer ID. The Pi 5 secure-boot chain uses
RSA-2048 in stages below Garden. [SLH-DSA](https://csrc.nist.gov/pubs/fips/205/final) ·
[Mac distribution](vzrun.md#9-gardenapp-by-itself) ·
[Pi boot chain](https://www.raspberrypi.com/documentation/security/security-architecture.html)

**Accept** On each supported release target, verify an authentic manifest
and image offline. Reject a changed image, a revoked signer and a replayed
release below the accepted version floor. Exercise key replacement and a
failed trial boot that recovers to an authorized good image. Record the
parameter set, signature bytes, verification time, peak memory and the
earlier trust stages before fixing a verifier in hardware. If a target
has a classical platform root, report exactly which Garden update the new
signature covers and where the platform still relies on that root.

## Format compatibility

For each new signed or wrapped format, authenticate the format version and
purpose and let the version select one complete suite. Keep AES-256-GCM
for existing symmetric sealing and SHA-256 for existing content identities.
Define which versions may authorize new work and how a person opens stored
data after an upgrade. Record durable formats in the [store contract](store.md).

**Accept with each format** Verify a published vector with an independent
implementation. Reject an unknown or altered version before granting
authority or publishing plaintext. At each version change, open a fixture
from each supported earlier format or migrate it and reopen it after
an interrupted write. Retiring an old suite for new writes must still
leave a documented way to read a person's existing data.
