# Implementing the Garden file system

The G file service implements multi-extent local blobs, atomic publication,
scoped paths, aliases, copy and observed deletion. Its resolver projects
complete edit groups on explicitly paired instances. Encrypted membership
remains in step 7. [Filesystem specification](file_system.md) ·
[Local service acceptance](running.md#local-file-service) · [Stored-data contract](store.md#local-file-publications)

## Boundaries and sequence

[`sys.fs`](../src/sys/fs.g) owns the namespace and immutable blobs in a private
store. Init grants it storage and connects clients through scoped endpoints.
[`std.fs`](../src/std/fs.g) supplies the client protocol. Source owns G
dependencies, and init sets up executable assets when it starts a program.
A root may omit the file service.

```mermaid
flowchart LR
    B["1 · Seal and verify a local blob"] --> F["2 · G fs cell and atomic close"]
    F --> N["3 · Scoped paths, snapshots and lookup"]
    N --> D["3 · Local move and observed delete"]
    D --> C["3 · Aliases, indexes and subtree copy"]
    N --> A["G resource · bind and run a local shader"]
    M["4 · Offline resolver on in-memory histories"] --> I["Integrate grouped edits and projection in fs"]
    C --> I
    I --> S["5 · Two instances and crash recovery"]
    B --> G["6 · Global blob availability"]
    A --> P["Add by hash and run the shader offline"]
    G --> P
    S --> E["7 · Membership and E2EE"]
    G --> E
```

## 1. Seal, retain and read one local blob

Local seal and pin verify and retain the payload and versioned descriptor.
Descriptor identity covers the length, timestamps and payload reference.
[Canonical bytes and hashes](../tests/blob-v1.json) · [Blob records](store.md#private-records-and-local-blobs)

Small buffered files seal into flat private records. Larger writes checkpoint
owned 16 MiB extents. Close verifies the complete payload and publishes the
flat record or one manifest under its v1 Blob ID. Recovery retires abandoned writers.
The [large-file guest](running.md#multi-extent-local-blobs) streams 3 GiB
and 20 GiB through the filesystem and checks both files after reboot.
The replacement tests cut power on either side of publication, check pinned
readers and receipts, and measure recovered free space, including recovery
when an abandoned manifest is damaged.

## 2. Run a local G client against the fs cell

Readers pin an immutable revision. Staged writes become visible together
on successful close. Receipts make retries after a lost reply idempotent.
The guest tests cover pinned views, conditional writes, recovery, capacity
and session authority. [Acceptance recipe](running.md#local-file-service) ·
[Publication layout](store.md#local-file-publications)

Disconnected writers require unique 8-byte File IDs within a filesystem.
A writable clone must acquire independent allocation state before issuing
IDs. Test disjoint allocation across partition, restore and rejoin, and
refusal on exhaustion.

## 3. Implement the local namespace

The [local service acceptance](running.md#local-file-service) covers scoped
paths, File ID lookup, snapshot listing, local move and observed recursive
delete. Local aliases and metadata edits preserve the physical entry
and check each followed reference against the session grant. Their
receipts, like those for move and delete, survive reboot. Local `refs`
returns a snapshot of the accessible files and aliases for a Blob ID.
Mount replay compares the incremental maps with a full index rebuild.
Local deep and shallow copies now preserve one physical snapshot, remap
immediate internal aliases and install grouped births with their indexes
and retry receipt. The two-session guest also transfers between local
mounts sharing init's boot domain.

Keep authoritative edits private. Publish derived indexes, edits and the
receipt in one generation. A copy uses a pinned physical source snapshot
and checks every entry in the caller's scope. It remaps internal aliases
by the full filesystem and File ID pair, retaining external references
even if the target is offline. [Operations](file_system.md#3-names-and-client-operations) ·
[Copy semantics](file_system.md#copy) · [Alias and index rules](file_system.md#4-aliases-and-backlinks)

### G resource integration

The local gradient fixture exercises the source binding and loader.
[Resource declaration](file_system.md#g-source-assets-and-resource) ·
[Current WGSL fixture](../tests/fixtures/source-resource/shaders/day.wgsl) · [G build path](source-build.md)

1. **Bind and edit (implemented).** The source cell binds
   `resource NAME "path"` under the mirror's working-tree grant. The v1
   definition records the raw SHA-256 and length. The [guest
   test](running.md#local-g-source-resources) imports two revisions of the
   gradient shader, checks its slot manifest and exports each revision
   after remount. The fixture also uses `resource` as a local and a field.
   [Mirror contract](source.md#7-the-mirror)
2. **Build and start, implemented.** The [launch protocol](file_system.md#g-source-assets-and-resource)
   binds the compiled binary and its ordered slots. The [guest test](../tests/resource-launch.py)
   exercises the SDK and in-instance compiler, direct cache hits across revisions,
   named spawn, missing grants and service recovery.
   The [shader test](../tests/resource-start.py) renders both revisions and checks
   initializer refusal, local installation and startup Memory charging.
3. **Exercise editing.** The local save protocol and the binding, hash and byte
   assertions below run in `tests/source-resource.py`. Rendering both revisions
   is part of the loader acceptance in item 2. Give two differently named files identical WGSL.
   Check that a query by byte digest finds both sets of users and a query
   by logical file finds only its users. Edit one file to produce a
   visibly different gradient. Confirm that the active program identity
   changes and both revisions still render their expected colors after
   rename, deletion and reboot. A timestamp-only change preserves byte
   identity. Run the same edit by mirror import. Implement the
   [two-publication save](file_system.md#saving-a-file-and-rebinding-its-dependents)
   through both owners' ordinary transactions. Keeping a valid shader
   save independent of a source conflict also keeps both stores private.
   Use the editor's durable intent and the close request ID to recover
   the pinned file receipt. Use that ID to recognize success in the
   source store. Exercise the following boundaries:

   | Interruption or race | Required observation |
   | --- | --- |
   | Close fails before file publication | No rebind. The previous file and source bindings survive. |
   | Close publishes B, reply is lost, editor restarts | Recover B's receipt and pending pin by request ID. Rename, replace B with C, or delete the file before retry. Each retry still binds B's verified digest and length. |
   | Anne advances the source head after file close | All selected dependents initially keep their old bytes. Preserve an unrelated edit on retry. Removing or retargeting a selected declaration leaves the whole rebind pending for reconciliation. |
   | Source commits B, its reply is lost, then C is rebound | Replaying B returns its earlier success. The head still selects C and there is no duplicate source publication. |
   | The editor abandons the pending update or loses its grant | Abandonment releases the pending pin and preserves the file save. Revoked authority prevents a retry from reading or publishing private data. Across restart and collection, retain bytes while a pending save or committed closure pins them. |

4. **Install and run offline (implemented).** Source pack v2 advertises
   reachable resource digests and lengths. Source commits the program pin
   and its asset roots after `sys.fs` verifies and retains every blob.
   The [two-instance acceptance](running.md#install-a-resource-bearing-program-offline)
   explicitly exports the shader, installs by hash, disconnects both providers
   and renders after reboot without the author's grant. It also exercises an
   interrupted retry, missing, corrupt, empty and unreachable assets and a
   payload larger than a source record. [Source pack limits](source-pack.md)

For encrypted filesystems in step 7, give a recipient the program hash
without access to a private shader. Check the relay and recipient for
absence of plaintext, keys and private file identities. Then explicitly
export the shader for sharing and repeat the offline acceptance. Remove
one pin while another program and a running cell still use the bytes.
Reclamation must respect both. Keep PNG input as PNG bytes. Sharing a
decoded atlas across cells is a separate graphics change.

## 4. Implement the offline resolver in G

The in-memory [reference projection](file_system.md#5-offline-facts-and-the-visible-namespace)
and [Garden fixtures](../src/tests/fsresolver.g) implement this step. Run the
[namespace test](running.md#tests-by-subsystem) to reproduce observed deletes,
fallback placements, conflict names, causal delivery, and backlink lookup.
Local integration is implemented. The mount records complete causal groups,
projects them through the same resolver, and publishes versioned rows, body
heads, indexes and the original grant-scoped receipt together. The
[archive contract](store.md#resolver-groups-grdnfil7) covers v7 and legacy
replay. The [disposable-disk guests](running.md#local-file-service) exercise
both branch orders, retry and interrupted publications. Step 5 uses the same
admission and publication path for peer records.

## 5. Sync two Garden instances and recover

The [two-instance acceptance](running.md#paired-filesystem-sync) passes on
two writable disks forked from a common filesystem. Each branch uses a
separate birth interval and a File ID 100 subtree grant. KVTS compares
immutable v7 record identities. The recipient stages one group, checks
its digest, author, scope, birth range and causal base, then synchronously
publishes the same record and projection used for local edits. Each direction covers one author epoch.
Both pulls share the same connection. The host pairs the test ports.
Account membership and encrypted transport of namespace edits remain in step 7.

Both pull orders and both remounts produced the expected 27 publications.
The fixtures cover observed recursive deletion, bodyless ancestor restoration,
name collisions, a parent cycle, concurrent body heads, independent type and
placement edits, and an alias made dormant by a concurrent child. They compare
physical rows, heads, conditional tokens and both indexes. A retained body
reads offline, a missing body returns `Unavailable`, and a copied external
alias retains its original pair with its target filesystem offline. Sync
preserves an editor save's namespace receipt and keeps its pin on the author.

| Power cut during receipt of the eight-entry copy | Reopened generation | After replay |
|---|---:|---:|
| Part of the record staged | 19 | 27 |
| Final bytes staged | 19 | 27 |
| Resolving names in the merged projection | 19 | 27 |
| Publication durable, final acknowledgment pending | 20 | 27 |

Generation 19 contains the recipient's partitioned edits. Generation 20 adds
all eight copy entries and their indexes. Each cut restarts only the recipient.
The surviving transport takes a fresh inventory and finishes the transfer.
The return direction also recovers a lost acknowledgment with its sender alive.
Reboot during inventory comparison also converges when the relay delivers
the previous session's queued ready and root response. Duplicate delivery
preserves the generation. An unauthorized birth, conflicting identity and missing dependency
leave the visible tree intact. Both archives retain delete and placement
history across restart and a lost acknowledgment.
[Peer protocol](kvts.md#paired-filesystem-inventory) · [Archive contract](store.md#resolver-groups-grdnfil7)

## 6. Provide the global blob service

Specify a durable provider and obtain a retention acknowledgment for the
only remotely held copy. Today's AP source relay depends on an available
publisher. It does not establish that durability contract. Implement
authenticated put, read-by-ID for any Garden, streaming verification,
upload retry, and pin accounting for local and remote obligations. Choose
and version the range format before promising random range verification.
Enforce admission and resource bounds at the service. Record what local
sync, upload completion and remote durability each guarantee.
[Sharing transport](sharing.md#the-garden-access-point) ·
[Open provider decisions](file_system.md#9-decisions-before-freezing-formats)

**Accept** an authenticated uploader and an independent signed-out
reader that knows the hash. Reject an unauthenticated put. Interrupt and
resume a large transfer. Equal verified puts are idempotent. Corrupted
content cannot be served. After an acknowledged retained upload, shut
down the original publisher and fetch from a fresh Garden. Crash with
one outstanding local upload and recover without evicting the only copy.

The local provider and dedicated G fixture implement this acceptance case.
[Run the two-store acceptance](../ap/README.md#run-the-retained-blob-provider) ·
[Wire format and retention contract](../ap/protocol.md#retained-blobs-over-garden-blob1)

## 7. Share an encrypted filesystem between accounts

Use the existing account admission work to establish principals. Specify
the membership and epoch protocol, reader and writer grants, device
enrollment/recovery and authenticated encryption before enabling encrypted
sharing on personal data. Define which authorized edits from an earlier
epoch can be admitted after revocation and how a person recovers refused
offline work. Transport encryption alone leaves a relay able to read the
contents. Exercise E2EE through a relay holding only ciphertext. Apply
the same namespace resolver inside the authorized endpoints.
[Account custody](../ap/guest.md#account-custody-and-vault-direction) ·
[Filesystem authority](file_system.md#1-identities-sharing-and-authority)

**Accept** Anne and another account sharing one filesystem, plus a third
account with a Blob ID and no membership. Members can sync, open content
and perform scoped reverse lookup. The third can get ciphertext but cannot
read names, keys, backlinks or plaintext. A read-only member's attempted
write is rejected on receipt. Test member removal with an offline writer,
key rotation, cross-domain subtree copy and reopening retained files offline.
Include repeated references to one source blob. Verify that the copies
reuse the resealed descriptor in the destination and preserve content times.
Fail a reseal midway and verify that the old destination remains visible.
Copy a tree from Personal into Team with one internal alias and one link
to a private file outside the tree. Give a recipient only Team access.
The internal alias opens the copied target. The external alias retains the
Personal pair and denies traversal. Inspect a fresh recipient's transfer
and cache for absence of the external target's descriptor, payload and
key; copying must issue zero requests for that target. Grant read access
to the external file and open the same alias without editing it. A write
through it still requires write access. Repeat with the target deleted.
Complete the child-edit and direct-parent-edit delete scenarios end to end.

Before persistent deployment, record encodings, limits, version checks
and compatibility in the [stored-data contract](store.md). Record open
cryptographic and format choices in the [filesystem specification](file_system.md#9-decisions-before-freezing-formats).
