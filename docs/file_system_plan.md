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

## Waiting for a file to change

A reader can [wait for a revision to change](file_system.md#waiting-for-a-change).
[Home's clock](home.md#the-clock-document) and the
[text editor](running.md#editing-a-supplied-text-file) do. Keep parsing
and the last usable value with them.

In [std.fs](../src/std/fs.g), `wait` calls `call`, which sends one
request and receives the reply. Path operations use `exchange` for a
possible prefix. [Home](home.md#homes-documents) uses `follow` to send
the wait and receive its reply later in a select. The session stays
dedicated to that wait. The [earlier four-slot count](measurements/borrowed-arguments.md#one-pathless-wait)
included an unused prefix. Today only executed paths take stacks.

Use these calls to separate [argument forwarding](lang_plan.md#passing-and-returning-values)
from packing. Delete the second request path, the body of `call`. The
[image build](running.md#g-programs) no longer passes Home through C, whose
emitter refused it. The branch
[`claude/std-fs-plain-request-path`](https://github.com/playbit/garden/tree/claude/std-fs-plain-request-path)
does it with `exchange s q ""`. It [passes the filesystem tests and Home's
settings in native G](measurements/fs-request-path.md) and shrinks Home.
Keep `follow` for the separate receive in a select. Keep `send`. It can take
back the second part of a long path, and [posting saves little](measurements/fs-request-path.md#submitting-a-request-without-waiting).
Check
[the session's promises](running.md#local-file-service) and
[all ten sessions](running.md#waiting-for-a-file-to-change) after a change.

Keep packing as the authority for message layout and size. Consider
constructing a fresh send directly there only if copying remains costly.
Check replaced slices, padding, exact length, moved handles, refusal
and losing select cases. Keep the existing wire format and separate
cell address spaces.

### Sessions and data stacks

Nothing in the service is arranged to save data stacks any more. With ten
sessions and a linked peer a project [holds 53 of 64](measurements/fs-missing-contents.md).

Ten [sessions](../src/sys/fs.g) use 78 of 152 channel records, so data stacks
bound them first. Raise the number when a workload needs it.

Rows and heads kept for a branch view and for an archive being staged are
globals, so the service holds a stack for each from the start. Keep rows,
facts and edits borrowed in the resolver, which also saves copies. One Blob
stream needs its requests in order anyway.

Use the linked ten-session run to check [native record growth](cells_plan.md#capacity-inside-one-cell).
Count live Channels, machine stack bytes and owned data stacks separately.
Keep the session count fixed for that comparison.

**Workloads.** Each boots from a fresh disk and ends by itself.
Run them unchanged before and after each change.

| Command | What it demands |
|---|---|
| `python3 -B tests/fs-wait.py` | All ten sessions in use, abandoned waits, and [every receiver's message in one turn](../src/tests/fs_records.g). Add `--measure` for close and wake times. |
| `python3 -B tests/fs-replicas.py` | The deepest calls: a received save is projected for several branches while its files arrive. Guests are cut, and records come reversed and twice. |
| `python3 tests/fs-local.py` | [Projects at their limits](../tests/fixtures/fs-store/fs_full_project.g), and disks that fill. |
| `python3 -B tests/fs-replica-timing.py` | A small edit until the other Garden has read it, for before and after. |

## Versioned directories

**M12–13 target.** A [project](source_plan.md#versioned-project-directories)
uses ordinary files. Keep G out of the storage model. The directory is
a CRDT. Independent offline edits converge after duplicate, reordered
or relayed delivery. Preserve the [resolver](file_system.md#5-offline-facts-and-the-visible-namespace)
and [stored-data contract](store.md). The encoding remains open.

### What a revision selects

A FileRef identifies an editable file. A revision selects a consistent
state. A content hash identifies bytes. A subtree view pins the selected
descendants together. A directory entry's own change token alone cannot
identify that view. Test a changed grandchild under an unchanged parent.
Identify a revision by its immutable edit groups and their ancestry.
Name only the tips, in canonical order, since each includes its parents.
Equal file bytes alone cannot establish ancestry. Exclude delivery
order, local slots and handle tokens from the identity. Two replicas
can receive groups in opposite orders and reopen the same revision.

For [source preparation](source-build.md#load-namespaces-on-demand),
test lookup of a child, absence of a child and reading a file against
the same retained view while another writer saves. A reader with a
subtree grant should need neither a full export nor access to its
parent. G name resolution belongs to the caller.
A [prototype](https://github.com/playbit/garden/blob/eefafc1e69e55511a654fc332cee01efc22236a7/tests/fixtures/pinned/pinned_reads.g) did this
with the operations that exist, on projects of up to 15,507 files
([measurements](measurements/pinned-namespace-reads.md)). It found two gaps.
Opening a name that branches contest answers `Ok`, and only the folder's
listing shows the [other file](file_system.md#sibling-name-collisions).
All open views share one table of 16,384 entries, so a project above about
8,000 cannot show Main and another revision at once.

| Operation | Result |
|---|---|
| Alias | Another name following the same live target |
| [Duplicate](file_system.md#copy) | Independent files with fresh identities |
| Checkpoint | Retained read-only revision, optionally named |
| Branch | Independent edits sharing contents and ancestry |
| Share | Access under an explicit grant or membership |

### Branches in one history

**Membership selects the audience. A branch selects the work.** A
branch is a named, mutable reference to an immutable revision. Keep
the named entries outside the trees they select. Each has a stable ID
and [directly retains its selection](measurements/branch-retention.md).
Reuse listing, rename, grants, conditional writes, receipts and waits.
This avoids a selector file whose contents the collector must interpret.

Fork any retained revision, including one on another branch, by adding
one entry without copying files. A save advances only the selected
branch. A checkpoint retains an exact read-only revision. Select the
[view in the session](sessions_plan.md#identity-and-state). Keep
inherited FileRefs and allocate distinct new file and event identities
across branches and writers.

Derive each edit from the selected parents. Receiving Ben's work never
adds it to Anna's next save. Use the same projection to reconstruct the
author's input, open a reader and supply a [merge base](source_plan.md#branches-and-checkpoints).
[Projects work this way now](file_system.md#branches-of-a-project). Keep
[stored local branches](store.md#local-project-branches-grdnbrn1) readable.
Their prefix digest depends on one archive's order.

#### Publishing and retaining a selection

```mermaid
flowchart LR
  B["Forecast at A3"] -->|"Save against A3"| V["Verify authority, heads and dependencies"]
  P["Prepared A4 with parent A3"] --> V
  V -->|"Still at A3"| C["Commit Forecast → A4 once"]
  V -->|"Heads changed"| D["Keep the draft"]
  C -->|"Retry by request ID"| R["Original result"]
  C -->|"Trace A4 and its parents"| G["Keep reachable history"]
```

1. Prepare immutable changes. Verify the grant, branch ID, reviewed
   heads and complete dependencies. A rename alone leaves an authorized
   save by ID valid. A closed or replaced branch cannot receive it.
2. Commit one assignment naming the request, the assignments it
   supersedes and the selected revision. This is both the retry receipt
   and the collector's root. Exclude collection from verification through
   commit or hold a temporary pin. Expose all changed files, ancestry
   and selection together. After a lost reply return the original
   outcome without advancing again.
3. [Replicate assignments](kvts.md#8-scope-of-synchronization). Only
   supersede the assignments observed by the writer. Keep the evidence.
   Show a revision once if two writers independently select it. Omit
   tips already included in another selected descendant from the display.
   Concurrent, incomparable tips remain available for comparison and
   resolution. A known target change stops a stale merge. An unseen
   concurrent change arriving later survives it.
4. Close retires the ID permanently. A racing offline save remains
   recoverable under that ID. Reusing the name requires a new ID.
   Trace ancestry from all live and recovery heads, checkpoints, active
   readers, unfinished reviews and installed pins before reclaiming
   anything. A copied digest neither retains a revision nor grants access.
   Reclaiming unreachable groups leaves [compaction of reachable
   history](#cost-and-convergence) as a separate problem.

Qualify on actual Garden storage. Alternate one author's saves between
two branches, race rename and close with saves, repeat a fast-forward
on two replicas and interrupt publication on either side of commit.
Reopen cold, collect and retry with a reader still using the old base.
Check bounded failure without a partial advance. Measure fork, first
edit, reopening, retained pages and bytes written per edit separately.

### Sharing one directory

Give Weather its own filesystem when it needs independent membership.
Keep ordinary descendants together. Link its root into Personal beside
Clock. Use [ordinary grants](spaces.md#one-tree-to-browse) to open it.
For a directory already in Personal, offer an explicit
[shared copy](sharing_plan.md#share-an-editable-directory).
Avoid migration, forwarding old IDs and per-recipient history filters.

Reproduce the [empty Weather replica](measurements/versioned-projects.md#empty-weather-replica)
through real enrollment. Change Clock, then Weather. The recipient must
admit Weather without Clock's names, bytes, writer sequence or ancestry.
Never omit required parents. Test reconnect, rename, revocation, missing
parents and a returning writer whose base predates compaction. Keep the
existing scoped writer checks. Measure many inactive collections with
only a few open before choosing how many owners to keep resident.

### Small changes to ordinary files

[Measured costs of whole files, packed spans and byte ranges](measurements/file-edits.md)

Compare whole replacement, definition spans and general byte-range
replacement on identical inputs. Try a group of nonoverlapping ranges
with offsets relative to one observed body per file. Check bounds,
result sizes, grants and all required base revisions before publication.
Publish the resulting file versions and placements together. Retry a
lost reply by request identity. A stale range must never be replayed
against a newer body. Keep whole-file replacement for ordinary editors.

Use ranges to share unchanged bytes. Concurrent replacements still
produce file versions. A language-aware editor can merge those versions.
Test the same operation on prose, Clock, SVG and G. Prefer generic ranges
if costs are comparable. Neither a span ordinal nor a byte offset is a
lasting identity.

### Editing and resolving

Think of a path as a lookup key and a file body as a value. Internally
keep placement separate from contents. Edit the stable File ID. If one
person renames a file while another edits it, the new contents should
appear at the new name. Delete and recreate must never retarget an edit.
Keep both identities on a sibling name collision. Apply the existing
cycle and observed deletion rules.

1. Publish a complete group of changes atomically. Pin one consistent
   subtree revision for a reader, including all selected descendants.
   Preserve it through later edits, restart and collection while retained.
   Test sharing unchanged records on branch and updating just changed
   entries and their indexes. A local page address cannot identify a
   portable revision.
2. Merge authorized facts independently of message order. A change
   observed by a later write can be superseded. For concurrent writes,
   default to the deterministic last-writer-wins view per field and
   retain the competing body heads. Preserve that evidence through
   sync and compaction. An LWW write to a single directory root or
   path would lose independent changes.
3. Let an editor inspect the alternatives for one entry with
   [`std.fs.head`](../src/std/fs.g), choose a version or supply merged
   bytes. Record the resolution as a new edit observing
   the reviewed heads. Recheck the base at publication. A third unseen
   edit must survive. Peers can converge without running editor code or
   waiting for human input.
4. Keep [Source merge](source.md#5-history-sync-and-merge) for G. Test
   two different definitions edited in one namespace, competing edits
   to the same definition and a changed name binding. Preserve clean
   edits and expose unresolved conflicts before publishing a merged
   program. Retain enough common ancestry to do this. File visibility
   alone does not resolve a source conflict.

#### What must stay together

Storage, publication and resolution can have different units. Anna
writes A and B together. Ben concurrently writes B and C. Even with
atomic delivery, [per-entry resolution](kvt.md#4-diff-and-merge) can
keep Anna's A and Ben's B and C. Choose the representation accordingly.

| What people expect | How to resolve it |
|---|---|
| Keep both a move and a color change | Store independently editable properties separately. Where either color is acceptable, order competing fills deterministically. |
| Use one complete calibration | Select one immutable body or [directory revision](#publishing-and-retaining-a-selection). Keep competing selections available. Never assemble a calibration from parts of both. |
| Reconcile a rename and an edit to a caller | The editor reads the base and both revisions, proposes a candidate and asks about unresolved decisions. Publish against the reviewed heads. |

[Each case is tested](running.md#paired-filesystem-sync) in both delivery
orders. Sync must work with the application absent. Run domain logic in the editor, without registering
merge callbacks in the filesystem. Even disjoint edits can violate a
[rule of the application](home.md#trying-g-constants-in-home). Validate
the combined value before use. A failed preview leaves the work intact.

For review, use existing group identities and members to show what
was saved together. [They survive a restart and
collection](file_system.md#branches-of-a-project). Compaction must
keep them before we promise grouped undo. One
refactoring can span many autosaves. Use a branch or checkpoint to
mark that boundary. Avoid a second changeset log.

### Cost and convergence

Compare today's Source and paired filesystem with compact small bodies
and shared pieces. Count physical pages as well as logical records.
Preserve exact order and comments. Keep large assets out of small edits.

Exercise histories well beyond today's [1,024 groups](../src/sys/fs.g).
Measure incremental publication, cold reopen and a late competing edit
as history grows. [Faster context decoding](measurements/fs-group-context.md)
alone leaves the capacity and retention questions open. Bound replay
and working memory with checkpoints. Before pruning, prove recovery of
current state, retained revisions, unresolved alternatives, merge bases,
receipts and causal evidence needed by returning offline replicas.
Keep published and installed pins independent. Silence from a peer
cannot authorize reclamation.

- Use 32, 64 and 96 byte values at increasing counts, then a real G
  tree with artwork. Include repeated writes to one key and sparse
  changes to different keys. Report total bytes per live entry,
  history and index bytes, bytes written and sent per edit, peak memory,
  branch and cold reopen costs. Include IDs, clocks, causal metadata,
  retained conflicts and tombstones. Report any capacity failures.
- Test [connected edits and recovery](kvts.md#8-scope-of-synchronization).
  Aim for **under 1 ms** from a small local edit to its merged value
  being readable on a connected peer. This is a target inspired by
  Archipelago, not a Garden measurement. Report p50, p95 and p99,
  sample count, link RTT, machine load, clock uncertainty and durability
  on both ends. Separate submit, local commit, peer visibility and
  durable receipt. Report an acknowledged round trip as such when
  cross-machine clocks cannot distinguish the interval.
- Partition three replicas. Race edits, rename, deletion and a manual
  resolution. Interrupt a multi-file publication and replay in different
  orders. After repair compare directory contents, unresolved heads and
  selected program hashes. Keep a missing asset explicitly unavailable.
  No torn revisions or dependence on an always-online coordinator.

## Immutable executable storage

[Cold boot, lifetime and storage comparison](measurements/immutable-executables.md)
· [Disposable replay](../tools/immutable-study/README.md)

Keep [private binary Spaces](store.md#the-binary-cache) and file bodies
under their own collectors and preserve both durable layouts. The
filesystem can start from a private record before any service runs.
Its 64-byte descriptor shifts the payload off the executable page
boundary. Sharing record implementation where useful does not require
aliasing a body between owners or converting installations.

Share verified immutable image bytes across [live starts](system.md#executable-lifetime).
Keep each selection's child bindings and private asset grants separate.
[Transfer](sharing_plan.md#two-installation-experiment) can use ordinary
blobs. Possession alone cannot authorize a start. Preserve filesystem
recovery without a running file or network service.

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
