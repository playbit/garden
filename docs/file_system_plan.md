# Implementing the Garden file system

Build `fs` as a G system cell (`sys.fs`) with a G client library
(`std.fs`). The first usable result is a G program that creates a file,
publishes a replacement on close, reads both revisions through pinned views
and reopens the new one after a reboot. The shared-filesystem acceptance
case adds two offline writers and observed recursive deletion. Steps 1 and 2 implement local sealing, verified reads and publication under a root capability. Later steps add the shared namespace and account protocol.
[Filesystem specification](file_system.md) · [Existing storage](store.md) ·
[Project milestones 10 and 13](project.md#6-milestones-after-m0)

## Boundaries and sequence

`src/sys/fs.g` is the service entry point. Put implementation definitions
under `src/sys/fs/` as they acquire callers. `src/std/fs.g` supplies the
logical API and protocol types; client programs hold granted endpoints.
`sys.fs` owns both the file namespace and immutable blob access in the
guest. Source owns G dependencies. Init owns executable and asset setup at
start. The first consumer that needs blob access independent of names is
the G `resource` declaration.
Use init's existing service pattern to give the cell one private storage
grant and to connect clients to it. Introduce the `fs` boot role when the
first G client uses it. A root that omits the role can still boot.
[G primer](lang-primer.md) · [Session service in G](../src/sys/clipboard.g) ·
[Boot slots](store.md#the-boot-space)

Start by checking which storage, hashing, commit, snapshot, read-only
memory transfer and channel operations G can already express. Some existing
KV operations are C library interfaces. Expose a missing primitive at the
G/runtime boundary with its first caller. Keep the namespace, filesystem
protocol, resolver and replication policy in the G cell. Represent an open
file by a service-issued capability scoped to a private endpoint. A numeric
handle on a shared channel alone would let a client guess another client's
authority. Use the supervisor's current primitives wherever they suffice.
[Space ABI](../cell/sys.h) · [Cell KV embedding](../cell/kv.c) ·
[G handles](lang.md#handles)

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

### Assigning work to fresh agents

Start two worktrees at the same reviewed base. Give one agent the local
blob work in step 1 and the other the reference resolver in step 4. The
first can prove a sealed body survives reboot. The second can prove Anne's
delete and move cases using a G test that feeds the resolver facts directly.
Neither needs a network, an editor or the other's storage representation.
Agree on the logical File ID, edit identity and grouped-edit examples in
the spec. Settle their byte encodings with the first persistence caller.

| Next assignment (one owner per row) | Start when | Handoff to the next agent |
| --- | --- | --- |
| Local file service and G client (step 2) | Local seal, pin and read work | A G client can publish by close, recover the result of a lost reply and reopen the file after reboot. This owner integrates init, boot grants and the shared file protocol. |
| Local namespace (step 3) | Scoped lookup, listing, move and observed delete work | Land aliases and indexes with a rebuild check. A separate copy change can now exercise atomic deep and shallow copies and alias remapping. |
| Source bindings and editor retry | Scoped file lookup and immutable pinning work | Land a reachable shader binding and a canonical digest/length fixture. Follow with conditional bulk rebind and the interrupted-save cases below. Own the source representation and working-tree publication. |
| Asset slots and launch | The source owner supplies a checked shader and slot manifest fixture | Implement read-only startup slots and run the fixture through the SDK and in-instance paths. This can overlap editor retry. Coordinate init changes with the local service owner. |
| Offline namespace integration and peer sync (steps 4–5) | Local grouped edits and the tested resolver both exist | Feed real local publications through the same resolver, then ship two-instance delivery, replay and crash recovery. Compare the complete visible trees and indexes after a partition. |
| Global blob provider (step 6) | Step 1 fixes the descriptor and verification fixtures | Test signed-in put and fetch from a fresh Garden after the publisher stops. This can overlap namespace, source and sync work. Join the loader work for add-by-hash and offline launch. |
| Membership and E2EE (step 7) | The epoch/admission policy has been settled, and sync and provider paths work | Reuse the resolver and transfer path. Pass revocation, ciphertext-only relay, cross-domain copy and private-asset sharing cases. |

Give each fresh agent the merged base commit, its row and numbered step,
the spec sections it implements, and the command or fixture that proves
the handoff. Keep a worktree per assignment and a buildable PR per
acceptance case. One owner edits each shared wire format, boot path or
persistent layout at a time. Downstream agents can prepare cases against a
reviewed fixture while that owner lands the first runnable caller. The
shortest path to trying a local shader edit is steps 1 and 2, scoped
lookup, then the source and loader work. Peer sync and hosting can ship
on their own schedules.

## 1. Seal, retain and read one local blob

Build the blob facilities needed by the first file client. Stage private
bytes in owned spaces, seal the payload and a versioned descriptor, verify
their hashes and retain them across restart. Use the existing space commit
and SHA-256 facilities. Stream through a bounded buffer. Include the format
version, length, creation and modification times and authenticated payload
reference in the descriptor. Record canonical bytes and hash fixtures
before another implementation depends on them. A local provider gives the
same immutable-ID semantics that a remote provider will use.
[Blob questions](blobs.md) · [Atomic write on spaces](store.md#writing) ·
[Hash implementation](../lib/sha256.c)

**Accept** a sealed empty payload, a body larger than one KV value, two
distinct times over identical bytes and repeated sealing of identical
canonical bytes. Read back by ID after a reboot. Truncation, corruption,
an overflowing offset and storage exhaustion each fail explicitly. Cut
power before and after seal. A later file publication must only be able
to refer to a verified, retained body. Measure the bytes read and written
for one small file and one multi-block file.

The first local stage holds one dirty record, with a maximum payload of
536,870,848 bytes. Longer writes return `Full` before creating a stage.
To support multi-GiB media, checkpoint bounded owned extents as data arrives,
publish a single verified manifest at close, and reclaim interrupted stages
after reboot. Exercise a 3 GiB and a 20 GiB body with range reads across
extent boundaries. The v1 descriptor already encodes their lengths.

The local handoff is `sys.fs.blobs.begin`, `append`, `seal`, `pin` and
`read`. The test procedure is in [Running Garden](running.md#tests-by-subsystem).
Providers and source consumers can verify their implementations with the
[canonical bytes and digest fixtures](../tests/blob-v1.json).

## 2. Run a local G client against the fs cell

Implemented by [sys.fs](../src/sys/fs.g) and [std.fs](../src/std/fs.g). See the [guest acceptance recipe](running.md#local-file-service) and [publication layout](store.md#local-file-publications).

Give a test program one root file capability. Expose immutable blob
pinning and read-only mapping through the same `sys.fs` cell so a loader
can request a specific authorized payload without a root file capability.
Implement open, read, staged
offset writes, info, conditional close, discard and immutable map. Add the
first stored file birth, revision binding and scoped session table. Publish
each birth with a filesystem-local 8-byte File ID. Make its uniqueness
survive offline creation, restart and restore. A cloned writable replica
needs independent allocation state before issuing IDs. Test two replicas
allocating disconnected and rejoining, and refusal on exhaustion. Publish
the binding and local retention together, or seal the bytes first and
atomically install their reference. A private staging journal or immutable
staging pages with one small committed root change can keep publication
bounded. Recovery has to distinguish committed references from abandoned
staging. Keep operation identities for mutation retries across a lost reply.

**Accept** the following in the Garden image:

- A reader pins `old`. A writer stages `new` in two writes. A second
  reader opened between writes sees `old`. After close a new reader sees
  `new`, while the pinned reader and mapping still see `old`.
- `SYNC` survives reboot. A discarded write, a client exit before close
  and a service restart leave a consistent generation. Invalid close flags
  leave the handle usable. Capacity failure during close leaves the
  original binding whole. Replay a close after a lost reply.
- Exercise create-or-replace, the exclusive-create race, zero-length files,
  writes with gaps and two conditional appends against one base. A stale
  writer cannot publish into a replacement File ID or through a retargeted
  alias once aliases exist. A client presenting another session's token is
  refused. Reuse a session slot and replay its expired token.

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

Keep the authoritative edits in private filesystem storage. Give the
general tree replicator no plaintext filesystem records to export.
Add subtree copy, `EDIT_INFO`, aliases, direct
backlinks and inverse alias lookup keyed by the full `(fs_id, file_id)`.
Expose the immediate reference when listing a named entry and the resolved
reference on successful `info`. Keep derived keys local and publish
them in the same visible generation as the edits. Write a rebuild that
derives the complete indexes from source records and compares them with
the incrementally maintained ones.
[Filesystem API and publication](file_system.md#3-names-and-client-operations) · [Copy semantics](file_system.md#copy) ·
[Alias and index rules](file_system.md#4-aliases-and-backlinks)

**Accept** files with both a blob and children. Replace the blob, rename
the parent, and verify descendant IDs, handles, snapshots and names.
Exercise multi-component create/discard, 255/256-byte names, 4096/4097-byte
paths, invalid UTF-8, NUL, empty components, dot components and distinct
Unicode spellings. Check default and exclusive destination replacement
and cross-filesystem move. Follow a writable alias, move its target,
clear it, clear a dangling alias and reject loops
and scope escapes. Delete an alias to a file with children and verify the
target survives. Compare backlink results under two different subtree
grants before and after a rename, replacement and detach.

Stage a copy with a bounded walk of one pinned source generation. Build
the physical copy set and allocate the new IDs once per request. Retain
the full source-to-destination reference map, then write parent bindings
and look up each immediate alias target in that map. Preserve unmapped
references verbatim. Copying or receiving an alias must work with its
target filesystem offline.
Install the complete edit group and its indexes with one publication.
Use a three-level tree whose parent has contents, two files share a blob,
and another file has no blob. Exercise all four copy modes:

- Compare IDs, names, parent bindings, types and backlinks. A default copy
  gives every entry a new ID and reuses the source blobs. `COPY_SHALLOW`
  creates only the top entry. Replace one copied file's contents and
  verify the original still reads its old blob.
- Change a source child during staging. The copy must match one snapshot.
  Copy below the source into a fresh name and verify the bounded result.
  A physical descendant outside the copy grant fails the whole deep copy.
  An unreadable target outside the copy set leaves a valid copied alias.
- Copy a target and a chain of aliases to it in different traversal orders.
  Each immediate internal link must use the new pair, including a forward
  reference. Shallow-copy just the alias and retain its original target.
  Clear a copied alias and check its own saved body and type. Copy a
  dangling alias and a cycle, then verify lookup errors on traversal.
- Give two filesystems the same numeric File ID for different files.
  Copy an alias between them and verify that a matching integer alone
  triggers neither remapping nor cycle detection. Check that backlinks
  expose the alias only to callers authorized along the chain.
- Race an exclusive copy with a destination create. Exercise replacement
  of a leaf and refusal to replace a populated destination. Interrupt
  staging, exhaust capacity and replay a completed request after a lost
  reply. Check both the destination binding and the reverse index for
  partial or duplicate births.

### G resource integration

Start with `tests.gpugradient` after local namespace lookup and immutable
mapping work. The local shader can run before global blob hosting.
[Resource declaration](file_system.md#g-source-assets-and-resource) ·
[Current WGSL fixture](../src/tests/gpugradient.g) · [G build path](source-build.md)

1. **Bind and edit (implemented).** The source cell binds
   `resource NAME "path"` under the mirror's working-tree grant. The v1
   definition records the raw SHA-256 and length. The [guest
   test](running.md#local-g-source-resources) imports two revisions of the
   gradient shader, checks its slot manifest and exports each revision
   after remount. The fixture also uses `resource` as a local and a field.
   [Mirror contract](source.md#7-the-mirror)
2. **Build and start.** Emit a bounded, deterministic slot layout for
   reachable assets. Specify how the verified program binding covers slot
   order, digest and length on SDK and in-instance builds, binary cache
   hits, direct start and named spawn. On a build or cache miss never
   substitute a newer file. At launch resolve every required payload to
   read-only bytes through `sys.fs` before any G initializer can read a
   slot. Reject a mismatched manifest or missing grant. Exercise cold
   boot and service recovery with a bootstrap closure that can start
   without `fs` serving its own resources.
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

4. **Install and run offline.** Extend the source-sharing inventory with
   reachable asset references and let `fs` transfer their bytes. Verify
   the hash and length before marking the install complete. From a fresh
   recipient, add by source hash, disconnect, reboot and render the
   sender's exact shader with no author filesystem grant. Interrupt
   download and retry. Exercise missing, corrupt, empty and unreachable
   assets and a raw asset larger than the source record limit. Unreachable
   declarations should require no slots or transfers. Verify that neither
   emitted C nor the executable grew by the size of the test payload.
   [Source pack limits](source-pack.md) · [Sharing acceptance](sharing_plan.md)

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
both branch orders, retry and interrupted publications. Peer transport and
authenticated admission from another instance begin in step 5.

## 5. Sync two Garden instances and recover

Use the existing peer channel and tree-difference facilities to find
missing immutable edits. Receive into staging. Validate the causal
dependencies, group completeness, authorization and canonical IDs before
publishing a namespace generation. Start on an explicitly paired test
link with test grants. The account-sharing step supplies production
membership. Separate upload/fetch queues from namespace edits. A recipient
may have a valid reference before its payload is present. Opening that body
must fetch the verified bytes or return `Unavailable`.
[Tree diff](kvt.md#4-diff-and-merge) · [Peer sessions](kvts.md) ·
[Source transfer precedent](source-pack.md)

**Accept** two isolated stores, a partition, reconnection in both orders
and a reboot of both instances. Replay the [observed deletion](../src/tests/fsresolver/deletion.g),
[name collision and parent cycle](../src/tests/fsresolver/placement.g),
[alias and backlink](../src/tests/fsresolver/aliases.g), and
[mixed concurrent edit](../src/tests/fsresolver/histories.g) fixtures. Compare the
complete visible namespaces, including indexes. Interrupt receipt midway
through a subtree copy or recursive delete, after the group's final record,
during projection, and after durable publication but before acknowledgment.
On restart, expose the old or new generation in full. Replay must be
harmless. Verify offline
reads of retained payloads and explicit unavailability on a cache miss.
Keep tombstones, edge history and unacknowledged edits until a checkpoint
scheme demonstrates equivalence under delayed and returning replicas.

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

## Shipping each step

Keep each step buildable with a runnable caller and a subsystem recipe.
Before the first persistent deployment, add the actual encodings, limits,
version checks and compatibility behavior to the stored-data contract.
Record format and crypto choices still open in the specification alongside
the change that settles them. Build with warnings as errors, run the
applicable host models and G programs, and boot `tests/hello` in the image.
For a change to mappings, the ring or scheduling, measure hello before and
after using the repository procedure. Flag ABI or authority changes for
human review. Retire completed plan steps after moving current protocol
and operational facts into their permanent documents.
[Run guide](running.md) · [Measurement procedure](measurements/README.md) ·
[Stored-data contract](store.md)
