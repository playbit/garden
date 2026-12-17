# Implementing the Garden file system

Steps 1–6 have acceptance fixtures. Step 7 adds encrypted membership to
the existing namespace and blob protocols. [Filesystem specification](file_system.md)

## Implemented steps

| Step | Contract | Acceptance |
|---|---|---|
| 1. Local blobs | Seal and pin a verified payload and descriptor. Large writes checkpoint 16 MiB extents and publish one manifest on close. | [Multi-extent reads, replacement and recovery](running.md#multi-extent-local-blobs) |
| 2. Local service | Readers pin a revision. Close publishes staged writes atomically. A grant-scoped receipt survives a lost reply. Writable replicas allocate disjoint File IDs. | [Local service and allocation tests](running.md#local-file-service) |
| 3. Namespace | Scoped paths, aliases, reverse lookup, observed deletion and subtree copies use one physical snapshot. Edits, indexes and the receipt publish together. | [Local namespace and cross-mount copies](running.md#local-file-service) |
| 4. Offline resolver | Local and remote edits use the same projection of complete causal groups. | [Resolver fixtures](../src/tests/fs_resolver.g) · [Archive and replay contract](store.md#resolver-groups-grdnfil7) |
| 5. Paired sync | Two explicitly paired instances validate author, scope, birth interval, digest and causal base. Replay after a power cut or lost acknowledgment preserves the namespace and indexes. | [Paired sync and crash recovery](running.md#paired-filesystem-sync) |
| 6. Retained blobs | The local provider accepts authenticated, resumable uploads. After a durable receipt a fresh, signed-out reader can fetch the verified blob with the publisher offline. A public range ID authenticates independently readable chunks that survive reboot. | [Range acceptance](running.md#verified-public-range-reads) · [Two-store acceptance](../ap/guest.md#retained-blob-acceptance) · [Retention contract](../ap/protocol.md#retained-blobs) |

### G blob constants

A G blob constant names a public blob by its Blob ID. A put retains the
bytes and marks them public on the instance. Init verifies the executable's
ordered blob slots before startup. Installing by source hash pins
the closure after the filesystem retains every exported blob.
[Storing, launch and sharing](file_system.md#blob-constants-in-g) ·
[Launch tests](running.md#programs-with-blob-constants) ·
[Offline installation](running.md#install-a-program-with-blob-constants-offline)

## Immutable executable storage

[Cold boot, lifetime and storage comparison](measurements/immutable-executables.md)
· [Disposable replay](../tools/immutable-study/README.md)

**Experiment alongside [portable builds](sharing_plan.md#two-installation-experiment).**
Compare today's [private binary Spaces](store.md#the-binary-cache) with
keeping the same bytes in local immutable blob storage. Can a verified
executable view reuse the payload, retention and collection machinery?
Keep executable admission and page permissions with their existing
owners. Possessing a blob grants no right to run it. Preserve the
privacy of unpublished builds.

Start the filesystem itself from retained content with no running file
or network service. Measure allocated bytes, copies, hashing, cold boot,
launch and shared pages. Interrupt publication, collect while a reader
and a running cell share bytes, then release each independently. Count
the paths that could be deleted. Preserve existing installations and
keep this comparison independent of any new disk format.

## 7. Share an encrypted filesystem between accounts

The mounted storage slice accepts verified membership evidence, persists
pending closes, and replays the selected history through the file service.
A confirmed account can found a private mount on an empty local archive.
Once the mount has a signed body assignment and the device has its epoch
keys, an ordinary file open can fetch and verify the missing bytes.
[Cold file open](running.md#open-a-private-file-from-its-signed-metadata) ·
[Create the first mount](running.md#create-a-private-filesystem) ·
[Durable format](store.md#verified-membership-journal-grdnepc1) ·
[Power-cut acceptance](running.md#mounted-membership-recovery)

The owner sends a targeted invitation. After the recipient explicitly
accepts, Playbit attests to their registered signing key for that offer.
The owner verifies the attestation and the account-bound device challenge
before publishing the new roster. The first-reader operator flow closes the
founding epoch, preserves the owner as writer with a fresh interval, and
delivers both addressed epoch wraps and the signed groups in the founding
close. Repeating delivery also transfers admitted writer groups from the current
epoch, so a reader can sync later saves at the same membership head. An online
founder can retain the encrypted file bodies with the blob provider. The joined reader fetches the note on first open and can
reopen it offline. Removing an account closes the epoch for all its devices.
Each continuing device receives its own hybrid wrap for the successor, keeps
its role and subtree, and can open new files. The operator can invite the first reader and
replace an enrolled device after a fresh acceptance. The replacement keeps
the same role and subtree and receives its own wraps for retained history. Person-facing create, join and removal are still open.
[Invitation exchange](running.md#verify-an-invited-device)

Keep the account flow above as one way to attest to a recipient.
[New personal Spaces](#offline-founding) can begin signed out. Use
the same membership history, epoch rules and mount path after local
creation, direct enrollment or an introduction through Playbit.

Specify the membership and epoch protocol, reader and writer grants, device
enrollment/recovery and authenticated encryption before enabling encrypted
sharing on personal data. Define which authorized edits from an earlier
epoch can be admitted after revocation and how a person recovers refused
offline work. Transport encryption alone leaves a relay able to read the
contents. Exercise E2EE through a relay holding only ciphertext. Apply
the same namespace resolver inside the authorized endpoints.
[Account custody](../ap/guest.md#account-custody) ·
[Filesystem authority](file_system.md#1-identities-sharing-and-authority)

Wrap each epoch secret separately to each enrolled device with a reviewed
hybrid recipient encryption suite. Bind both public components to the
device at enrollment. Use ML-DSA for owner policy and writer groups.
Version 1 binds HPKE MLKEM768-X25519, HKDF-SHA256 and AES-256-GCM.
Verify both directions against Go before persisting a personal filesystem.
[PQC milestone and interoperability tests](pqc_plan.md#2-private-filesystem-membership)

**Accept** Anne and another account sharing one filesystem, plus a third
account with a Blob ID and no membership. Members can sync, open content
and perform scoped reverse lookup. The third can get ciphertext but cannot
read names, keys, backlinks or plaintext. A read-only member's attempted
write is rejected on receipt. Test member removal with an offline writer,
key rotation, cross-domain subtree copy and reopening retained files offline.

With retained ciphertext, verify that either private component alone
cannot open the wrap and that substituting a device or epoch fails.
After rotation, a continuing device opens a new file and every removed
device fails with its old keys. Enroll a replacement device and open the
authorized history offline with its own wraps.

Include repeated references to one source blob. Verify that the copies
reuse the resealed descriptor in the destination and preserve content times.
Fail a reseal midway and verify that the old destination remains visible.
Copy a tree from Personal into Team with one internal alias and one link
to a private file outside the tree. Give a recipient only Team access.
The shared copy returns `Denied` before resealing or publishing any
destination changes. Repeat with separate authority to the external file
and with that file deleted. Each attempt makes zero requests for the
target. Remove the external link and repeat the copy. The Team-only
recipient can open the remapped internal alias after restart.
Complete the child-edit and direct-parent-edit delete scenarios end to end.

For a program that uses a private shader, give a nonmember only the
program hash and inspect the relay and recipient for disclosure. Explicitly
export the shader and repeat the offline installation test. Removing one
pin must preserve the bytes while another program or a running cell uses them.

Before persistent deployment, record encodings, limits, version checks
and compatibility in the [stored-data contract](store.md). Record open
cryptographic and format choices in the [filesystem specification](file_system.md#9-decisions-before-freezing-formats).

### Offline founding

Start on an empty disposable archive with an unlocked local vault.
Keep the existing reservation and one publication point in
[creation](../src/sys/fs/create.g) and the [journal](../src/sys/fs/membership/journal.g).
Change the source of authority for new mounts.

1. Reserve the empty archive durably before generating keys. Record a
   fresh creation nonce and the initial allocation. A retry resumes
   exactly that attempt. An unrelated request cannot claim it.
2. Use the [vault reservation](vault_plan.md#offline-space-credentials)
   to obtain the founding public key. Derive the [Space identity](spaces.md#permanent-identity).
   Put writer and recipient keys, role, root scope and allocation in the
   first roster. The founding authority signs policy 1 binding that
   identity, the roster and epoch commitment. Omit the self-invitation,
   account certificate and verifier directory for local creation.
3. Persist and verify the foundation, signed policy, encrypted roster
   and device wrap. Recheck the selected local credentials. Publish
   the mount anchor last, then replay through the ordinary verifier.
   Keep the anchor distinct from the latest accepted policy checkpoint.
4. Cut power at each durable boundary. Before activation, ordinary opens
   fail. Retrying yields one identity and one active mount. After
   activation, write a file and reopen by FileRef offline after restart.
   Verify lock, removal and [signer succession](spaces.md#replacing-the-signer).
   The local disk can still hold decoded data. Keep the [current storage
   limitations](file_system.md#creating-the-first-private-mount) explicit.

Repeat the [private saved program trial](running.md#create-a-private-filesystem)
on the new mount. Keep the original Source pin separate from the FileRef.

Prove possession before admitting a second device. A paired Channel
alone grants no access to the index or keys. Test offline edits on
both devices and [sync after disconnection](spaces.md#implementation-plan).

### File ID allocation

Before committing to another format, compare the [current disjoint
intervals and external ledger](store.md#resolver-groups-grdnfil7) with
random 128-bit File IDs and IDs derived from immutable signed birth
evidence. A derived ID needs a unique input independent of the new ID
and must avoid a circular dependency on the group's signature.

Exercise restored disks, writable clones, simultaneous offline births,
retry after a lost reply, deliberate duplicates, interval exhaustion,
epoch changes and delete followed by path reuse. Preserve one root,
stable references on move, new identities on copy and detection of
incompatible births. Show separately what still prevents reuse of
publication IDs and receipt IDs. Removing File ID ranges alone may
leave another reason for the host ledger.

Measure bytes per file, index, resolver fact, signed group, FileRef and
message, plus replay time and peak memory. Count the allocator, boot and
roster logic each design actually deletes. Keep current IDs for the
founding trial. Before changing durable bytes, version the affected
formats in the [store contract](store.md), specify how existing mounts
and their FileRefs survive, and test interrupted upgrade and reopen.
