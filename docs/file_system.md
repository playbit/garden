# The Garden file system

A file gives a stable identity and a name to a replaceable blob. It can also
have children. A photo album can have its own contents and contain photos.
Replacing the album's contents leaves those photos in place.

The G service `sys.fs` implements scoped paths and File ID lookup,
snapshot listing, conditional publication, durable close receipts and
immutable payload grants. Its local namespace supports aliases, move,
copy and observed deletion. The shared-filesystem acceptance case adds
two people editing offline, reconnecting and seeing the same files,
bytes and names, including work that raced with deletion.
[Implementation plan](file_system_plan.md) · [Local publications](store.md#local-file-publications) ·
[Blob storage](blobs.md) · [Source sharing](sharing.md) · [Step 7 membership design](#membership-and-epochs-step-7-design)

## 1. Identities, sharing and authority

| Identity | Meaning |
| --- | --- |
| Filesystem ID | One personal or shared namespace, with one permanent root file, a membership policy and an encryption policy. |
| File ID | A positive 8-byte `int64`, stable and never reused within its filesystem. A move preserves it. A copy allocates a new identity in the destination. Zero is invalid. |
| File reference | `FileRef = (fs_id, file_id)`. The pair identifies one file across Gardens. An alias stores this pair even when both entries belong to the same filesystem. A handle supplies the filesystem identity for local operations. |
| Blob ID | SHA-256 of the canonical stored revision descriptor. It identifies immutable contents and their immutable metadata. Many files can refer to it. |
| File handle | A capability issued by the filesystem cell. It binds the service session, file identity, scope, access rights and, where applicable, a pinned revision or private edit. |

Every file belongs to exactly one filesystem and has one containment parent,
except the root. Only the root lacks a parent and name. A person's desktop
may present several roots together. Opening a root requires a grant.

For [standalone projects](running.md#paired-filesystem-sync), create the
filesystem at the intended sharing boundary. Give Weather its own
root before the first edit. The default filesystem can keep Clock private.
All dependencies are recorded at publication, including a required
parent that another peer may still need to fetch.

```mermaid
flowchart LR
  I[Init] -->|default| C[Clock archive]
  I -->|project selector| W[Weather archive]
  W -->|births 100 and 101| P[Empty Weather replica]
  W -->|edit 101 with last birth as parent| P
```

A subtree grant inside a mixed archive still cannot export history that
depends on private edits outside the grant. Never drop those parents.
An independent history at an authorized checkpoint would need verifiable
initial bindings, identities, concurrent heads, grants and evidence for
a writer returning with an older base. A copy into a new filesystem
assigns new FileRefs and cannot establish that history.
Filesystem membership is the unit of inter-account sharing and end-to-end
encryption (E2EE). Moving a file inside it preserves the audience. A move
between roots of different filesystems fails with `CrossFilesystem`.
An authorized copy publishes a new identity into the destination audience.
Different filesystems can issue the same numeric File ID. Offline writers
of **one** filesystem must allocate disjoint IDs and survive restart
without reuse. Reserving disjoint ranges for replicas is one possible
allocator. Access to an identified file comes from a capability.

Within an instance a holder can delegate a narrower file or subtree handle.
The grant determines which identities can be reached and which operations
are permitted. Resolving a name, alias, backlink or client-supplied ID
uses only grants supplied to the caller's service session. Crossing a
filesystem through an alias requires an independent grant covering the
target and the requested operation. An app with a subtree grant receives
neither the filesystem key nor an account-wide catalog. A grant to mutate a
file's contents and a grant to change its binding in its parent are distinct.
The latter is needed for move and delete.

A caller holding `std.fs.Root` can open a fresh session rooted at a File ID.
`std.fs.subtree` permits the operations the mount authorizes there.
`std.fs.readonly` further restricts the session to reads.
[`std.fs.snapshot`](#6-read-views-and-errors) also pins the subtree as it
stood at admission. The filesystem worker enforces this choice for the
lifetime of the session, including when its Channels move to another cell.
All three sessions still require current membership on a private mount.
Passing a session gives no ability to attach another one.

For example, give a trainer a snapshot of the samples and ordinary
access to a separate results subtree. The trainer can copy samples into
results. Copying into the samples, renaming or deleting a sample and
publishing a write there are denied. Choose disjoint subtrees so the
writable grant cannot also reach the samples. A subtree includes the
selected file's children.

```mermaid
flowchart LR
    C[Caller] -->|snapshot · samples ID| F[sys.fs]
    C -->|subtree · results ID| F
    F -->|Two private sessions| C
    C -->|Input and output sessions| T[Trainer]
    T -->|Read sample on input| F
    T -->|Save model on output| F
```

`sys.fs` serves both file and blob requests in the guest. Its file
interface resolves names under a root grant. Its blob interface seals,
retains and serves immutable data independently of any filename. Init can
give a client access to one pinned payload without giving it a filesystem
root. The remote provider supplies global storage and transport. One
local cell owns the cached bytes and their retention across both interfaces.
`sys.fs` serializes namespace publications on its instance. Init gives it
storage and service endpoints and distributes scoped client endpoints.
The G client library speaks the file protocol over Garden channels. The
service owns handles, publication, snapshots, conflict resolution and
indexes. It uses the underlying space and KV facilities for local storage.
A cell crash drops uncommitted writers. After a service restart, clients
reopen through a fresh session. Old session tokens cannot designate new
handles. Bedrock supplies isolation, capabilities, memory, channels
and durable commits. File operations are requests to the service. Passing
a file capability to another cell can delegate at most the original
rights and scope. Filename parsing and file policy live in G.
[G service precedent](../src/sys/clipboard.g) · [Store boundary](store_plan.md#1-the-layers)

```mermaid
flowchart TB
    A["G app with a file capability"] --> C["sys.fs · G filesystem cell"]
    C --> N["Per-filesystem facts and derived indexes"]
    C --> B["Immutable blob staging and local cache"]
    N --> S["Garden spaces · atomic local commit"]
    B --> S
    N <-->|authorized namespace sync| P["Another member's fs cell"]
    B <-->|put or fetch by hash| G["Global blob store"]
```

### Membership and epochs (step 7 design)

Anne owns Team. She grants Ben write access in epoch 1. Ben saves
`report` as “draft” in group **B1**. Anne receives and validates B1. Ben
disconnects, opens that revision and saves “field notes” in **B2**. His
local close succeeds. Anne removes Ben. She signs the end of epoch 1,
including B1 and its dependencies, and starts epoch 2 with fresh keys
for the remaining devices. She edits the same file to “final” in **A2**,
based on B1. Ben reconnects with B2 and his epoch 1 signature.

| What a continuing Team replica receives | What it does |
| --- | --- |
| The epoch change, then A2, then Ben's old groups | Verify Anne's signed history. Fetch any missing group named in the close. Admit B1 even if its first delivery is after Ben's removal. Admit A2 once B1 and the epoch 2 grant and key are available. Refuse B2 because its identity and digest are absent from the signed close. |
| B1 and B2, then A2, then the epoch change | With epoch 1 still open locally, check Ben's grant and project both saves. A reader can see “field notes”. Hold A2 pending its epoch. On learning the close, withdraw B2 and any group that depends on it. Project B1 and A2. |

Both replicas end with the same File ID and “final” as its sole body head.
Reverse lookup for the “field notes” blob returns no Team file. An already
pinned read can finish its revision. Ben's device can verify that the close
excluded B2 without receiving A2 or a key to epoch 2. Ben could produce
the same signature tomorrow with his retained key. File times, arrival
times, local close receipts and relay acknowledgments cannot date that
signature relative to removal. The close applies to continuing writers
too. Their unseen saves need recovery on the same terms as Ben's.

#### Who may grant access

One owner device serializes membership changes for a filesystem in this
version. The invitation authenticates the filesystem ID and its founding
membership signing key as Anne's, using a verified account-to-key binding.
Anne signs a targeted offer containing Ben's account ID, a fresh nonce and the
digest of the complete bootstrap. Ben explicitly accepts that offer with his
Playbit account signing key. Playbit checks the authenticated account and
both signatures, then signs both registered verifiers and the offer digest.
Ben checks the issuer pinned for his environment and pins the exact bootstrap
he accepted. Anne checks the receipt against her outstanding offer and policy
head. Her encrypted one-use challenge requires Ben to unwrap with his device
recipient key and sign with his account and ML-DSA writer keys. Only Anne's
subsequent signed policy grants access.
If Anne creates the filesystem offline under signing key A and first shares
it under B, Playbit attests to B when Ben accepts. B signs the original
device ID, which commits to its filesystem, account, writer key and hybrid
wrapping key. Ben checks both the enrollment signed by A and B’s certificate
for that same device before retaining the founding roster. The first signed
successor keeps B’s certificate for later device recovery.

The first-reader operation closes the founding epoch only when every local
publication can be admitted without settling a conflict. Anne assigns
herself a fresh, disjoint writer interval and grants Ben read access at
the root, including retained history. After a restart she can regenerate
the policy and key package for the same enrolled device.

```mermaid
sequenceDiagram
    participant O as Owner Garden
    participant A as Owner archive
    participant R as Reader Garden
    O->>A: Commit signed successor and owner roster cache together
    A-->>O: Recover committed policy after restart
    O->>R: Sealed policies, encrypted rosters and two addressed epoch wraps
    R->>R: Check owner chain and both epoch commitments against accepted invitation
```

To replace a device, the owner selects its previously enrolled ID and
offers the current head to the same account. After Playbit attests the new
acceptance and the fresh device proves possession, one policy retires the
old ID and preserves the role and subtree on the new ID. The owner can
regenerate the signed history and wraps after restarting.

```mermaid
sequenceDiagram
    participant O as Founder
    participant P as Playbit
    participant N as Replacement Garden
    participant D as Previously enrolled devices
    O->>N: Offer at current head for the selected account
    N->>P: Accept the exact offer
    P-->>O: Attest registered signing keys and offer
    N->>O: Prove possession of fresh device keys
    O->>O: Retire lost ID and commit successor
    O->>N: Authenticated chain and one hybrid wrap per epoch
    O->>D: Signed close and wraps for continuing devices
```

The owner signs a chain from that founding record. Each successor binds
the filesystem ID, next epoch number, predecessor digest, previous epoch's
close, new roster commitment and fresh epoch key commitment. Verify the
owner signature and every link back to a pinned head before using a grant.
A membership epoch names this signed policy. In paired sync, init supplies
the trusted author, subtree and birth interval for a pull. Here the signed
roster supplies that evidence. The existing **mount epoch** is a replica's
publication identity prefix and may span membership changes.
[Paired filesystem sync](running.md#paired-filesystem-sync)

The private roster binds each account and enrolled device to its verification
and wrapping public keys and role. Readers can open the filesystem and do
scoped lookup. Writers can also sign complete groups in their granted
scope. Each writer grant names the device signing key, subtree root and a
disjoint File ID birth interval for this epoch. Its minimum causal base is
the union of the verified closes through the start of the epoch (empty at
genesis). A receiver must be able to reproduce that snapshot from the signed
groups or a verified equivalent checkpoint. Only the owner key signs policy.
An AP login establishes an account principal. A topic join, upload, display
label or device's claim to belong to that account confers no file rights.

An ordinary offline remount keeps the enrolled device key. Init provides
a fresh mount epoch. For shared groups, derive the resolver's mount author
from a domain-separated hash of the filesystem ID, device key ID and that
mount epoch. The device signs that epoch and a never-reused sequence in each group.
A peer recomputes the prefix and checks the enclosed publication identity.
Thus one device cannot claim another's prefix simply by copying its mount
epoch. A remount can edit an existing file while Anne is offline. For
births it consumes a fresh subrange of its enrolled interval from the
existing ledger outside the restorable disk. Exhaustion stops births.
Use fresh disjoint intervals at the next epoch, including for continuing
writers, so withdrawn births cannot lend their IDs to later files.
[File ID allocation](store.md#resolver-groups-grdnfil7)

A change to the roster, including a role downgrade, closes the epoch.
Removing an account excludes **all** its devices. Generate an independent
random epoch secret and wrap it only for devices on the new roster. Each
device has a hybrid recipient key with classical and post-quantum components.
Bind each authenticated wrap to its version, recipient, filesystem, epoch
record and key use. Check the unwrapped secret against the signed
commitment before use. A new reader receives the read keys and signed
history needed to replay the filesystem and open its retained revisions.
Tell the owner that granting membership includes that history. Local
subtree handles can narrow what an app sees.
Removal protects records and payloads sealed under epoch 2's keys. A
continuing writer who has yet to learn of the close can still save and
send an epoch 1 edit *after* Anne removes Ben. Ben can decrypt its name
and bytes. Withdrawing it on receipt of the close cannot recall plaintext.

Enroll a replacement device with fresh device keys, explicit owner approval,
an authenticated current head from the owner, and fresh author and birth
allocations if writable. For a lost device, remove its enrollment in the
same transition. The replacement recovers from retained ciphertext and
its own wraps. Restoring an old disk never licenses a second writer
with the same allocation. Persist the highest verified policy head and
refuse to roll it back on replay. After loss of that state, bootstrap
again. Two owner-signed successors to one predecessor are evidence of a
fork. Stop advancing the shared view,
surface both records and require owner reconciliation. A disconnected
replica can establish only the latest head it has learned.

#### Creating the first private mount

The operator selects the creation service for one boot of an empty archive.
The vault supplies the confirmed owner's account verifier. The filesystem
derives its logical ID from the physical archive ID, account credential and
founding writer interval. It commits this choice on the empty archive before
allocating vault keys. Every retry uses the same keys and interval. The first roster grants that device write access at the
root, restricted to the chosen interval for births.

```mermaid
sequenceDiagram
    participant C as Creation service
    participant V as Owner's vault
    participant A as Local archive
    C->>A: Reserve the empty archive for this account and interval
    C->>V: Enroll writer and recipient keys for the confirmed account
    C->>V: Sign first policy and invitation, wrap epoch key to this device
    C->>A: Save verified encrypted roster and signed policy
    C->>V: Recheck account selection and device keys
    C->>A: Commit immutable owner pin
    C->>A: Replay policy and verify root write grant
```

The pin makes the prepared records visible to ordinary filesystem mounts.
Once the reservation commits, a power cut leaves the archive closed to
ordinary mounts until that owner completes creation. The first physical
journal slot identifies the format, so an older service also refuses the
reserved mount. After the pin commits,
the normal service can reopen the signed policy and addressed wrap offline. The creation boot admits no file sessions. Boot a regular
filesystem with a subrange of the signed allocation to create files.
The relay receives encrypted records and file bytes. Each enrolled endpoint
retains decoded revisions in its private record store. Anyone who can read
the underlying disk image can read those local bytes.
[Development boot procedure](running.md#create-a-private-filesystem)

#### What a recipient admits

1. **Close the old epoch.** The owner commits to the exact set of complete
   groups it admits at the close, identified by publication ID and digest
   of the signed statement below. For conflicting claims it may choose one
   consistent branch or omit them all. A dependency must be in that set
   or in an earlier close on the same chain. Bind the close to the filesystem
   and the epoch record it closes. Preserve the owner-signed close and its
   full set encrypted for the closing epoch. An old member can then verify
   inclusion or absence without a new roster or key. An incomplete set
   proves neither. Persist the close, successor and recoverable key wraps
   before announcing the transition. Retrying it publishes the same successor.
2. **Authenticate the group.** The author signs a domain-separated,
   versioned statement binding the filesystem, membership record digest,
   account/device, mount epoch and sequence, scope, exact causal identities
   and their statement digests, and digest of the complete group, including
   its blob references. Verify the roster commitment and device signature
   for the epoch **of the group**. A group can depend only on eligible
   groups in its epoch or its predecessors. Its signed base must include
   every ID and statement digest in the writer grant's minimum base.
   If the group omits one, refuse it. If the recipient lacks a named
   dependency or checkpoint, fetch it before evaluating the group.
   Require a writer grant covering the operation. A reader can construct a
   valid encryption tag and sign with its own device key. Its group still
   fails the writer check on every recipient.
3. **Validate in the author's view.** Decrypt and authenticate the whole
   record, match all signed fields to the enclosed group, then apply the
   paired receiver's filesystem, birth interval, digest, structural and
   causal-base checks. Verify the signed operation root is the device's
   grant root or a physical descendant of it in that snapshot. Validate
   the operation's rights and effects under the **operation root**,
   including the file, affected parent bindings, inherited fields and
   observed deletes. A local Drafts handle under a Team writer grant can
   save inside Drafts. A reference through an alias cannot establish
   physical containment. A move out of Drafts before grant issuance is in
   the minimum base and prevents a new Drafts writer from editing that file.
   A valid signature alone cannot introduce a birth outside the allocation.
   Hold incomplete records, unknown epochs and missing dependencies outside
   the projection. Bound pending storage and refetch on overflow. Refuse
   invalid signatures or tags, insufficient rights and groups whose causal
   base includes a known refused group.
   Namespace admission can precede fetching the referenced payload.
4. **Project admitted facts.** In an open epoch a valid group may be visible
   immediately. Once closed, it also needs a match in the signed set.
   Duplicate identity and digest have one effect. Validate competing
   groups independently in their signed bases, even if one arrived first.
   A birth must be fresh throughout its base, including deleted IDs. In
   an open epoch, suspend all otherwise valid groups that claim the same
   publication identity with different digests **or** birth any common
   File ID. Suspend each whole group and its transitive dependents. Retain
   the evidence. A valid close selects at most one variant per publication
   and one birth per File ID across its admitted history. Reject a close
   that selects both. Replays cannot replace a closed choice. Recompute
   from the eligible, dependency-closed groups with the section 5 resolver.
   Publish rows, conditional revisions,
   body heads and both indexes together. At a close, fence old writes and
   withdraw excluded effects before serving a new current view. If required
   evidence is missing, wait for it. Restart resumes at the durable head.
   Equal authenticated histories yield equal views regardless of delivery.
   [Paired receiver](../src/sys/fs/peer.g) · [Group admission](../src/sys/fs/group_wire.g) ·
   [Resolver archive](store.md#resolver-groups-grdnfil7)

**Conditional revisions on encrypted mounts.** Hash the filesystem and
File ID, verified membership head, open-epoch evidence and selected row
and body heads in canonical order. Include the selected values, Blob IDs
and assigning statement digests, even for a direct edit. The open-epoch
evidence is the sorted set of namespace statement digests validated in
their own causal bases, including suspended groups and their dependents.
Keep those digests until the close. Duplicate delivery adds nothing.
At rotation the new head commits to the closed history. Only evidence for
the new epoch enters the open set. Replicas therefore agree even if one
never received the withdrawn save.

At conditional open and again in the serialized publication, compare
`expected_revision` with the current token. This first version can return
`Conflict` after an unrelated shared edit or rotation. A pinned reader
keeps its original bytes. For a wire operation requiring a prior selection,
sign its row and head digest in the author's exact eligible base. The
recipient rechecks that witness in the same base. The client's conditional
token is checked where the client publishes. Selecting different bytes under
one publication ID changes the token. Withdrawing B2 to expose B1 again
cannot revive B1's pre-close token.

**Retry receipts.** Keep the client's request ID, original reply and
recovery pins on the originating device, keyed by filesystem, local grant
root and `(client, sequence)`. Remount reopens that receipt under the same
grant. Sync carries the signed operation root and namespace effects. Remote
admission deduplicates by publication identity and statement digest and
never consults or installs a client retry receipt. Two devices using the
same request ID under Drafts can both publish. Recovering a receipt returns
the original save result even after withdrawal. Its old token still has
to pass the current precondition for a subsequent edit.

```mermaid
flowchart LR
    C["Owner-signed close and grants"] --> V["Verify writer, complete group and base"]
    G["Encrypted signed group"] --> V
    V -->|eligible| P["Project with the existing resolver"]
    V -->|missing evidence| W["Wait or refetch"]
    C -->|exclude a visible group| P
    P --> N["One namespace and index generation"]
    C -->|exclude my save| R["Keep my bytes for private recovery"]
```

**Recover Ben's work.** When Ben saves offline, retain his authored group,
base revision and exact edited bytes locally across reboot. A peer ACK
cannot release the last recovery pin while the epoch is open. On verified
exclusion, mark that save refused and keep it outside the shared archive,
listings, heads, indexes and outgoing sync. Show Ben the affected file and
reason. He can open the retained bytes offline, save a new file in Personal
under his own grant, or explicitly discard them. Keep the pin until that
choice is durable. If later granted write access, he can compare with the
current file and publish a fresh edit with a new identity, current base and
epoch. Never relabel or automatically retransmit B2 as an epoch 2 edit.

#### What leaves an endpoint

Deliver the roster and policy to authorized devices in encrypted envelopes.
Seal the signed namespace group, including names, labels, aliases and blob
references. Seal the canonical descriptor (including content times, length
and payload identity) and the payload. Hash the stored encrypted descriptor
for its public Blob ID. The descriptor authenticates the complete payload
representation. Verify the ID, expected domain, tags and payload binding
before exposing bytes. Bind version, filesystem, epoch and object kind to
authenticated encryption, and the position and extent to any encrypted
chunk. Separate key uses and ensure a fresh key/nonce pair for each seal,
including after a crash or writable fork. A retry can resend identical
ciphertext. The current retained-blob service exposes its v1 descriptor
and raw bytes. An encrypted representation must keep the inner descriptor
and plaintext digest private even from that provider.
[Retained-blob wire](../ap/protocol.md#retained-blobs) ·
[Authenticated encryption](https://www.rfc-editor.org/rfc/rfc5116#section-3)

| Observer | What is visible |
| --- | --- |
| Anne and enrolled Team endpoints | Their authorized epoch history, roster, names, types, content, immediate alias pairs and locally derived backlinks. Apps can open files and query `refs` only through their own grants. A reader can retain plaintext and is refused on attempted publication. |
| Ben after removal | His retained keys and bytes, his refused save and the evidence closing epoch 1. He can still open any epoch 1 traffic he obtains, including a continuing writer's late save. With a known ID he can fetch epoch 2 ciphertext. Its keys, names, contents and derived backlinks remain private to epoch 2 members. |
| Another account with only a Blob ID | Whether the representation is available, its stored length and ciphertext. Guessing a File ID or knowing a plaintext digest gives no key, path, read handle or reverse lookup. |
| Relay and retention provider | Opaque envelopes, routing identifiers, communicating peers, authenticated upload accounts where used, requested ciphertext IDs, repeat requests, sizes and timing. They can infer relationships, delay or omit delivery. File names, plaintext hashes and bytes, alias targets, backlink indexes, roster contents and unwrapped keys stay at endpoints. |

For the section 3 copy of `Personal/Drafts` into Team, the copier reads
the physical subtree under its Personal grant and publishes under a Team
writer grant. Reseal each distinct selected source descriptor and payload
once for Team, preserving content times and repeated references. Publish
all remapped births and indexes together. Team can open the remapped
internal alias. If any immediate target lies outside the physical
selection, refuse the entire shared copy before resealing. The previous
Team binding survives. A separate Personal grant has no effect on that
decision. Copy and sync issue zero requests for the external target.

#### Operations requested from other owners

**Vault.** Keep the owner signing key, device signing and unwrapping keys,
and epoch secrets as key items in the filesystem compartment. Generate keys
and return public keys or handles. Sign by reference. Wrap a secret for an
authenticated recipient and unwrap directly to an item. Derive separate
working keys for bulk sealing and opening in `sys.fs`. Reopen retained items
offline after unlock, report locked or missing items, and retire them when
pins permit. Keep these membership items device-local. An excluded device
could recover a new epoch key if it were marked for account-wide vault sync.
The vault plan specifies compartments, signing and derivation. Generation
and recipient wrap/import need the vault owner's review.
[Vault items](vault_plan.md#items) · [Account tier and sync](vault_plan.md#5-add-the-account-tier-and-sync)

**Account admission and sync.** Supply a verified account ID and an
authenticated binding to each device's public keys, with proof of possession
and a way to authenticate Anne's invitation. Deliver opaque invitations,
policy history and closes, recipient wraps and inventories. Let an endpoint
request missing groups and blob ciphertext by digest after gaps, lost replies
or reboot. On sign-out, notify `sys.fs` to close that account's sessions and
drop working keys. A delivery or retention ACK has no bearing on edit
admission. The AP cell keeps the account credential in its planned vault
compartment. Account/device binding and account-wide delivery need the
account-sync owner's review. The filesystem owns the roster, key recipient
selection, admission and projection.
[Account admission](../ap/guest.md#account-custody-and-vault-direction)

## 2. Bytes and metadata

The blob store has one global address space. Any Garden with a Blob ID can
request its stored bytes. A global put requires an authenticated, signed-in
user account. Putting the same verified representation again is idempotent.
Publishing a file additionally requires write authority in its filesystem.
Local edits can be staged and committed offline. Upload resumes under an
authorized account. A local close and a local durability barrier do not
promise that a remote reader can already fetch a blob.

A file revision descriptor binds its format, logical payload length, a verifiable
payload reference, creation time and modification time. A revision can
reference shared immutable payload bytes. Equal payloads with different
times have distinct descriptor IDs. A new file's first ordinary write sets
both times at seal. A replacement carries forward its previous blob's
creation time and records the new modification time. A copy within the same
encoding domain can share the descriptor and both times. Names, moves,
file type and alias edits leave blob timestamps alone. These are content
timestamps. File identity and birth are namespace facts. Clock readings
are never evidence that an offline edit observed another edit.

An entry can have **no blob**. It reads as zero bytes and has absent blob
times. A sealed empty blob has a Blob ID, timestamps and length zero.
Readers can distinguish these states with `info`. Automatically created
ancestors and ancestors restored solely for a surviving child have no blob.

In the [step 7 design](#what-leaves-an-endpoint), the public Blob ID
addresses an encrypted descriptor. On a local miss, a private mount finds
the signed writer statement that assigned the body to this file revision.
The statement names the encrypted descriptor. The mount uses the assigning
epoch’s addressed wrap and checks the size, content times and digest against the
signed revision before returning a handle. Hashing yields between stored
blocks and checks the session before publishing the verified copy. A pinned
iterator handle uses the body selected at its generation. A verified copy supports
subsequent offline opens. An authorized cross-domain copy opens
and reseals the revision for the destination, preserving its content times.

The filesystem keeps blobs needed by a live entry, a dormant alias body, a
pinned reader or mapping, a blob constant of an installed program, an outstanding upload,
or a retained edit needed for merge or recovery. Deletion removes
a namespace reference.
Global retention has its own contract. Local eviction requires a verified
way to reacquire the bytes and must honor active pins and offline writes.
Failure to fetch gives `Unavailable`; corrupt bytes give `Integrity`.
The published revision keeps its identity in both cases. Section 9 names
the remaining encoding and service decisions.

### Local seal and read

A writer starts with empty private contents. The filesystem buffers the first
512 KiB of small offset writes. A write past that buffer moves the prefix
into private storage. Each writer can then update one 16 MiB extent at a
time, revisit earlier extents and leave zero-filled holes. Full extents,
and partial extents when switching, checkpoint under the writer's private manifest.
A fixed directory tracks each spilled writer's manifest.
The file's old revision stays visible throughout the edit.

On a plain project mount an eligible single-file close of up to 96 bytes
stores the complete payload with the file revision and receipt in
[one record](store.md#inline-plain-project-close-grdnfil8). The service
keeps these bytes in memory from the close, or from the replay that
hashed them, so a read takes no store lookup.

Other buffered closes copy the payload into a flat private record.
A spilled writer uses its checkpointed extents. When its body exceeds one
extent, the writer hashes 2 MiB per turn while other sessions can publish.
It checks the request ID, grant and namespace again before taking the
shared publication stage. Both paths hash the stored
payload in logical order, write the v1 descriptor into the first 64 logical
bytes and check it before publication. A new Blob ID indexes the flat child
or its extent manifest under the descriptor's SHA-256. Publishing a manifest
also clears the writer's directory slot in that commit. An existing verified
Blob ID reuses its retained record. The filesystem then publishes the file
revision and request receipt. Recovery retires abandoned manifest owners
and their descendants, including incomplete or damaged edits.

A pin or an open checks the descriptor's ID and length before serving
ranges. The complete raw digest was checked when the blob was sealed,
imported or fetched. It is checked again before a durable retention
receipt, and where a public blob is read without a file handle. The
store checks each 2 MiB block against its hash where it is read, and a
block that fails answers `Damaged`. `std.fs.read` copies small ranges.
`std.fs.maprange` returns up to 2 MiB of a pinned body in one Memory
object and reports the exact byte count at EOF. Long-lived readers can
use `memread` on each reply without consuming mapping addresses. A
caller can reuse a 2 MiB input window with `std.fs.writememory`.
`sys.fs.blobs` retains its 64 KiB sequential append and range
interfaces, and reads flat records created by earlier versions.
[Descriptor and local placement](store.md#private-records-and-local-blobs)

```mermaid
flowchart LR
    W[Offset write] --> B[Buffer up to 512 KiB]
    B -->|eligible project close| I[Publish verified bytes, revision and receipt together]
    I --> P
    B -->|other buffered close| A[Stage payload in flat child]
    B -->|spill| E[Checkpoint extents under private manifest]
    A --> H[Hash payload and check v1 descriptor]
    E -->|close| H
    H -->|new flat blob| T[Publish flat child]
    H -->|new extent blob| M[Publish manifest and clear writer slot]
    T --> F[Publish file revision and receipt]
    M --> F
    H -->|existing verified Blob ID| F
    F --> P[Open and check descriptor]
    P --> R[Read bounded ranges]
    E -->|abandoned| D[Recovery retires owner and extents]
```

### Mapping a whole body

`std.fs.mapping` and `std.fs.mappayload` give a cell the whole body of a
pinned revision as read-only bytes. A first whole mapping of a nonempty
inline body can require a verified copy into a standalone blob and can
fail with `Full`. This keeps the rest of the publication private. Use
`maprange` to read a window without creating a blob. With a separate blob
already stored, the mapping itself requires no body copy. The filesystem
answers with a capability to the
Space its record store keeps the blob in, holding READ and TRANSFER
alone, and the record's size. The client's runtime maps that Space into
its own windows (`recordmap`). A body kept as 16 MiB extents, as every
blob put or fetched is, takes a run of addresses as long as it is, with
each extent's blocks after the last's, so the bytes are contiguous in
either placement. The run is in a TiB of addresses kept for such bodies
(`SYS_EXTENT_VA`), and nothing of the body is opened at the map. The
runtime's fault handler opens an extent's Space and maps its blocks when
the cell first touches it. A cell keeps at most 64 extents open, 1 GiB,
over every body it maps: one more closes the extent it opened longest
ago, which opens again at its next touch. So a body larger than a cell's
windows, or than the guest's memory, maps whole.

```mermaid
sequenceDiagram
    participant C as Client cell
    participant F as sys.fs
    participant S as Bedrock
    C->>F: MAP, the whole body
    F->>S: open the record's Space, clone it with READ and TRANSFER
    F-->>C: reply with the capability and the record's size
    C->>S: read the extents' ids from the manifest
    Note over C,S: the body has its addresses#59; nothing is open or loaded
    C->>S: first touch of an extent faults: open its Space, map its 8 blocks
    Note over C,S: with 64 open, the one opened longest ago is closed first
    C->>S: first read of a block faults
    S->>S: load 2 MiB from the store, check its hash, keep it in the block pool
    S-->>C: the read continues
    Note over C,S: a second cell that maps the body reads the same unit
```

Bedrock loads a 2 MiB block the first time a cell reads it and keeps it in the
block pool, where every cell that maps the body reads the same unit. The
units are charged to no cell. A clean unit can be evicted when the pool is
full and is loaded again at the next read. A mapping copies and reads
nothing of the body, whatever its size, and a read costs 2 MiB of the pool
for each block it touches.
[Measured with a 36 MB body](measurements/blob-map.md)

A mapping's objects are charged to the mapping cell's slot's share of
memory, an entry of 430 bytes each (cell/sys.h, `SYS_MEMORY_SIZE_MAX`):
one for its capability to the body's Space, and
one for each 16 MiB extent it has open, at most 64 for a cell whatever it
maps. Its runtime opens an extent under the body's capability at a first
touch and drops the extent's capability to close it, which gives the
object back. A body of two or more extents takes one small Memory object
of the mapping cell's too, where the fault handler reads the extents'
ids. A Space object is Bedrock's, and what pays for it is each capability to
it, one object of the share of the cell that holds it, so a cell pays for
the extents it has open and for none that another cell opened. The
filesystem pays for the record's handles while it makes the grant, and
for the reply's capability until the client takes the reply, which moves
that charge to the client's slot. A client whose slot has no object left
takes the reply with `SYS_E_FULL` in the capability's place, the
capability released, and the map answers `Full`: the filesystem's slot is
charged for none of it.

```mermaid
sequenceDiagram
    participant C as Client cell
    participant F as sys.fs
    participant S as Bedrock
    C->>F: MAP
    F->>S: open the record's Space, clone it
    Note over F,S: sys.fs's slot pays for both handles
    F->>S: send the clone, close the first
    Note over F,S: sys.fs's slot pays for the clone in the reply
    S->>C: the reply is taken
    Note over S,C: the client's slot pays, or with no room it takes SYS_E_FULL in the capability's place
    C->>S: open an extent under the body's Space at its first touch
    Note over C,S: the client's slot pays one for each extent it has open
    C->>S: drop the extent opened first, past 64 open or with no object left
    Note over C,S: the client's slot has the object back
```

`SHARE_GRANT` (39) is this map for a public blob named by its Blob ID. The
bytes of a [blob constant](#blob-constants-in-g) that the system image
does not hold reach a program that way. `SHARE_MAP` is not this map. It
answers with a copy of a range of the body, at most 2 MiB, in a Memory
object, for the source cell's `garden blob read`, or with the descriptor
alone for a count of zero, for its installation checks. Neither waits
for a transfer, and neither hashes the body.

The addresses stay the body's until the cell ends, and the runtime holds
the body's capability for that long. Cache retirement atomically checks for other capabilities to the Space,
including queued grants and installed mapping tables. A mapped read ends the cell where a block fails its hash or
the pool has no unit to load it into, and where Bedrock will not open or map
the extent it touches: the cell has no object or no window left for it
with fewer than two extents open, or the Space is not an extent of
16 MiB. The cell's log then says which extent, before its fault record.

The map answers `Full` when the cell's slot has no object left for the
body's capability, or for the Memory that holds the ids of a body of two
or more extents, when the filesystem's has none for the two handles it
opens to make the grant, when the cell has mapped 128 bodies kept as
extents, and when less of the TiB is left than the body is long. It
answers `Invalid` for a body one of whose 16 MiB extents was never
written, which has no block to map. A part never written inside a written
extent reads as zeros. `read` and `maprange` serve such a body, and answer
`Damaged` for a block that fails its hash.

Four debts are named here. The unit is the store's 2 MiB block, so a
reader that takes a few bytes from many places loads far more than it
reads. A cell cannot give a mapping back before it ends: a body's
addresses, and one of the 128 runs a cell has, are its own until then,
and so is its slot's object for the body.
An extent a cell closes takes its blocks out of the block pool when no
other cell has it open, so a cell that reads through more than 64 extents
over and over, a body past 1 GiB read whole each time, loads every block
from the store each time, about a millisecond a block, whatever the pool
could have held. What a cell closes is the extent it opened first, not
the one it used least: the runtime sees an extent's faults, not its
reads. A cell's open extents are objects of its slot, 430 bytes each of its
share of memory beside whatever else it and the cells spawned under it
hold: with room for fewer than 64 it keeps fewer extents open, and with
room for fewer than two it ends at a touch. [Measured](measurements/blob-lazy-extents.md) And the
charge is a capability's, not a holder's for a space: two handles to one
space cost two objects, and a cell pays for each Space capability another
cell sends it until it drops it. Mapping by page and an unmap wait for a
caller that needs them.

### Remote retention

The AP stages authenticated uploads on private disk or streams
multipart parts to a private bucket. It publishes the verified payload and then its
descriptor. Its RETAINED reply confirms the Blob ID at the AP's publication base.
A successful export works with an upload-only profile. The guest records
an origin for eviction only after a complete HTTP/3 fetch verifies the
descriptor and payload at its own configured read base. If an
export is interrupted, the caller must request it again after restart. The
provider reports how many bytes it retained so the upload can continue.
The reboot fixture persists a pending job and retries it on unlock.
Local namespace, reader and offline-use pins have their own lifetimes.
A signed-out Garden with the read base can fetch and verify both objects
after the publisher and AP stop.
[Protocol, limits and durability](../ap/protocol.md#retained-blobs)

### Verified public range reads

On a public-blob session, `SHARE_EXPORT_RANGE` (43) accepts a complete,
locally public v1 Blob ID in the first 32 bytes of `Request.data`. The
publisher reads its verified store blocks and uploads 2 MiB chunks, followed
by the ordered manifest and its v2 descriptor. The first PUT binds the export
to the AP's account epoch. A change of account retires that epoch and the
next PUT returns `Unavailable`. A successful reply carries
the new **range ID** in `info.blob`. The publisher gives that ID to readers
through the same trusted channel it uses to distribute other content IDs. The operator command is `garden blob export-range V1_ID`. The filesystem keeps the verified descriptor after the final upload succeeds.
Mode zero returns one final reply. Source uses mode one to receive a `Busy`
progress reply with the latest retained object ordinal in `info.file` as PUTs finish.
A full progress channel may coalesce updates.
Each receipt renews the CLI inactivity budget and the final reply carries the ID.

`SHARE_RANGE` (42) takes that 32-byte ID in `data`, a nonnegative byte
offset and a count from zero through 2 MiB. The reply carries the descriptor,
actual count and, for a positive count, a Memory containing the bytes. Reads
stop at EOF. A zero count or an offset at or beyond EOF needs only the
descriptor. Invalid arguments return `Invalid`. An object the reader cannot
obtain returns `Unavailable`. A wrong digest, malformed descriptor or
wrong-length completed object returns `Damaged`. A failed read returns no
Memory, including when verification of its second chunk fails.

A locally complete, marked v1 blob also supports this operation. On a v1
cache miss the reader can recognize a v1 descriptor and return `Invalid`
after fetching metadata alone. `SHARE_FETCH` remains the explicit whole
fetch. `SHARE_GRANT` requires a complete v1 blob.

For a known v2 descriptor, `SHARE_INSTALL_RANGE` (44) verifies the manifest
and every chunk with the same durable object cache used for first-touch
reads. Source sends a mode of zero to fill cache misses or one to check
local availability without a read origin.
[Format and cache records](store.md#public-range-descriptor-v2)

```mermaid
sequenceDiagram
    participant C as Caller
    participant F as sys.fs
    participant D as HTTP/3 origin
    C->>F: SHARE_RANGE(trusted ID, offset, count)
    loop For each missing object needed by this interval
        F->>D: GET descriptor, ordered manifest or selected chunk by digest
        D-->>F: Complete object
        F->>F: Check exact length and SHA-256, then commit private record
    end
    F-->>C: Requested bytes in one Memory
```

### First touch of a public range

An ordinary executable can declare the trusted v2 range ID in a G blob
constant. Init checks the binary's sorted asset declarations. For an ID
outside the image catalog it requests a one-shot lookup on the filesystem's
public root. The lookup returns a complete local grant when available.
Otherwise the filesystem authenticates the 64-byte range descriptor or reads
its verified cache entry. No lookup takes a session lease. Only a nonempty v2
range needs a pager. Init opens one for the declared ID, checks its length
against the lookup and binds its SEND endpoint into the frozen asset table.
The runtime reserves addresses before G global initializers run. Taking a
slice or asking its length needs no payload.
An empty range needs neither addresses nor a live session.

```mermaid
sequenceDiagram
    participant I as Init
    participant C as G cell
    participant V as Bedrock
    participant F as sys.fs
    participant O as HTTP/3 origin
    I->>F: Look up declared ID
    F-->>I: Authenticated descriptor
    I->>F: Attach pager for that ID
    F-->>I: Confirm descriptor and close reply channel
    I->>V: Bind endpoint and start with frozen table
    C->>V: First load faults, ASSET_PAGE(index, aligned offset)
    V->>F: Offset and fresh one-shot reply channel
    Note over C,V: Reader waits. Other cells run.
    F->>O: Fetch missing manifest and selected chunk
    F->>F: Verify and commit complete objects
    F-->>V: READ Space for the verified chunk
    V-->>C: Resume fault handler with grant
    C->>V: Map block read-only and resolve page
    Note over C: Retry original load
```

A fault requests one aligned 2 MiB chunk, including the short final chunk.
Bedrock selects the endpoint from the running executable's own
table. The filesystem takes the ID from its session and checks the
offset against the authenticated length. A reader receives a read-only
Space for the verified record. A same-binary spawn inherits the table.
Each nonempty pager opened through an ordinary lookup takes one of the ten filesystem session
leases until the last table reference closes its SEND endpoint. Init waits
up to ten seconds per lookup or admission. If it abandons a cold lookup,
the worker can finish caching the descriptor. The reply belongs only to
the abandoned lookup. The pager drops its metadata reply endpoint before
serving offsets. The filesystem, its AP, QUIC and vault boot roles use
local assets. G4 staged
system roots continue to admit only image-catalog assets. The permanent named
program catalog requires complete local grants for assets outside the image catalog.

An image can install a public range descriptor without its payload. Init
validates these descriptors once at boot and keeps one scoped page inbox
per installed ID, up to eight. When the filesystem starts or restarts,
init attaches the same inboxes to its private public-blob root with their
IDs and lengths. Each executable receives only its declared endpoints in
its frozen table. Admission needs no filesystem lookup or session lease.
Without a filesystem, or for a filesystem bootstrap role, an installed
range is an empty slice. All other declared assets retain their ordinary
admission checks.

```mermaid
sequenceDiagram
    participant I as Init
    participant F as sys.fs
    participant C as G cell
    I->>F: Attach scoped inbox, installed ID and length
    I->>C: Start with frozen table
    C->>F: First use requests offset zero through Bedrock
    F->>F: Verify descriptor, manifest and first chunk
    F-->>C: Verified Space or error
    C->>C: Map first chunk and bind range, or keep empty slice if unavailable
```

Cells that use none of those constants reserve no addresses for them.
First use, including a length query, requests offset zero through the same
verified chunk cache and transfer queue as a later fault. A verified cached
first chunk can bind without an origin. A missing first chunk, unavailable
origin or closed/timed-out response leaves an empty slice for the lifetime
of that cell, with no address or page grant reserved. Damage, malformed
replies and resource failures retain their errors. After binding, the slice
has a stable address and length. An unavailable or damaged later chunk
ends the cell at the fault. Installed inboxes
remain available independently of the ten ordinary session leases.

The session serves verified cache hits directly, including while a transfer
worker awaits an unrelated origin. The filesystem shares one transfer and
its result among pending faults for the same ID and chunk, with room for
four waiters. This leaves G channel records for session admission and
transfer completion. One transfer runs and one job can wait in the worker's inbox.
A further distinct miss returns `Full` when that inbox is occupied. The
session keeps serving hits and joining existing transfers, including for
children that share the same table. Every fault owns a fresh reply channel. The privileged binder pays for it while either end
lives. Bedrock parks only that cell, releases its lock and waits up
to 30 seconds. Exit closes the receive end. At expiry the reader releases
any queued grant and faults. A paused reader makes this check on resume.
A late grant is dropped even if another reader occupies the old slot. A surviving
reader pays for its received Space until the runtime closes it. The runtime
keeps at most 64 extent mappings across its local and remote blobs.
Closing a mapping releases its handle. Verified range records persist
across reboot under their existing cache keys. They grant no whole-blob
receipt or installation pin.

An unsatisfied byte load ends the cell with `SYS_EXIT_FAULTED`. Its console
line gives the range ID in hex, the exact byte offset and the cause before
the ordinary data-abort record. `Damaged` identifies a verification or
store integrity failure, `Full` a resource limit, and `Unavailable` a
missing provider, timeout or lost session. Failed verification publishes
no chunk. [Guest recipe](running.md#first-touch-public-blob-paging)

### Blob constants in G

The G constant `const GRADIENT str = blob "<Blob ID>"` names a public blob
by its Blob ID in base58. At launch the loader maps the blob's bytes as a
read-only `str` for the lifetime of the cell. The program can pass
it to `createshadermodule`. A PNG supplies its encoded bytes too.
Decoding and preparing GPU resources belong to consumers.
[G blobs](lang.md#blobs)

| What is being named? | What to keep and who uses it |
| --- | --- |
| The bytes | The constant holds the ID of a public descriptor with zero timestamps. A v1 descriptor commits to length and raw payload digest. A v2 descriptor commits to length and the digest of the ordered chunk manifest. The two formats give different IDs for the same bytes. |
| The author's file | For a complete local blob, use the v1 ID printed by `lang blob <file>` or `garden blob put <file>`. For a public remote range, run `garden blob export-range V1_ID` and put the printed v2 ID in the constant. The source holds no path or private grant. |
| A private file | A private file with the same bytes is not a public blob. Knowing an id makes no private payload readable. A put makes the public copy from bytes its caller can already read. |

**Storing and reading.** `garden blob put <file>` sends a file's bytes to
the instance's source cell and prints their Blob ID. The bytes go a piece
at a time, each at most a MiB: the command reads the file once, hashing as
it sends, Source hands each piece on to `sys.fs` with `SHARE_WRITE` (40),
and the filesystem writes it into its transfer draft. No cell holds a blob
whole, so no cell's memory bounds a put: a blob is as large as the store
has room for. `SHARE_PUT` (38) then seals the draft. The filesystem hashes
it in steps of 2 MiB, yielding between them, names the record by the Blob
ID that makes, marks the blob public on this instance and answers the id.
The command checks that id against its own hash. It uploads nothing, and a
repeated put of the same bytes gives the same id.
`garden blob read <id>` writes a blob's bytes to standard output. Source
finds a blob by id in the system image's public catalog, else among the
filesystem's public blobs, and answers at most 2 MiB from the offset the
command asks at, one range of `SHARE_MAP`, which fits what Bedrock
keeps for the port while the Mac is not reading. The command asks on until an
answer is short, so it reads at the pace it writes, and checks that the
bytes make the id. Before the first range the broker asks Source to release an
unused reader number. Source with streaming grants acknowledges the release.
The broker then stamps each range with the connection's own number and Source
keeps its Space grant until the short final range or a disconnect. Packaged
Source from before streaming grants refuses the probe's size and receives its
original offset-only requests. Reading hashes nothing in the instance: the store
checks each block as it loads it. The MCP tool `garden_blob` offers both
operations. `lang blob <file>` prints the same id on the host without an
instance. [Descriptor and public mark](store.md#private-records-and-local-blobs)

One put runs at a time, and it shares the draft with a fetch. A put that
starts while another put or a fetch has the draft is refused as busy, and
so is a fetch of a public blob that starts during a put. Each piece and
the seal carry a number their sender picked for the put, so a piece of a
put that lost the draft is refused and never lands in another's. A put
whose pieces stop for ten seconds gives the draft up to whoever asks
next, and its bytes stay in the draft until then. An interrupted put is
started over. A seal is given 90 seconds, inside what the agent port
gives a request. A seal that takes longer keeps its blob, and the command is told that
the seal was not answered in time.

**Executable blobs.** The compiler lists the distinct ids of the blob
constants a program reaches in bytewise order, one slot each. The
executable records the ids.
[Manifest layout](source-build.md#executables-with-blob-constants)
At start init looks each id up in the public catalog. The system image
distributes complete payloads from `SYSTEM_ASSETS` and the installed
descriptors from `tools/system-ranges.txt`. A program whose manifest needs
only complete image payloads maps the frozen catalog itself. Installed
ranges enter its table with scoped endpoints when the filesystem is present.
A [C-owned staged root](source.md#staging-and-boot) can also supply
complete manifests from its retained catalog before the filesystem starts.

For each slot outside the catalog, an ordinary launch asks the public
filesystem root about the declared ID. A complete local blob yields
its record size and a READ Space, as a whole-body [map](#mapping-a-whole-body)
does. An empty blob needs no backing. For a nonempty v2 range init opens
a scoped session to serve [page requests](#first-touch-of-a-public-range).
Enrollment in the permanent named program catalog uses `SHARE_GRANT` (39)
on one transient session and requires a complete local grant for each such slot.

Init binds each Space or pager to the blob table with `SYS_OP_ASSETS_BIND`,
drops its own handle and freezes the completed table. Bedrock holds
the bound objects while the table lives. The cell opens a local Space with
`SYS_OP_ASSET_OPEN` and maps its blocks read-only. The store checks them
at first read. A remote reader requests a verified chunk with
`SYS_OP_ASSET_PAGE`. G exposes each slot as a slice before global initializers run. A named
spawn uses its enrolled program's table. A same-binary spawn inherits the parent's. A session for the
public blob operations needs no root grant: init makes its own, and gives
Source one for put, read and its installation checks.
[Source and build responsibilities](source-build.md) · [G startup](lang.md#handles)

```mermaid
flowchart LR
    P["garden blob put"] -->|file bytes| S["source cell"]
    S -->|SHARE_WRITE: a piece#59; SHARE_PUT: seal and mark public| F["fs cell"]
    I["init"] -->|ordinary launch: Attach for one ID| F
    I -->|catalog enrollment: SHARE_GRANT| F
    F -->|local Space and record size, or v2 descriptor on Attach| I
    I -->|ASSETS_BIND: Space or scoped pager| V["Bedrock"]
    I -->|CELL_SPAWN with the table| C["G cell"]
    C -->|ASSET_OPEN for a local Space or ASSET_PAGE for a remote chunk| V
```

Six debts are named here. One put or fetch runs at a time, so a small
put waits out a large one: it is refused as busy until that one is sealed.
A private file whose body must be recovered opens through the same draft
and the same worker, so while a put has the draft that open is refused as
full, and a recovery that keeps the worker for ten seconds ends a put
under way.
Each session takes one of the filesystem's ten leases. Looking up a
complete local grant or a range descriptor takes none. A pager for a
nonempty v2 range outside the image catalog keeps its lease until the last table referencing it goes away. An ordinary
start that requires another lease is refused while all ten are occupied.
A grant's capability is one object of
the filesystem's share until init takes the answer, and one of init's
until init has bound it and dropped it, one grant at a time
([above](#mapping-a-whole-body)). Each object bound to a table is then one
object of the share that takes the table, with it: the started cell's
slot, until the table goes or, once that cell has ended, a later start or
the catalog takes it. Init pays for a prepared Image while it lives and
for a bare catalog entry for the boot. While init writes a table, no share pays for its objects;
Bedrock lends the room for one table's, 60. A cell maps a blob through
its extents, one Space for each 16 MiB, each an object of its slot while
the cell has it open, so a store blob costs the slot a program starts in
one object, and one more while a cell reads it. A blob past 16 MiB takes
a small Memory object too, from a cell's first use of it. A program has
at most 60 store blobs (`SYS_ASSETS_MAX`): with its table, heap and
store, and an extent of each open, they are 123 objects, 430 bytes each
of the slot's share of memory. A start brings the table and what is
bound to it. A cell maps a store blob where it first uses
it, and a spawned cell's objects are its spawner's slot's, so each cell a
program spawns costs that slot the objects of the blobs it uses, and
nothing for the others. A cell whose slot's share of memory has no room
for one more extent's object, or for the ids of a blob past 16 MiB that
it first uses late, closes the extent it opened first, and one with room
for fewer than two ends where it reads ([above](#mapping-a-whole-body)).
Init pays for the blob tables of bare boot programs and live prepared
Images alongside its own objects. A named miss outside a selection
returns a Program. The last live reference to an Image releases its
table and bound objects. A selected caller already holds its reachable
Images. A handle opened to a bound Space is uncharged, like the heap
handle. Bedrock binds at most 96 blob tables at once
(`SYS_ASSET_TABLES_MAX`).

A put, a read and a fetch take a blob as large as the store has room for.
A program maps one as large too, up to the TiB of addresses its mapped
blobs share ([the map's bounds](#mapping-a-whole-body)). A blob of
33.5 GB was put, read back, and mapped and read through on a guest of
2 GiB ([measured](measurements/blob-33g.md)).

#### Sharing and retention

A shared program carries the inventory of the blobs it reaches: their
Blob IDs in bytewise order. The Blob ID is also the public blob locator.
Publishing source with a blob constant discloses its id, which allows
someone with a candidate file to test whether it matches. A put keeps the
bytes on the instance. A recipient needs an export of each blob or its own
copy of the same bytes. Fail before promising a share or install that
cannot be completed.

For the public retained provider, the operator authorizes the audience with
`garden src publish HASH --export-public`. Source uploads each complete public blob with
`SHARE_EXPORT` (35). For a range the author explicitly exported, Source looks up
the original whole-blob ID and issues `SHARE_EXPORT_RANGE` to the selected
provider again. Source first puts a blob the system image's catalog
holds, as `garden blob put` does. Anyone who knows the Blob ID can fetch
that export. The provider authenticates uploads.

Source pack v2 carries each reachable Blob ID. The recipient reconstructs
the closure and checks the inventory. For a v2 constant it retains the verified descriptor for a run and completes the range for an offline Add. For a missing v1 constant it uses `SHARE_FETCH` (36) to retain the whole body. The
filesystem verifies the descriptor, extent and raw SHA-256 of a fetched
blob before sealing the cache record. A local hit opens that sealed record.
Source commits the installed flag after verifying all assets for an offline Add. Interruption may leave verified bytes
in the filesystem cache. Existing installations keep their roots, and a
retry reuses verified records. Dropping a program releases its Source roots.
Source sends the filesystem the union of all pinned programs’ assets
on attachment and after pin changes. It adds an install's provisional
holds before verifying or fetching. Only the next complete inventory can
release them, after the source store has settled. A fresh filesystem
defers eviction until it receives this inventory. Local verification
alone supplies no read origin.

For a write or fetch, the store first tries ordinary admission, including
volume growth, the commit flush and the reservation for the actual changed
blocks. A disk refusal leaves the record operation retryable. The filesystem
walks resident cache records from oldest to newest, skipping held bodies.
Retirement removes a record from the list. A verified refetch adds it again.
Each retirement commits its unlink, then the filesystem retries the same
operation. If it still needs pages, the store walks and flushes bounded
batches of released extents, retrying admission after each batch. With no
victim left, ordinary admission returns the existing capacity error. Handle
limits, memory limits and oversized writes do not start a scan.

A successful public put, export, fetch, descriptor lookup, explicit range read,
Space grant or payload-session pin moves the Blob ID to the newest end of
an in-memory list. The first use after reboot restores the resident list in
receipt order before recording the use, even if Source has yet to send its
inventory. If an unrelated receipt cannot be read, healthy local bodies
remain readable. The filesystem remembers those uses and applies them in
order when it can finish restoring the list. Reading mapped bytes costs no
bookkeeping. Source keeps one Space grant per streaming CLI reader until
EOF or disconnect. A pin and a
retirement run serially inside the filesystem, and the store rechecks live
grants under its lock.

```mermaid
flowchart LR
  P[Local put] --> C[Verified public cache record]
  C -->|Authenticated PUT| U[Provider acknowledges Blob ID]
  F[HTTP/3 fetch] -->|Verify descriptor and payload at the same base| R[Durable read origin and Blob ID]
  R -->|Last local hold released| E[Retire cache Space and its extent tree]
  E -->|Local grant| M[Missing]
  E -->|SHARE_FETCH at verified origin| V[Verify descriptor and full payload]
  V --> C
```
[Source pack v2](source-pack.md) · [Sharing by hash](sharing.md)

## 3. Names and client operations

A path starts at the supplied parent handle. It is valid UTF-8, at most
4,096 bytes including separators. Each component is 1–255 UTF-8 bytes.
The separator is ASCII slash. Reject absolute paths, empty paths,
leading/trailing/repeated separators, NUL, and the exact components `.` and
`..`. Check original bytes at the service boundary. No normalization, case
folding, percent decoding, or locale comparison occurs. Canonically
equivalent Unicode spellings can designate different siblings. The limit
applies to each input path. Walking by successive handles remains possible
even if the resulting path from the root would exceed that limit.

Logical interface, independent of the wire encoding:

```text
open(parent, path, mode, expected_revision?) -> File
replace(resolved_file_ref, expected_revision) -> File
wait(resolved_file_ref, revision_seen) -> Status
waitlist(open_listing) -> Status
read(file, offset, length, destination) -> count
write(file, offset, bytes) -> count
info(file) -> FileInfo
setinfo(file, patch)
close(file, flags)
map(parent, path) -> ImmutableMemoryMapping
move(file, destination_parent, path, mode)
copy(file, destination_parent, path, mode)
delete(file)
file_list.open(file) -> List
file_list.next(list) -> Entry | End
file_list.close(list)
refs(scope, blob_id) -> snapshot iterator of file entries
```

Each operation can return an error. `FileInfo` contains the selected file
reference, optional Blob ID, size, optional blob times, optional mutable file
type, `alias: opt FileRef` and a revision token usable for conditional
publication. The file type is an application-supplied UTF-8 identifier.
Changing it preserves the blob and the filename. A filename extension has
no authority over this field.
A list entry identifies the *entry itself*, with its effective name and
stored immediate alias reference if present. It supplies a scoped entry
handle for operations such as `copy` on the named entry. Listing and using
that handle to copy require no lookup of the final alias target.
Lists pin one namespace generation, use unsigned bytewise name order, and
return each direct child once. `End` is distinct from failure. Reads pin
one revision. A read at or beyond EOF returns zero. An immutable mapping
retains the selected revision for its lifetime. An implementation may fetch
verified ranges on demand or materialize the verified mapping before return.
Bounds and offset arithmetic must be checked before access.

| Open mode | Effect |
| --- | --- |
| `READ` | Open an existing file at its current revision. |
| `WRITE` | Stage empty contents. Create a new entry or replace the contents of the existing identity on close. |
| `WRITE \| EXCLUSIVE` | Stage an empty new file. The requested binding must be absent at publication. |
| `EDIT_INFO` | Stage metadata edits on an existing entry, preserving its body. Permits clearing a dangling alias. |

These modes are exhaustive. Write modes stage any missing leading components
as ordinary files without blobs in the same publication. Offset writes
change only the private staging area. Gaps read as zeros in the sealed
payload. On a short or failed write the caller may discard; only bytes
acknowledged as written enter staging. A successful content close with no
writes in `WRITE` mode publishes an empty blob. Section 4 also defines how
to create an alias without first writing a body. A metadata patch distinguishes an
omitted field, a supplied value and an explicit clear. Blob metadata is
read-only through `setinfo`.

`std.fs.replace` opens a conditional `WRITE` handle by resolved FileRef.
A path-based `open` requires a child name, so a grant rooted at a drawing
cannot address the drawing itself by path. The G service accepts `LOOKUP`
with mode `WRITE` only for an existing in-scope file in this filesystem,
with a nonzero expected revision. It refuses the permanent filesystem
root and alias entries. Ordinary write checks apply at open and publication.
A rename preserves the FileRef and changes the revision, so reopen after
a rename.

### Publication

1. Pin the opened identity, base revision and any alias bindings used to
   reach the target. For a create, record the existing parent and expected
   missing bindings. An optional `expected_revision` from a prior read
   must match the selected revision at open and publication. It includes
   sufficient identity to detect a change away and back.
2. At publishing close, seal the complete payload, verify it and arrange
   local retention. Recheck rights, scope and preconditions in the same
   serialized edit that publishes the change. An edit to an existing file
   follows its identity across a simple rename within scope. Reject stale
   content, an intervening deletion, a retargeted alias or a competing
   create. A new same-named file cannot inherit an old writer.
3. Publish births, edited fields, blob reference, and derived indexes in
   one local namespace generation. A crash may leave unreferenced staging
   bytes for collection. A recovered generation never points at a partly
   written local publication. Existing readers keep their pinned revision.
4. `close(file, 0)` releases the handle and publishes a writer without
   waiting for a durability barrier. `SYNC` on a publishing handle waits
   until the required bytes and namespace survive a restart. `DISCARD`
   releases staged changes and provisional ancestors. Reject unknown flags,
   `SYNC | DISCARD`, or publishing flags on readers before consuming the
   handle. A definitive publication conflict or prepublication failure
   consumes the writer with no change. A lost reply requires checking the
   publication's request identity on retry.
   A failed durability barrier cannot be reported as a successful durable close.

A logical append reads a pinned revision, stages its bytes plus the suffix,
and publishes against that revision token. After a conflict the caller
reopens the current revision before retrying. Storage may reuse immutable
payload parts. Two offline publications have the concurrent-edit semantics
in section 5.

`move` changes the entry's parent and name atomically. Descendants keep
their IDs and bindings. Reject moving the root or moving under oneself or
a descendant. A move to the same binding is a no-op in default mode.
`move` accepts only `0` or `EXCLUSIVE`. Both `move` and `delete` operate on
the named entry itself. Deleting the permanent root is refused. Section 7
defines recursive delete. `delete_exact` takes the revision that was read
and returns `Conflict` if the file was saved, moved or renamed since. It
returns `Occupied` while something is inside.

For both `move` and `copy`, resolve destination prefixes from the supplied
parent handle and require them to exist. At publication, `EXCLUSIVE`
requires an absent destination. Default mode can atomically retire an
occupied leaf, including an alias entry. Both modes refuse replacement of
a destination with children. Validate the source binding, the destination
and authority for both before publishing.

### Waiting for a change

`std.fs.wait s target seen` suspends until the visible revision of a file
differs from the one the caller last read. It takes the same `FileRef` and
revision as `std.fs.replace`. For example, a clock reads its settings file
at revision 12 and waits. An editor saves revision 13. The clock wakes,
opens the file by identity, checks the contents and waits against 13.

```mermaid
sequenceDiagram
    participant C as Clock · read session
    participant F as sys.fs
    participant E as Editor · its own session
    C->>F: lookup and read, revision 12
    C->>F: wait(file, 12)
    Note over F: compare, then sleep on the change Channel
    E->>F: close against 12
    F->>F: publish 13, close the change Channel
    F-->>E: revision 13
    F-->>C: Ok
    C->>F: lookup and read, revision 13
```

| Status | Meaning |
| --- | --- |
| `Ok` | The revision differs. Reread the file by identity. |
| `Missing` | The file was deleted or left the grant. A new file at the old name has another identity. |
| `DanglingAlias`, `AliasLoop` | The file is an alias that no longer leads to one. |
| `Denied` | The file is an alias that leads outside the grant or the filesystem, the session lost access, or the session reads a retained branch base. |
| `Offline` | The session closed. Reconnect through its grantor. |
| `Invalid`, `CrossFilesystem` | The FileRef or revision cannot come from a read of this filesystem. |

- **A change between the read and the wait returns at once.** A local
  close, a merge from a peer and a withdrawn save all count. A staged,
  refused or discarded edit does not, nor does a change to another file.
  On an encrypted mount a revision covers the epoch's evidence, so any
  admitted group ends the wait, as it would refuse a conditional save.
- **A file can be waited for before it arrives.** A link or a project names
  a file that a peer has yet to deliver. Wait with the zero revision, `any ()`.
  `Ok` means that the file is there and can be read. If it already is, the
  wait returns at once. A file that was deleted or lies outside the grant
  looks the same as one on its way, so such a wait can last until the caller
  cancels it.
- **A wake carries no contents.** Several changes can share one. Wait next
  against the revision actually read, even if its contents were malformed.
- **A revision can be here before its bytes.** A paired link delivers both
  together, but an account's metadata can come first. Rereading then fails
  with `Unavailable`, and the reply's `FileInfo` names the new revision.
  Keep showing the last contents. The arrival of bytes ends no wait: open
  the file again as after any `Unavailable`.
- **A wake says visible, not durable.** Another program's queued save and a
  peer's save can both be read before the disk has them, and a power cut then
  takes them back. A synchronous save on top makes them durable with it.
- **A wait follows an alias as `lookup` does.** On an alias it reports the
  target's edits and a new target. Pass the alias's own File ID with the
  revision that the lookup returned. A reference taken from the returned
  `FileInfo` names the target, and a wait on that misses a new target.
- **A folder has a wait of its own.** `waitlist s listing` takes a listing
  that is still open. Read it to its end, wait, close it and list again.
  `Ok` means that a file came, left or has another name since the listing was
  opened, or that an alias on the way to the folder leads elsewhere, so
  nothing is missed in between. The files are compared by File ID and name.
  An edit to a file ends no such wait, nor does a change deeper down. That is
  how a program learns of a branch it has never seen. `Missing` means that the
  folder is gone. A closed listing and any other handle are `Invalid`.
  A listing takes one of the service's sixteen handles for as long as it is
  open, which a plain `wait` doesn't. Close the folder's own handle first.
- **A save on a closed branch ends no wait.** It changes no entry. Ask
  `late` for it, for example when the project opens.
- **Handles stay pinned.** A reader opened before the wait keeps its bytes.
- **One wait occupies its session.** Another call on it returns `Busy`. An
  editor that saves while it waits needs a second session. A read-only
  grant of the file suffices on a live mount. A retained branch base
  cannot advance and returns `Denied` for a wait. Every session counts
  toward the service's limit of ten.
- **Dropping the waiting task ends the wait and closes its session**, as
  for any exchange whose reply is abandoned. The service releases the slot.
- **A wake says nothing about durability.** The writer's `SYNC` receipt does.

`select` cannot await a task. A program with an event loop gives the wait
its own coroutine, which sends what it read on a Channel. The follower in
[fs_wait.g](../src/tests/fs_wait.g) shows the whole loop.

All waits share one Channel. A publication closes it, and each waiting
session compares its own file or folder. There is no queue, timer or event record.

### Copy

`copy(file, destination_parent, path, mode)` publishes a new file at
`path`. By default it also copies the entire visible containment subtree.
`COPY_SHALLOW` copies only the named file, even when it has children. The
valid modes are `0`, `COPY_SHALLOW`, `EXCLUSIVE`, and `COPY_SHALLOW | EXCLUSIVE`.
The two flags independently select depth and destination policy.

Pin one committed source namespace generation for the whole operation.
Use the source handle's generation if it pins one, otherwise the current
generation. Give **every copied entry a fresh File ID**, including the top
file. Its name comes from the destination path. Bind each descendant to
its copied parent's File ID using the effective name bytes from the
snapshot. This preserves the visible tree, including conflict names.
Copy each entry's own body, file type and stored alias field. For an alias
this includes the body and type that clearing the alias would expose. A
bodyless ancestor restored by deletion contributes only its minimal
visible state. Prior revisions, tombstones and grants belong to the source.

Reuse each selected Blob ID and its immutable metadata whenever the
destination can read the same stored representation. A bodyless file
stays bodyless, and a sealed empty file keeps its empty blob. When crossing
encryption domains, reseal each distinct blob once for the destination
under section 2's rules. Copies that shared a blob still share one.
Subsequent writes to either tree replace only that file's blob reference.
For example, copying `album` with children `cover` and `photo` creates
three new File IDs. With `COPY_SHALLOW` it creates one, holding the album's
own blob and type.

Traverse only physical children. Once the selected entries have destination
IDs, use the complete mapping from source `FileRef` to destination `FileRef`
to copy each stored alias. If its **immediate** target is in the mapping,
store the mapped pair. For a cross-filesystem import into a shared mount,
refuse the entire copy when an immediate target is outside the mapping.
Local copies on an unshared destination can preserve the original pair. This preserves chains, cycles, dangling targets
and forward references independently of walk order. For `COPY_SHALLOW` the
mapping contains just the named file. A copy retains a stored alias
temporarily dormant under the child rule in section 4. A deep copy with
the physical children keeps it dormant. A shallow copy activates it.

For example, copy `Drafts` from Personal to Team. If `latest` points to
`Drafts/report`, Team's `latest` points to Team's new report. If `budget`
points to a file elsewhere in Personal, the shared copy returns `Denied`
before it stages any destination files. Copy a selection containing both
targets, or remove the outside alias from the source selection. Team
receives only links remapped to its own copied entries.

Reading each selected entry's own data requires source authority. A
recursive copy additionally requires authority to enumerate every included
parent. A shallow copy needs only access to the selected entry. A copy to a
fresh binding below the source is finite because staging is outside the
snapshot. Copying onto the source's own binding is refused.

Stage the births, parent bindings, blob retention, reverse-index additions
and any destination replacement. Recheck authority and the captured
destination binding at publication. Publish one destination generation.
Readers, recovery and syncing peers see either the previous destination
or the complete copy. A retry of the same request uses the original births.
An interrupted or refused copy exposes no partial tree.

The G API spells the operation `std.fs.copyat` because `copy` is a G
keyword. Within one session it pins the source handle's generation, walks
physical children, checks each member's current scope and assigns a fresh
consecutive ID interval. A second pass remaps immediate targets by full
reference. New bindings and the grant-scoped receipt share one synchronous
destination publication. As with move, the caller supplies a request ID.

`std.fs.copybetween` takes separate source and destination sessions.
The destination first reserves a handle identifying its grant, observed
binding, mode and request. Under current authority the source exports its
physical rows and one payload per distinct Blob ID into a read-only Memory
gift. Its HMAC-SHA256 tag covers the SHA-256 digest of the packet, including
the destination handle and mode. Init supplies trusted local mounts with a
boot-private copy key derived from Bedrock's mount nonce using mount
counter zero. Public mount epochs start at one. A fresh boot generates a
fresh key. A receiver takes a private copy, verifies the tag and token,
rechecks its grant, alias path and leaf, and verifies every supplied body
before retaining any of them. Recover a completed result through the destination grant.

**A program can save many new files at once.** It fills a
[`std.fs.pack`](../src/std/fs/pack.g) with a folder and what is under it, and
sends it to a new path. The packet is the one that a copy uses, without the
tag. That is safe because every body comes with the packet and is
checked against its Blob ID, and a pack with an alias is refused. A reader sees all of
the files or none, and the pack is one of the project's saves. Its files carry the date that the
program gives them, which `std.fs.pack` makes the time it was begun. One pack holds up to 16 MiB,
names included, and 4,096 different bodies. The bodies reach the disk together,
with the record that shows them.

An enrolled private destination accepts a tree whose immediate alias targets
are all included. Its enrolled writer allocates the new File IDs and signs
the births under the destination epoch. Each distinct source descriptor,
including its content times, is resealed once. An interrupted copy keeps
the previous destination binding. A transfer containing an outside link
returns `Denied` before resealing. Every recipient checks the same
condition on the signed import before publishing the destination tree.

The two-session packet limit is 16 MiB including metadata, tag and distinct
payloads. Exceeding it returns `Full`. The local walk admits up to the
remaining File IDs, binding slots and node slots in the mount. Same-session
copy reuses retained bodies directly and does not need a transfer packet.

```mermaid
flowchart LR
    S[Pinned physical subtree] --> M[Collect own fields and source IDs]
    M --> B[Allocate destination IDs and remap immediate aliases]
    B --> C[Commit GRDNFIL7 births and retry receipt]
    C --> I[Install bindings and both indexes]
```

### Branches of a project

A project has a **catalogue**, an ordinary directory beside the project's
files. It holds one file per line of work, and that file's body names an
immutable revision. The existing operations on a file are therefore the
operations on a branch. Every project has Main from the start, under the
same File ID everywhere, `std.fs.MAIN`. A mount shows either the catalogue
or just the files of Main ([running](running.md#projects-with-branches)).

| To | Call on the catalogue's session |
| --- | --- |
| List or follow branches | `list` and `waitlist`, `lookup` and `wait` |
| Fork any revision | Create a file with that revision as its body |
| Rename | `move`. The File ID is the branch's identity and stays |
| Publish, fast-forward or combine | `publish` with the revision that was reviewed and the next one |
| Close for good | `delete`. Main refuses it with `Invalid` |
| Find saves that a close had not seen | `std.fs.late` |

`std.fs.branch(root, file)` opens a session on one branch's files, and
`std.fs.exact(root, digest)` a read-only session on one exact revision.
The digest is the SHA-256 of a revision's bytes: one that names a single
save, or one that an entry has had. Fork a joined revision first. Both take the
place of `session`; use `connect` with `branchview(file)` to narrow a
branch's grant to a subtree. `std.fs.revision(session)` returns the bytes
that such a session shows, ready to be an entry's body, and
`std.fs.selected(session, file)` those of a branch on a catalogue session.
A mount of Main alone refuses both views with `Denied`. A file that is no
branch and an all-zero digest return `Invalid`. A file or revision that is
not there returns `Missing`.

To review a merge, `common(session, a, b)` on a catalogue session returns
the revision of every save that two revisions share. Fork the candidate
with both revisions' saves in one body: `GRDNREV2`, then each 24-byte
token. The entry keeps the maximal ones in order. Save a file there to
resolve it. The save has both parents even if its bytes equal one side's.
`publish(session, target, reviewed, next, request)` then makes the target
select `next` only if the target still shows the revision whose digest is
`reviewed`. It is a `replace` that tries again when something else about
the entry changed, such as its name. After a lost reply, call `recover`
with the request.

```mermaid
sequenceDiagram
    participant A as Anna · Weather/Anna
    participant F as sys.fs
    participant R as Review · catalogue
    R->>F: wait(Anna's entry, its revision)
    A->>F: close forecast in Anna's view
    Note over F: one record: the file and Anna's entry
    F-->>A: receipt
    F-->>R: Ok, the entry differs
    R->>F: selected(Anna's entry), fork it and test it
    R->>F: publish(Main's entry, reviewed revision, Anna's revision)
    F-->>R: Ok, or Conflict if Main moved or would lose a save
```

- **A save derives from its own branch only.** It follows every save the
  branch selects and nothing else, also when the same writer has just
  saved on another branch.
- **An entry only grows.** Replacing its body with a revision that lacks
  one of its saves returns `Conflict`. Any installed saves can be given;
  the entry keeps the maximal ones, and more than three return `Full`. An
  ordinary body, a kind or an alias on an entry returns `Invalid`, and a
  save this journal lacks `Missing`.
- **Devices that work apart can leave an entry several assignments.** The
  branch then shows all their saves together, resolved file by file.
  `head` on the open entry returns each assignment, oldest first in event
  order, which is the same on every device that has the same ones. The
  `descriptor[32..64]` of an assignment is the digest of the revision it
  selects, and equal ones select the same, as after the same fast-forward
  on two devices. The entry's own `info` names only the last one, so
  review what `selected` returns. The next save or publication there
  replaces them all. With more than three saves to join, `selected` and
  `publish` return `Full` until somebody saves on the branch.
- **Files that are only right as a set need an entry of their own.** Read
  the assignment that `info` names with `exact`, not the branch, which can
  show one file from each author. An assignment made with knowledge of the
  others comes after them. A concurrent one that arrives later can still
  take its place, so a reader that must not switch keeps the digest it
  chose. Before Main's first save, `exact` returns `Missing` for its
  assignment, until a branch starts from it.
- **An entry retains everything its revision contains.** To pin a
  revision, give it an entry. A copied digest retains nothing. When the
  disk is full the service removes file bodies that no entry's revision
  contains and no open session shows. An entry or an exact view for a
  revision that lost one returns `Missing`. A device that still has the files
  can make that entry, and [gives them back](kvts.md#paired-filesystem-link) to
  the others with it. Work that was published to
  another branch stays, also after its own branch is closed. A project
  whose first record is from before projects had Main gives nothing back.
- **What was saved together can be found again.** The record of each save
  stays for good. It names every file it changed by File ID, with the size
  and digest of new contents. The save's revision gives the names, and
  shows the project as its author left it, also when a concurrent save now
  shows beside it. So a person can open either of two alternatives whole,
  or go on from it on a new branch. That needs their contents: once a full
  disk has given them back, `exact` returns `Missing`. Keep an entry for a
  revision that must stay readable. A program can compare two revisions.
  It can't yet ask which files one save changed, or what that save
  followed.
- **A full disk can close a branch.** The service sets 2 MiB aside for that
  when a project is mounted. A close can
  use it. Everything else returns `Full` until enough is given back. A write that
  finds the disk full removes what it needs before it returns, and the
  project's other sessions wait meanwhile. The
  1,024 saves and 35,844 file changes that a project's journal can hold are
  a limit that closing branches does not lift.
- **Files keep their File IDs across branches**, and new files get
  distinct ones. Receipts belong to the branch the request was made on, and
  to the [device that made it](store.md#marks-of-other-devices-grdnfar1).
- **Closing a branch leaves open sessions reading.** Their saves and
  waits return `Missing`.
- **A closed branch stays closed.** Its File ID never opens again, and a
  new branch with the old name has another one. A save made elsewhere
  before the close was known there is stored and passed on like any other.
  `std.fs.late(catalogue, after)` returns the first closed branch with such
  saves whose File ID follows `after`, and the revision they make up. Read it with
  `exact`. Create an entry with that body to go on from it, which also ends its place
  in this list. More than three concurrent saves come in parts, one after another,
  and so do saves that have more files together than a branch can.
  `exact` returns `Missing` where a full disk has given back files that the
  save follows. Its author's device still has them. What can be opened here comes
  first, also a save on that branch that such a late one follows, so two devices can
  offer different parts. One exception: where a publication brought both from another
  closed branch, only a device that has the files offers them. A digest of several
  late saves opens only where this call returns them together now, so create the entry
  before you pass it on. To give late work up, close that entry too.
  A device that has yet to hear of the close can get the branch without files
  that were given back. A save there returns `Missing`, or `Unavailable` over a file
  that was given back. After the close it returns the same.
- **Sessions on the same view share it.** Exact views take no `wait` or
  `recover`. A branch holds up to 16,384 files and folders with its root, and
  all open views together 65,536. Nine views, as many as there are sessions beside
  one on the catalogue, have room for 7,281 each. A file or folder takes
  [about 1.5 KB](measurements/fs-open-versions.md) in each view that shows it. When
  a view closes, the service keeps that memory for the next one. The catalogue has room of its own for 1,024 entries
  besides Main, closed ones included. Opening a view returns `Full` when its
  files do not fit beside the others. A save that adds files can also return
  `Full` while somebody else's view is open, and its handle is then gone. So
  can a new branch, once merges have moved some thousand files in open views.
- **Devices that filled a branch apart keep their own files.** Where the files
  of both do not fit into one branch, each device takes only those of the
  other's saves that fit. The rest are sent again later, and are taken once
  enough files are deleted on both.

[The stored records](store.md#projects-with-branches-grdnfil9) ·
[Two branches](../tests/fixtures/fs-store/fs_project_branches.g) ·
[A reviewed merge](../tests/fixtures/fs-store/fs_branch_merge.g) ·
[Two devices apart](../tests/fixtures/fs-store/fs_branch_offline.g)

## 4. Aliases and backlinks

An alias stores an optional immediate target `(fs_id, file_id)`. Absence
makes the entry ordinary. A present reference continues to designate its
target even while the target is missing or inaccessible. Copy does not
write a zero target as a missing marker. Explicitly installing or
retargeting an alias requires edit authority on the entry and a target
handle or equivalent proof of access. Copying an existing reference uses
the copy rule in section 3 and needs no such proof.

Reading, mapping, writing, listing children and ordinary type edits through
an active alias follow it. At every hop, including an intermediate path
component, check the caller's applicable grant and operation rights. The
alias conveys no target capability or key. Someone who can read Team and
Personal can follow Team's `budget` if their grant covers that file.
Someone with authority only in Team can manage the alias according to
their Team rights. Following it yields permission denied or `NotFound`
when existence is concealed. A
recognized missing target gives `DanglingAlias`. Gaining the necessary
access makes the same stored alias usable without a namespace edit.

`info` on an active alias returns the ultimate target's information with
`alias` set to that destination's full `FileRef`. The handle retains the
identity of the entry the caller named. A move of the target preserves
the reference. Compare full pairs for cycle detection. Repeating a pair
gives `AliasLoop`. A write through an alias publishes only in the target
filesystem after checking write authority and the captured bindings.

The alias field itself always edits the named entry. `setinfo(alias=None)`
on an `EDIT_INFO` handle followed by normal close removes the binding.
The entry then exposes its own saved body and type; a newly created
bodyless alias becomes a bodyless ordinary file. `DISCARD` retains the
alias. A patch changing the binding is a separate edit from a patch to
target metadata. A target write never replaces the alias's own saved body.

To create an alias in one publication, open a new name with
`WRITE | EXCLUSIVE`, set its alias target, then close. This publishes the
binding with no blob. Combining content writes with alias installation
on that handle is invalid. To turn an existing file into an alias, use
`EDIT_INFO` and retain its own body.

Containment follows physical parent/child bindings. Recursive deletion
never traverses an alias to its target. To keep every surviving child
reachable, refuse installing an alias on an entry with children. If an
offline child placement races with alias installation, expose the entry
as an ordinary parent while it has physical children. Keep the requested
alias in the entry facts, available to clear. It becomes active again when
the last such child leaves. This rule concerns the alias entry's own
children; an active alias can resolve to a target with children.

Each filesystem maintains a derived multimap `BlobId → set<FileId>` of
direct, visible file bodies and an inverse index from an immediate target
`FileRef` to local alias IDs. Copy updates the destination's indexes
without contacting an external target's filesystem. For `refs(scope, id)`,
join these indexes over snapshots of the caller's granted filesystems,
checking access along each chain. Return each accessible matching file
or alias once by full reference. Omit dangling, looping and out-of-scope
aliases. An entry's dormant body is retained privately. A move within
scope changes a returned
name or parent and preserves membership. Replacing a blob updates both
memberships atomically with the forward entry. The index is rebuildable
from the filesystem and can be searched across the caller's granted roots.
The global blob service has no public index of filenames or accounts.

On the local mount, `std.fs.refs(session, blob)` returns `Full` for more than 4,096 files, or an iterator for
that session's grant. Use `next` and `close` as for a listing. Each result
identifies the physical entry with its immediate alias, revision, parent
ID and name at the query generation. A match at the grant root has an
empty name and parent ID zero. Query order is unspecified.

```mermaid
flowchart LR
    B["Exact Blob ID"] --> D["Direct body matches in grant"]
    D --> I["Find active aliases targeting each full FileRef"]
    I --> G["Admit each alias visible under the grant once"]
    G --> I
    D --> P["Pin physical bindings and their generation"]
    G --> P
```

## 5. Offline facts and the visible namespace

Each replica makes local publications while disconnected. Sync exchanges
authorized immutable edits. Each edit has a unique ID, its author and
captured label, its filesystem, and a causal context identifying the
edits it observed. Group all effects of one local publication together.
A peer verifies authorization, identity, dependencies and the complete
group before exposing its effects. Duplicate delivery is idempotent.
Keep the previous consistent view while dependencies are in transit.
An alias reference is metadata. Shared cross-filesystem imports admit
only targets born in the same copy group.
A [paired link](kvts.md#paired-filesystem-link) transfers a record's contents
before it admits the record. Elsewhere bodies may require a separate fetch
after namespace admission.

A reference model can identify an edit by a persistent replica ID and
monotonic sequence number and encode its context as a causal frontier.
Exact event sets with equivalent semantics also work. Reserve identities
across restart. A total order for concurrent assignments uses a logical
counter greater than those of the observed edits, then replica ID and
sequence in unsigned order. An event's identity binds its canonical
contents; reject incompatible records claiming the same identity.
Only causal inclusion establishes observation. Replaying the same facts
in any order gives the same view.

Keep the following distinctions when implementing that model:

- A birth, explicit content edit, metadata edit or placement edit is a
  direct edit **of one File ID**. Keep its selected base state or sufficient
  witnesses to reconstruct it, including the body selected by a move.
  An unchanged assignment keeps its original version. Merely traversing
  an ancestor, updating an index, or reaffirming a fallback path for a
  move does not directly edit that ancestor for deletion purposes. A
  metadata-only close that changes no field produces no liveness fact.
- A content replacement assigns one complete descriptor. Type and alias
  have their own assignments. Combine independent field changes. For
  concurrent assignments to one field, select the maximum in the defined
  total order. Two writes to one File ID select one whole blob. Retain
  competing content heads with their Blob IDs for recovery until a writer
  observes and supersedes them. An authorized reader can inspect these
  alternatives in revision information. Ordinary reads select one head.
- First resolve the physical parent graph from admitted placements, keeping
  the fallback history of deleted identities. Apply observed deletion and
  ancestor visibility (section 7), then resolve names among visible
  siblings. Derive listing and the direct blob and inverse alias indexes
  and publish them as one locally consistent generation. Resolve external
  aliases when used under the caller's grants, as in section 4. A generated
  name, restored ancestor or cycle fallback never emits a synthetic sync
  edit. An ordinary KV last-writer-wins map on `(parent, name)` would lose
  the other file at the first collision. [Garden KV merge](kvt.md#4-diff-and-merge)

The [G resolver](../src/sys/fs/resolver.g) projects both fixture histories and
retained local publications. Supply a complete authorized group to `receive`, then call
`project` with the retained groups and facts. It selects groups whose exact
observed sets have arrived. It projects each author's observed history to
check inherited field values, metadata changes and placement parents.
Invalid groups and their dependents are excluded and counted in
`Work.rejected`.
Independent groups can still publish. The projection returns the visible rows
and concurrent body heads and emits no edits. File ID 1
is the model's permanent root. Fixtures use filesystem numbers and opaque body
strings. Mounted histories use full filesystem IDs interned within the mount
and canonical descriptor bytes. The separate [archive encoding](store.md#resolver-groups-grdnfil7)
retains exact dependencies, observed members and the author’s original result.
An authorized pinned reader can call `std.fs.head(session, reader, ordinal)`
from ordinal zero until `End` to inspect each content assignment, Blob ID and
descriptor. Its assignment token identifies the edit group.

| Reference fact | Effect in the author's snapshot |
|---|---|
| Birth | Introduces a fresh ID and its initial placement and fields. A copied subtree can carry a stored alias alongside its physical children. |
| Change | Replaces a body with a descriptor or assigns changed metadata. An inherited field keeps its exact value and stamp. Installing an alias requires a childless entry. |
| Move | Changes the placement and carries all selected fields with their original stamps. |
| Fallback | Reaffirms a selected fallback on a move's old or new ancestor path, with its original basename and attribution. It carries no field assignment. |
| Delete | Covers the observed physical member by ID. The group covers each visible child of every deleted member. |

Move and delete [fact builders](../src/sys/fs/resolver/edit.g) take the
author's physical snapshot. A move captures selected field versions and
reaffirms the fallback placements it traverses. A deletion captures
physical IDs. Build the [backlink index](../src/sys/fs/resolver/index.g)
from the visible rows of the granted filesystems. The [guest
fixture](running.md#tests-by-subsystem) exercises this projection. Its
[move measurements](measurements/fs-offline-resolver.md) count retained
facts, candidate edges and comparisons.

### Sibling name collisions

For each effective parent, group visible children by their requested name
bytes. The smallest numeric File ID keeps the exact name.
Reserve the winners of **all** groups first. Process remaining children
by ascending File ID. Insert ` [conflict: Anne]` before the extension in
`report.pdf`, using the label captured by the placement that requested the
name. On collision try ` [conflict: Anne 2]`, then 3 and so on. This
handles two devices belonging to Anne and a literal user-created file
called `report [conflict: Anne].pdf`.

To make that rule byte-reproducible, split on the last ASCII dot only if
it has bytes on both sides. Use the captured label with slash, NUL and
ASCII controls replaced by underscore; use the author ID in lowercase hex
for an empty label. Keep the fixed suffix punctuation and decimal counter.
To fit 255 bytes trim the end of the stem first, then the extension, then
the label, always at UTF-8 character boundaries. Omit an extension reduced
to its dot. Test each resulting candidate against the reserved and already
assigned names. The effective name is the real name for lookup and listing.
If the winner leaves, the remaining sole claimant regains the requested
name. A user rename changes the request and its captured label.

### Parent cycles

The parent resolver follows [Evan Wallace's mutable tree hierarchy](https://madebyevan.com/algos/crdt-mutable-tree-hierarchy/).
For each child retain a candidate per distinct parent. A move records the
new parent at one plus the child's highest observed placement counter.
Store the requested basename with the placement so a fallback restores a
consistent location. At equal counters on the same edge the edit order
breaks ties. Keep the greatest `(counter, edit order)` for that edge.

Initially choose each child's highest counter, breaking ties by ascending
parent ID. Mark nodes whose chosen path reaches the permanent root. While
others remain, take an edge from an unrooted child to a rooted parent,
highest counter first, then ascending parent ID and child ID. Attach the
child there and continue. Retain the skipped candidates. A user move also
reaffirms fallback edges on the old and new ancestor paths in its publication,
raising their counters while preserving their placement names and attribution.
Bound the walk and wait for a complete rooted history before publication.

For example, A and B start under the root. Offline, one writer puts A
under B and another puts B under A. If A has the smaller ID, its edge back
to the root wins the fallback tie. B then attaches under A. Moving B to D
from this visible tree reaffirms A's root placement. A stays at the root.
Alias pointers are outside this graph.

## 6. Read views and errors

All operations in a list, mapping or read view agree on the selected
generation or blob. New opens on live sessions observe the latest
published local generation.
After a delete an existing byte reader may finish its pinned revision.
Fresh traversal follows the current namespace. Every use checks session
and rights. A namespace mutation additionally checks current scope, even
if the client originally obtained its handle before a move.

`std.fs.snapshot(root, file)` selects the current generation once, before
acknowledging the read-only session. Only its first request can ask to
keep this generation with `SNAPSHOT`. The caller checks the reply before
passing the session on. An older owner refuses the operation. The root
capability selects the mount
and the File ID selects the subtree. Paths, File ID lookup, child lists,
alias targets, metadata, body heads and bytes agree on that generation,
even for a grandchild first opened after a rename, replacement or deletion.
A later move into the subtree cannot grant access to an older body. The
root entry's own revision may be unchanged across these snapshots.

The service keeps the generation private and walks retained binding and
version chains on demand. Dropping the session releases the view. It ends
on service restart. Each request still needs membership on a private mount.
Exporting a copy also requires current access to the source entries.
Snapshots deny `wait`, `recover` and `refs`, which query live state.

Distinguish malformed input, denied authority, absent binding, occupied
exclusive destination, failed revision precondition, containment cycle,
alias loop, dangling alias, cross-filesystem move, capacity exhaustion,
unavailable data and failed integrity verification. A capacity failure
must never publish a prefix of a move, copy, delete or writer. Offset and size
overflow are invalid input. Bound in-flight work and check depth, counts
and lengths before allocation. Under a narrow grant an inaccessible name
or ID may be indistinguishable from an absent one.

## 7. Observed recursive deletion

`delete(f)` requires authority to remove the binding and the physical subtree
it contains. It records the **visible physical subtree in the deleting replica's
snapshot**. For each member, including `f`, record its File ID and the edit
history the deletion covered. An equivalent compact representation must
expand to that exact observed set. Commit it atomically. Another replica
must never rerun the recursive traversal against its own newer tree. That
would erase children the deleting person never saw.

1. A direct edit survives if no deletion covering that File ID observed
   the edit. Evaluate against all admitted deletions. Old births and
   revisions received again remain covered. An unseen, concurrent direct
   edit preserves the identity in its own right.
2. For each such identity, resolve its surviving state from its direct
   edits and their base witnesses. A surviving content edit provides its
   new blob. A surviving move can keep the body it moved. A direct edit
   to one file supplies no liveness to its children. A write based on an
   already restored, bodyless parent starts from that bodyless view.
3. Keep the permanent root and the physical ancestor chain of each
   survivor at its selected placement. A covered ancestor required solely
   for this chain is visible with its **original File ID, no blob and no
   active alias**. Use its placement and requested name, with ordinary
   sibling conflict resolution. Its prior type is absent in this
   minimal view. Its deletion evidence remains. When its last surviving
   descendant leaves, the ancestor disappears unless it has since been
   directly edited. A new file of the same name is a different identity.

Suppose `Drafts` has its own blob and children `report` and `old-notes`.
One person deletes the whole tree. Anne works offline.

| What Anne did outside the delete's observed history | What both see after sync |
| --- | --- |
| Nothing | The whole observed tree disappears. |
| Edited `report` | `Drafts` returns without a blob. `report` has Anne's blob. `old-notes` stays deleted. |
| Moved a photo into `Drafts` | The same photo and blob are under the original, bodyless `Drafts`. Untouched observed children stay deleted. |
| Moved `report` out | `report` keeps its ID and selected body at the new location. Nothing requires `Drafts` to return. |
| Edited a grandchild | Restore only the needed ancestors without blobs and the edited grandchild with its contents. |
| **Edited `Drafts` itself** | **The original `Drafts` returns with Anne's new blob. Both untouched children stay deleted. It survives with zero children.** |
| Edited both `Drafts` and `report` | Both keep their new blobs. `old-notes` stays deleted. |

If the deleter had already observed Anne's edit, the delete covers it.
Removing a visible name updates the reverse index. A provisional ancestor
never indexes the old blob. Keep enough history for replay, late arrivals,
fallback selection, and any surviving move's base body. Reclamation needs
a proven causal checkpoint or acknowledgment policy covering every replica
that may still submit earlier edits.

## 8. Acceptance

On two instances of one shared filesystem, author offline creates, writes,
moves, copies and deletes. Deliver the same edits in opposite orders, with
duplicates, a dropped connection and a reboot. Compare File IDs, parent
IDs, effective name bytes, selected blobs, type, aliases and reverse lookup.
The results must agree. Every live physical file is reachable once from
the root. Every sibling name resolves to the ID that listing reports.
Pinned reads see whole revisions. No lookup grants extra authority.
Section 7's directly edited parent and its bodyless counterpart must both
be demonstrated. Paired crash recovery and replay have a [guest test](running.md#paired-filesystem-sync).
[Step 7](file_system_plan.md#7-share-an-encrypted-filesystem-between-accounts) extends these cases to encrypted membership.

### First end-to-end test for step 7

Run the [opening history](#membership-and-epochs-step-7-design) on independent
Garden stores through a recording relay and retention provider. This is the
first implementation acceptance test. The paired harness supplies the model
for controlling delivery and comparing rebooted stores. The local
[guest fixture](../src/tests/fs_resolver/epochs.g) gives
[sys.fs.epochs](../src/sys/fs/epochs.g) verified statement keys, expanded
edits and the membership chain. The filesystem validates each candidate in
its exact causal base, requires successor edits to include every earlier
close member, then passes the admitted groups to the namespace resolver.
The guest exercises B1/B2/A2/C and both
[ambiguous histories](../src/tests/fs_resolver/forks.g) in opposite orders.
It checks withdrawal, open evidence, body heads and rebuilt indexes, and
reconstructs the view from the received inputs. Run it with
`./run.sh _build/tests/fs_resolver.g.bin` after `gmake full`.

The mounted service archives these verified inputs, fences current access
while a close waits, and installs the completed view and its tokens in one
generation. A later queued close can keep current access fenced while an
earlier close completes. A disposable-disk fixture supplies verifier output privately
and reboots the ordinary Garden filesystem at both publication boundaries.
The paired peer and file-client protocols have no verified-evidence input.
Device enrollment, wire verification, key wrapping and the recording relay
remain part of the encrypted end-to-end test below.
[Stored format and recovery](store.md#verified-membership-journal-grdnepc1) ·
[Mounted acceptance](running.md#mounted-membership-recovery)

1. Seed Team with Anne as owner, Ben as writer, and two enrolled devices of
   read-only member Ruth. Give a fourth account, Lee, only a ciphertext Blob
   ID. Start both of Ruth's devices from the same epoch 1 namespace, before
   B1. Save B1, B2 and A2 through the file interface using the three literal
   texts above. Deliver B1 to Anne before removal. Disconnect Ben, reboot
   him, unlock his enrolled device and save B2 under the new mount author
   while Anne is unreachable. Capture the signed transition **C** and wraps.
2. Deliver **C, A2, B2, B1** to one Ruth device and **B1, B2, A2, C** to the
   other. Duplicate the records, lose an acknowledgment and restart the
   second device after B2 becomes visible. Withhold B1 on the first device
   long enough to check that A2 cannot publish against an incomplete base.
   After replay compare the admitted ID/digest set, every visible row and
   conditional revision, body heads and both indexes on Anne and both Ruth
   devices. Open `report` offline from retained bytes. Expect “final” on
   its original ID, one direct `refs` match for A2 and none for B2.
3. Give Ben the verifiable close and a copy of A2's ciphertext. Verify he
   cannot open it. Disconnect both the relay and the retention provider,
   reboot Ben and unlock his local store. With both still unreachable,
   recover B2 into Personal and read back exactly “field notes”. Reboot
   again and reopen the copy offline. Replaying B2 at a continuing replica
   leaves Team untouched. Have Ruth send a correctly signed and sealed edit
   under her own device key.
   Each recipient must refuse it. Substitute a group digest or corrupt a
   tag and check that the current generation and indexes survive intact.
   Lee can GET A2's stored bytes but cannot open them, list Team or call
   `refs` on it. Inspect the envelopes, recorded relay/provider traffic
   after transport decryption, and Lee's cache. Require zero disclosures of
   the fixture's filenames, file plaintext, plaintext hashes or usable keys.
4. With a fresh Team-only recipient, have Anne copy `Personal/Drafts` over
   an existing Team leaf. Use two entries sharing one source descriptor, an
   internal alias and a link to a Personal file outside the selection.
   Verify the copy returns `Denied`, the previous Team leaf survives
   reboot, and the target received zero requests. Grant the recipient
   separate Personal access and repeat the refusal. Remove the outside
   link and interrupt resealing. Retry and check fresh File IDs, one new
   destination descriptor for both bodies, preserved times and an internal
   alias that opens the new Team target.

Run these variations on independent copies of the fixture. A negative
write check uses an otherwise authorized writer so a missing write grant
cannot mask the result.

| Variation | Required observation |
| --- | --- |
| Before C, Anne moves a file out of Drafts. C includes the move and grants another device write access to Drafts. | A signed edit based on a snapshot omitting the move is refused. An edit naming the full base waits for a missing move, then fails scope for the moved file. Editing a file still inside Drafts succeeds. |
| A second enrolled writer remains on epoch 1 after Anne signs C, saves a new name and bytes, and sends the save to Ben before either learns of C. | Ben reads both. C excludes the save from Team. Ben can still read the epoch 1 ciphertext and cannot open Anne's epoch 2 edit. |
| Withhold A2. Save B1's conditional token, observe B2, then deliver C restoring B1. Separately, deliver two signed variants X and Y under one publication ID and close on Y. | The pre-close B1 and B2 tokens conflict at both conditional open and publishing close. A token read for X conflicts on Y. A fresh token succeeds from the same final view. Replicas receiving opposite orders agree on the final token, including one that never saw the excluded variant. |
| Two Team writers save different files through local Drafts handles using the same client and sequence. Deliver both groups in opposite orders, then retry each request after remount. | Both files and body heads appear on each replica. Each device recovers its own original result under Drafts. A claimed operation root outside the device grant, or a write outside the signed operation root, is refused. |
| A writer signs two groups at different sequences birthing the same File ID from a base without it. Each has a dependent save. Deliver both branches in opposite orders. | While open, both births and both dependents are suspended on both replicas. A close choosing one birth and its save restores exactly that branch. A close choosing both is invalid. Replays preserve rows, heads, tokens and indexes. |

An enrolled writer can rename an entry or move it between parents within
the session grant. The service resolves both handles and checks both
parents before handing the binding change to the writer. An intervening
journal entry that changes the view invalidates the proposal. One signed
group carries the placement, any ancestor fallback placements and the
observed deletion of a replaced leaf. The body keeps its original
assignment. Moving onto the same binding without `EXCLUSIVE` keeps the
revision and records only a [local receipt](store.md#local-signed-move-receipt-grdnmov1).

```mermaid
flowchart LR
    A["Programs/Renamed"] -->|"FileRef and Shelf/Game"| B["Check both parents"]
    B --> C["Sign move and leaf deletion together"]
    C --> D["Retain encrypted group"]
    D --> E["Commit event and retry receipt"]
    E -->|"Install or replay"| F["Shelf/Game has the original FileRef"]
```

On an enrolled writer’s device, a recursive delete signs the physical File IDs
visible under the selected entry. The local receipt recovers the entry’s
metadata at deletion. Peers apply the signed IDs against the writer’s causal
history. A concurrent edit to a child restores its bodyless parent. A direct
edit to the parent preserves its new body while its untouched children stay
deleted. [Step 7 acceptance](file_system_plan.md#7-share-an-encrypted-filesystem-between-accounts)

## 9. Decisions before freezing formats

For [offline founding](file_system_plan.md#offline-founding), compare
the existing 16-byte filesystem name with the full [foundation
digest](spaces.md#permanent-identity). Measure [File ID allocation](file_system_plan.md#file-id-allocation)
separately. Keep both fields of existing FileRefs stable. Document
the read path for account-founded mounts before writing a new version.

Two v1 choices deserve review with the first callers. Concurrent content
writes to one identity select one readable head and retain the alternatives.
Physical children keep a concurrently installed alias dormant until those
children leave.
These choices give `info` and path traversal defined results even
when an instance has been offline.

The local formats already specify descriptor bytes, timestamps, edit
groups, disjoint File ID ranges and request limits. The retained-blob
protocol defines admission and the receipt for a verified upload.
Production retention and quota policy remain open.
[Verified public range reads](#verified-public-range-reads) · [Local records](store.md#private-records-and-local-blobs) ·
[Retained uploads](../ap/protocol.md#retained-blobs)

The step 7 policy fixes who can sign a change, which old groups survive
rotation, and how to recover work. Before using it on personal data,
resolve these questions with the named owners.

- **Filesystem.** How large can an epoch's close and causal evidence grow?
  Choose bounds, an exact commitment encoding and a checkpoint or retention
  rule that still proves late inclusion and exclusion after a reboot.
  Specify canonical signed bytes, version rejection, replay and crash
  vectors, and persistent compatibility.
- **Vault and account owners.** Select the reviewed hybrid recipient
  encryption suite and specify how enrollment authenticates both public
  components. Specify the ML-DSA parameters for owner and writer signatures.
  Agree on AEAD, key separation and nonce allocation across
  forks. How can Anne replace a lost sole membership signer without two
  devices signing successors? Until a recovery protocol exists, loss of
  that signer stops membership changes. An authorized reader can still
  copy retained files into a newly created filesystem.
  [PQC migration plan](pqc_plan.md#2-private-filesystem-membership)
- **Account-sync and retention owners.** How does an offline device discover
  a current head, fetch a missing close (including after removal), and
  retrieve opaque records under bounded storage? Agree on the encrypted
  descriptor envelope, digest verification and what a retention receipt
  covers before putting private blobs on the provider.

[Stored-data contract](store.md) ·
[Implementation plan](file_system_plan.md)
