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
handles. The supervisor supplies isolation, capabilities, memory, channels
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
   [Paired receiver](../src/sys/fs/peer.g) · [Group admission](../src/sys/fs/groupwire.g) ·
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

A blob descriptor binds its format, logical payload length, a verifiable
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

The current local store keeps every sealed blob. A store that reclaims
space must keep blobs needed by a live entry, a dormant alias body, a
pinned reader or mapping, a retained G source asset, an outstanding upload,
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

At close, a buffered writer copies its payload into a flat private record.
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
receipt, and where a retained, saved or shared revision is read without a
file handle. The store checks each 2 MiB block against its hash where it
is read, and a block that fails answers `Damaged`. `std.fs.read` copies
small ranges. `std.fs.maprange`
returns up to 2 MiB of a pinned body in one Memory object and reports
the exact byte count at EOF. Long-lived readers can use `memread` on each
reply without consuming mapping addresses. A caller can reuse a 2 MiB input window with
`std.fs.writememory`. `sys.fs.blobs` retains its 64 KiB sequential append
and range interfaces, and reads flat records created by earlier versions.
[Descriptor and local placement](store.md#private-records-and-local-blobs)

```mermaid
flowchart LR
    W[Offset write] --> B[Buffer up to 512 KiB]
    B -->|close while buffered| A[Stage payload in flat child]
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
pinned revision as read-only bytes. Nothing is copied and no byte of the
body is read to do it. The filesystem answers with a capability to the
Space its record store keeps the blob in, holding READ and TRANSFER
alone, and the record's size. The client's runtime maps that Space into
its own windows (`recordmap`). A body kept as 16 MiB extents takes one run
of windows with each extent's blocks after the last's, so the bytes are
contiguous in either placement.

```mermaid
sequenceDiagram
    participant C as Client cell
    participant F as sys.fs
    participant S as sv
    C->>F: MAP, the whole body
    F->>S: open the record's Space, clone it with READ and TRANSFER
    F-->>C: reply with the capability and the record's size
    C->>S: map the Space's blocks, live and read-only
    Note over C,S: nothing is loaded yet
    C->>S: first read of a block faults
    S->>S: load 2 MiB from the store, check its hash, keep it in the block pool
    S-->>C: the read continues
    Note over C,S: a second cell that maps the body reads the same unit
```

sv loads a 2 MiB block the first time a cell reads it and keeps it in the
block pool, where every cell that maps the body reads the same unit. The
units are charged to no cell. A clean unit can be evicted when the pool is
full and is loaded again at the next read. A mapping copies and reads
nothing of the body, whatever its size, and a read costs 2 MiB of the pool
for each block it touches.
[Measured with a 36 MB body](measurements/blob-map.md)

A mapping takes objects from two slots' quotas of 128
(`SYS_OBJECTS_SHARE`): one Space object for the body, charged to the
filesystem's slot, and one for each 16 MiB extent, charged to the slot
whose cell first opens it. That is the mapping cell's slot, or the
filesystem's for an extent it read from last and still has open. Cells
that map the same body share them. Each stays charged where it was made
until the last cell that maps the body has ended.

The bytes stay mapped until the cell ends, and the runtime holds the
capabilities for that long. The store keeps every sealed blob today. A
Space it retires keeps the mappings of its open handles until they close.
A mapped read ends the cell where a block fails its hash or the pool has
no unit to load it into.

The map answers `Full` when the cell has no free run of windows as long
as the body, or when the cell or the filesystem has no object left for
it, and `Invalid` for a body one of whose 16 MiB extents was never
written, which has no block to map. A
part never written inside a written extent reads as zeros. `read` and
`maprange` serve such a body, and answer `Damaged` for a block that fails
its hash.

Three debts are named here. The unit is the store's 2 MiB block, so a
reader that takes a few bytes from many places loads far more than it
reads. A cell cannot give a mapping back before it ends: a body's
windows, of the 2,048 a cell has, are its own until then. And a mapped
body's objects stay charged to the slots that made them while any cell
maps it: the body's own to the filesystem's slot, and an extent's to its
first opener's, after that cell has ended too. With 128 different bodies
mapped at once, or fewer where the filesystem read from their extents
first, the filesystem has no object left. It then answers `Full` to
whatever needs one, a seal, a range's Memory, or an open, a read or a map
of a record it does not have open, until a mapping cell ends. Mapping by
page, an unmap, and a charge that follows the cell that maps each wait
for a caller that needs them.

### Remote retention

The AP stages authenticated uploads on private disk or streams
multipart parts to a private bucket. It publishes the verified payload and then its
descriptor. Its receipt confirms that both are readable at the configured read
base. The filesystem records the receipt after a successful export. If an
export is interrupted, the caller must request it again after restart. The
provider reports how many bytes it retained so the upload can continue.
The reboot fixture persists a pending job and retries it on unlock.
Local namespace, reader and offline-use pins have their own lifetimes.
A signed-out Garden with the read base can fetch and verify both objects
after the publisher and AP stop.
[Protocol, limits and durability](../ap/protocol.md#retained-blobs)

### G source assets and `resource`

The G declaration `resource GRADIENT "shaders/day.wgsl"` binds
`GRADIENT` to the exact saved WGSL bytes. At launch the loader maps those
bytes as a read-only `slice byte` for the lifetime of the cell. The program
can pass that slice to `createshadermodule`. A PNG supplies its encoded
bytes too. Decoding and preparing GPU resources belong to consumers.
G treats `resource` as a keyword only when it introduces a top-level
resource declaration. Elsewhere it is an ordinary identifier.
[G resources](lang.md#resources) · [Gradient shader](../tests/fixtures/source-resource/shaders/day.wgsl)

| What is being named? | What to keep and who uses it |
| --- | --- |
| The author's file | The declaration keeps a logical asset name. In the editable workspace the source service binds it under an explicit root grant and records the stable `FileRef` and selected `BlobId`. Home can show the filename, type and preview within the editor's authority. |
| The file revision | `fs` returns its immutable descriptor and a pin in a single snapshot lookup. An editor can retain that exact revision across a rename, replacement or deletion. A bodyless file has no revision to bind. A sealed zero-byte file yields an empty slice. |
| The bytes the program uses | The checked source definition binds the logical name to the SHA-256 and length of the **raw payload bytes**. A different timestamp or encryption envelope can change the descriptor ID while leaving these bytes identical. The source and launch records retain a verified way to obtain those bytes. |

Resolve the authoring path relative to the working tree's granted asset
root using section 3, including alias authorization. From that one read
view, `fs` supplies the selected revision, raw payload digest, byte length
and corresponding pin. For encrypted files this requires authorized
access to the plaintext. Computing or caching its digest must never make
a private payload readable to anyone who merely knows that digest.
A source mirror can
round-trip a real `.wgsl` or `.png` file at that relative name. Compile
and run a committed or installed revision using its recorded bindings.
A recipient can build the same program without the author's filesystem;
a local file of the same name cannot substitute for a missing payload.
The logical name is visible in shared source. Keep private file references,
filesystem keys and local provenance out of the public closure.
[Source identity](source.md#sharing-source-by-hash) · [Source mirror](source.md#7-the-mirror)

**Local binding.** The instance source service binds and exports resources in
the `mirror` working tree. The source graph retains the raw byte identity.
Its private working-tree record locates the filesystem pin across reboot.
[Run the local WGSL example](running.md#local-g-source-resources)

**Executable resources.** The compiler lists reachable resources in full-name
order. The executable records their SHA-256 digests and lengths. Its footer
binds the program code identity and each ordered logical path, so renaming
a resource preserves the G code hash but yields a distinct binary. When the
SDK or in-instance compiler builds the program, the
source cell checks this manifest and records the executable hash with the
logical paths in its private store. This lets a later start by binary hash
recover the original bindings. Init asks the source cell for the exact
payloads. Source reads each retained revision through its working-subtree
grant. If Source attaches during membership recovery, it can request public
receipts while it waits. Once the configured File ID becomes accessible,
the same session can use its private subtree. If sign-out retired a bound
session, Source's next private lookup receives `Stale`. It obtains the
configured subtree from init and retries the lookup once. Init verifies the immutable
mapping against the executable before starting the cell. G exposes each slot
as a slice before global initializers run. A named spawn uses its enrolled
program's mapping. A same-binary spawn
inherits the parent's mapping. Keep the filesystem and its boot dependencies
free of resources that need that service. The system image may distribute
a public catalog of immutable files. Init can satisfy an entire manifest
from that catalog at cold boot, including before the filesystem exists.
Source can also bind and export those exact public bytes. An ordinary
mirror import on a system without a working-tree grant can bind files
whose bytes match the public catalog. Supplying an explicit import request
ID selects the editor save protocol and requires its filesystem grant. The public
catalog is built from the explicit `SYSTEM_ASSETS` list in the Makefile.
[Source and build responsibilities](source-build.md) · [G startup](lang.md#handles)

```mermaid
flowchart LR
    E["Home or mirror import"] -->|logical name and root grant| S["source cell"]
    S -->|bind file revision and pin bytes| F["fs cell"]
    S -->|checked program and asset slots| I["init"]
    I -->|resolve enrolled executable hash| S
    F -->|retained revisions| S
    S -->|immutable payload mapping| I
    I -->|start with populated slots| C["G cell"]
```

**Save and Used by.** `refs(scope, blob_id)` answers which files represent
a blob. The source service separately derives which source nodes in an
authorized working tree use a `FileRef`, and which use particular bytes.
It can scan forward bindings initially. Other file formats can expose
uses through explicit references understood by their owner. `fs` treats
their payloads as bytes. If day and night shaders happen to be identical,
an edit to day rebinds day's users by logical file identity. Renaming the
file preserves that identity. Replacing its path with a fresh File ID
requires an explicit rebind. Home and mirror import use the same source
operation. Earlier commits and installed programs keep their exact bytes.

#### Saving a file and rebinding its dependents

An integrated editor save has **two publication points**. First `fs`
publishes the file. Then source updates all selected dependents in one
transaction on the chosen working tree. Between them, a file reader can
see the new shader and a program can still run with its old, pinned bytes.
If Anne changes the source head, the author's shader edit still deserves
to be saved. A source conflict leaves the file save intact.

Each cell owns its store and can use Garden's multi-space `COMMIT` inside
that boundary. One call publishes all dirty blocks of the spaces for which
its caller presents write handles. Sharing those handles would give one
cell authority to publish unrelated edits in the other's store. Keeping
both service views atomic would also require each cell to withhold its
new in-memory root until the joint decision. The two-publication design
needs only an immutable revision and a conditional source update.
[Commit contract](../cell/sys.h) · [KV transactions](kv.md) ·
[Garden engineering principles](../AGENTS.md#27-a-few-simple-composable-parts)

1. **Remember the edit.** Before sending the publishing close, the editor
   durably records a fresh save request ID, the intended working tree and
   expected head, and the selected declarations with their prior bindings.
   Home and mirror import follow the same protocol.
2. **Save the file.** On a successful `SYNC` close, `fs` records a receipt
   with the file publication and retains its revision for this request.
   The receipt identifies the written `FileRef`, exact descriptor `BlobId`,
   verified raw digest and byte length. The editor can recover the same
   receipt under its grant by request ID after a lost reply or restart,
   even if another writer has replaced or deleted the file. A definitive
   close failure ends the edit without a source update. An unknown outcome
   stays pending until `fs` confirms whether that request published.
3. **Rebind the selection.** Source verifies the retained revision under
   the caller's authority, acquires the pins needed by the new source
   closure, and conditionally publishes all selected bindings against the
   expected head. Record success for the save request in the same durable
   source transaction. Replaying a successful request returns its outcome,
   even if the head has since advanced. Request IDs, receipts and private
   file references stay out of the public program identity.
4. **Retry a pending rebind.** Show “File saved. Source update pending.”
   Resume from the receipt. If the head moved, read the new head and check
   the original selection by declaration and prior binding. If all still
   match, retry against that head, preserving unrelated edits. If a selected
   declaration was removed or retargeted, keep the update pending for the
   editor to reconcile or discard. Every attempt uses the saved descriptor,
   digest and length. Reopening the path or asking for the current blob of
   the same File ID could silently pick up a later save. Recheck authority
   on retry. Once completion or explicit abandonment is durable, release
   the pending pin. A successful rebind leaves the source closure's pin in
   place. Discarding the pending update never rolls back the file.

On the local instance, source owns the editor journal in its private
session map. The working head is the root of the `mirror` session on
`main`. A later source commit advances the ref through the ordinary commit
operation. Each save uses `SYNC_SAVE`, a synchronous body close that pins
the request. `VERIFY_SAVE` (32) checks the published descriptor and
payload through the current grant. A durable source success transfers
the pin with `COMPLETE_SAVE` (34). Abandonment uses `RELEASE_SAVE` (33).
An editor with its own writer can prepare the source intent and issue
that close itself. For an existing declaration, the editor reads by FileRef.
`std.fs.writebyref` issues a conditional `LOOKUP` with mode `WRITE`, the
filesystem ID, File ID and expected revision. It returns a writer for the
physical file under the current grant. After reboot, repeating `save-file`
with the original input reissues that close if its receipt is missing. A concurrent body or alias
change can refuse the close. A replacement at the old name is untouched.
Mirror import stages its proposed namespace tree
after canonical size and path checks. If several files change, it keeps
each close ID under the same intent and publishes one working root. Paths
that resolve to the same FileRef share one close. Conflicting bytes for
that FileRef fail preparation before publication.
[Public operations and guest test](running.md#local-g-source-resources)

```mermaid
sequenceDiagram
    participant E as Editor
    participant S as Source
    participant F as Filesystem
    E->>S: Persist selection, prior bindings and expected root
    E->>F: SYNC_SAVE with request ID
    E->>S: Rebind request
    S->>F: Verify pinned receipt under current grant
    S->>S: Compare selection and commit root, proofs and success
    S->>F: Transfer request pins to source
    S-->>E: Return recorded working root
```

For example, save shader B, then save C to the same File ID before B's
source update can run. Retrying B can bind only B. If C has already
rebound the same declaration, its changed binding requires reconciliation.

#### Sharing and retention

Include the reachable asset inventory with a
shared program. A manifest supplies a blob locator for each byte identity
under the applicable sharing policy. The raw digest alone grants no access
to decrypted bytes. Publishing source with a private asset requires an
authorized export of the bytes for the intended audience, or a recipient
with independent access to the protected payload. Fail before promising
a share or install that cannot be completed. Never publish a plaintext
asset as a side effect of hashing private source dependencies. Publishing
a binding also discloses its logical name, length and byte digest. The
digest allows someone with a candidate file to test whether it matches.

For the public retained provider, the operator authorizes the audience with
`garden src publish HASH --export-public`. Anyone who knows the public
blob locator can fetch that export. The provider authenticates uploads.
Init gives Source its own filesystem session. A session without an author
grant can request public assets and reopen retained public bytes.

Source pack v2 carries each reachable raw digest and length. The recipient
reconstructs the closure, checks the inventory, and asks `sys.fs` to retain
the matching blobs. The filesystem verifies the descriptor, extent and raw
SHA-256 before issuing a durable receipt. Source then commits the installed
flag and all its asset roots together. Interruption may leave verified bytes
in the filesystem cache. Existing installations keep their roots, and a
retry reuses verified records. Dropping a program releases its Source roots.
The retained record store currently keeps sealed records. Live mappings
independently retain their backing.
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
   publication's request identity on retry. For an integrated editor save,
   recover the retained revision from that same close result as specified
   in [Saving a file and rebinding its dependents](#saving-a-file-and-rebinding-its-dependents).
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
defines recursive delete.

For both `move` and `copy`, resolve destination prefixes from the supplied
parent handle and require them to exist. At publication, `EXCLUSIVE`
requires an absent destination. Default mode can atomically retire an
occupied leaf, including an alias entry. Both modes refuse replacement of
a destination with children. Validate the source binding, the destination
and authority for both before publishing.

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
boot-private copy key derived from the supervisor's mount nonce using mount
counter zero. Public mount epochs start at one. A fresh boot generates a
fresh key. A receiver takes a private copy, verifies the tag and token,
rechecks its grant, alias path and leaf, and verifies every supplied body
before retaining any of them. Recover a completed result through the destination grant.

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

On the local mount, `std.fs.refs(session, blob)` returns an iterator for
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
Fetching file payload bytes is independent of receiving a complete
namespace edit.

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
generation or blob. New opens observe the latest published local generation.
After a delete an existing byte reader may finish its pinned revision.
Fresh traversal follows the current namespace. Every use checks session
and rights. A namespace mutation additionally checks current scope, even
if the client originally obtained its handle before a move.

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
[guest fixture](../src/tests/fsresolver/epochs.g) gives
[sys.fs.epochs](../src/sys/fs/epochs.g) verified statement keys, expanded
edits and the membership chain. The filesystem validates each candidate in
its exact causal base, requires successor edits to include every earlier
close member, then passes the admitted groups to the namespace resolver.
The guest exercises B1/B2/A2/C and both
[ambiguous histories](../src/tests/fsresolver/forks.g) in opposite orders.
It checks withdrawal, open evidence, body heads and rebuilt indexes, and
reconstructs the view from the received inputs. Run it with
`./run.sh _build/tests/fsresolver.g.bin` after `gmake`.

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

On an enrolled writer’s device, a recursive delete signs the physical File IDs
visible under the selected entry. The local receipt recovers the entry’s
metadata at deletion. Peers apply the signed IDs against the writer’s causal
history. A concurrent edit to a child restores its bodyless parent. A direct
edit to the parent preserves its new body while its untouched children stay
deleted. [Step 7 acceptance](file_system_plan.md#7-share-an-encrypted-filesystem-between-accounts)

## 9. Decisions before freezing formats

Two v1 choices deserve review with the first callers. Concurrent content
writes to one identity select one readable head and retain the alternatives.
Physical children keep a concurrently installed alias dormant until those
children leave.
These choices give `info` and path traversal defined results even
when an instance has been offline.

The local formats already specify descriptor bytes, timestamps, edit
groups, disjoint File ID ranges and request limits. The retained-blob
protocol defines admission and the receipt for a verified upload.
Independently verifiable remote ranges and production retention and
quota policy remain open. [Local records](store.md#private-records-and-local-blobs) ·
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
