# Spaces and persistent names

Proposal for [milestone 13](project.md#6-milestones-after-m0).

**You have one Garden.** You can grow it across as many machines as you
like. Playbit can take care of it for you.

**Garden instances can communicate directly.** Two people who have
never met can run programs together on a local network without accounts,
a subscription, a shared Space or an internet connection.

Home shows the Spaces you can use together. On one laptop you might open
a personal editor, edit a Playbit document and play music from a family
collection. Grant the editor the document's subtree. It can see the
document and its children while its siblings stay private.

## Direct communication

Any two willing instances within reach of each other can establish a
Channel between their programs. Discovery supplies a candidate route.
The people verify the pairing and choose what to share. They can grant
one conversation without saving a contact, enrolling a device or giving
either program access to the other person's files.

Prefer a verified direct path. The Garden access point (AP) can help
with account authentication, remote rendezvous and relay when needed.
Local discovery, pairing and delivery must all work with the AP absent.
Programs use the same Channel either way. Preserve the
[link cell's](concurrency.md#across-two-instances) delivery and lease
state when changing routes to the same peer. A new boot cannot inherit
a live conversation.

### Acceptance test for two strangers

1. Before first boot, isolate a LAN from the internet and run no Garden
   AP or relay on it. Alice and Bob each start a fresh Garden on a
   different host. They have no accounts, prior pairing or shared secret.
   Each installation includes its own copy of the test programs.
2. Alice starts Ping and Bob starts Pong. They opt into nearby discovery,
   find one another and compare the symbols on their screens in person.
   Both approve just this session.
3. Ping sends records 1, 2 and 3. Pong echoes each on the return Channel.
   Check both programs' receive logs for exactly 1, 2 and 3 in order.
   Verify the traffic goes directly between the two hosts. While the
   session is open, check that neither device has joined the other's
   Space or gained access to its private index.
4. End the session and repeat from fresh state with Bob declining.
   Neither program may receive a peer endpoint or any data from the
   other program.

```mermaid
flowchart LR
    A["Alice · Ping"] -->|1, 2, 3 over LAN| B["Bob · Pong"]
    B -->|1, 2, 3 echoed| A
```

## What a FileRef names

Use [`FileRef`](../src/std/fs.g) wherever someone wants to save a name
for a persistent resource. The pair of filesystem ID and File ID names
one **file**. Sometimes the file is the resource. Sometimes it describes
how to find and verify the resource. Several files can describe the same
thing. Comparing their FileRefs tells you whether they are the same
entry, nothing more.

For example, I save Alice's contact as file 42 in my personal filesystem
A. Bob saves her as file 7 in B. We can verify the same personal Space
identity even though `(A, 42)` and `(B, 7)` differ. Alice can replace her
laptop without either of us changing our files. I can send Bob her public
introduction without giving him a handle into A.

| In Home | What the file holds | What happens when I use it |
| --- | --- | --- |
| `Contacts/Alice` | My label and Alice's verified personal Space identity | Check that the peer can act for that Space before offering a document. Alice can keep her entire filesystem private. |
| `Machines/Studio` | The enrolled device identity and my preferred name | Find a current boot, authenticate it against the enrollment and ask for live cells within my grant. Show offline if it cannot be reached. |
| `Programs/Sketch` | An exact function source hash, or later a selection that follows a Source ref | Resolve once to a hash. Fetch, verify and build that revision. A later update cannot change the hash already selected for a start. |
| `Services/Build` | The provider identity, service name within that provider and expected protocol | Find a live provider, verify it and request a Channel for a permitted operation. |
| `Spaces/Playbit` | An alias to the Playbit filesystem's root, when I have access | Follow it under my own grant. I can call it Work without renaming anything for my colleagues. |

The paths above are examples. Home can recognize a file by its kind and
validate its contents wherever I put it. A file can have both a body and
children. There is no reserved directory layout. An exact source hash
still works without a file.

### Follow one build

I save Playbit's build service on my laptop. A second instance syncs the
file. Someone moves the service to another machine while both are asleep.

```mermaid
flowchart LR
    H["Home · Build"] -->|FileRef| F["Service record"]
    F -->|Expected provider and protocol| C["Connect"]
    G["My grant"] -->|Permission to submit| C
    C -->|Fresh Channel| B["Build service"]
```

On wake, the second instance opens the saved file through a scoped
filesystem session. A local announcement or the AP supplies a candidate
route. The caller verifies that the endpoint speaks for Playbit's build
service. The service checks the caller's right to submit. The caller
sends the selected source hash and a grant limited to the job's inputs.
A worker receives no general access to the laptop. Data a hosted worker
can read is also within the host's trust boundary.

The same FileRef works after a provider restart. A boot ID, network
address, live cell, Channel endpoint or pending request has its own
lifetime. Reopening a service after losing a reply must never silently
submit a second job. A service needs its own receipt to support retries.

## What survives an edit

These rules build on the [filesystem design](file_system.md#1-identities-sharing-and-authority).
Following an alias across mounts still needs implementation.

- A rename or move within a filesystem preserves the FileRef. Deleting
  the file and creating another at the same path cannot repair a saved
  reference. Never fall back to the path.
- A copy has a fresh FileRef. Copying Alice's contact card copies a claim
  about Alice. Only verification establishes trust. Removing a card leaves
  Alice's Space alone.
- An [alias](file_system.md#4-aliases-and-backlinks) has its own FileRef.
  Save the alias to follow its binding, or the target to follow that file.
  Every hop requires access. A reference alone supplies neither a route
  nor a grant. Preserve the filesystem's rules for concealing existence.
- File contents and alias bindings can change. Read one pinned revision
  for a decision. Bind approval to the verified principal, resource and
  operation. If a shared editor replaces Build with a different provider,
  stop before sending work. A trusted binding must survive outside the
  editable record. Resolve competing identity changes explicitly.
- Listing, copying and syncing descriptions never run code, dial the
  described service or issue a grant. A cached record can remain readable
  while the target is offline. An unsupported kind has no executable meaning.

## A Space is a filesystem that can act as a principal

This is a proposed use of a filesystem. Bedrock's existing
[`Space` handles](project.md#5-direction-volatile-and-persistent-halves-of-the-address-space) keep their storage
meaning. No new kernel object or universal open operation is needed.

A personal Space represents me. A shared Space represents a group.
Use the logical filesystem ID for continuity and authenticate its founding
record and subsequent policy. An authorized device proves it may act for
that identity. The first machine can be replaced. A Playbit account can
attest to the identity and provide services to it. Neither a public
profile nor access to the private root is required to verify a contact.

Keep the editable index, signed policy and [vault](vault.md) distinct.
The index contains names and descriptions. Policy determines who can
speak for the Space, enroll devices and recover authority. The vault
keeps private keys. Writing a file called Members cannot change policy.
A first boot needs a trusted local binding to the root and policy before
it can open the index. Recovery needs an independent way to restore that
binding and the keys.

A resource's governing policy determines who administers it. Referencing
it, storing a replica or paying for backup gives no such right. A single
filesystem works for files with one encryption audience. Use a separate
filesystem for a separately encrypted collection and link it by alias.
A narrower local subtree handle can limit an app within that audience.

### Membership and removal

Home can present persistent grants as membership. For example, Playbit
authorizes my Space to submit builds and lets me delegate submission to
my laptop. Losing the laptop should leave my desktop and the company's
other members alone. A company service machine can instead receive its
grant directly from Playbit.

Require proof from the recipient. Each delegation identifies its parent
and can only narrow the permitted resources, operations, recipients,
lifetime and further delegation. Revoking a grant cuts every path through
it once learned. Independent grants survive. Reissue under a fresh ID so
old children stay revoked. Providers must fence live access derived from
a withdrawn grant according to the operation's contract. Already delivered
bytes cannot be recalled.

Keep the [filesystem roster and epochs](file_system.md#membership-and-epochs-step-7-design).
A grant can authorize enrollment. The filesystem still needs to know
which device keys receive the next secret and which writers may publish.
An offline replica knows only the policy it has seen. A writer using an
old key can still disclose new bytes to a removed reader. For operations
that cannot tolerate stale authority, require fresh approval or decline
while offline.

Ordinary names merge through the offline filesystem resolver. Policy
changes follow the signed policy history. Keep one membership signer per
filesystem initially. Other devices can block a peer locally and request
removal. If two disconnected machines block each other, both keep their
local work. Neither block elects an owner. On conflicting signed
successors, stop advancing the shared view, preserve both histories and
require independent reconciliation. Never choose by clock or arrival.
The signed epoch close determines which offline edits enter shared
history. Preserve excluded work for private recovery.

## From a new machine to a working Garden

1. **Start here.** Generate a device identity. Offer sign-in, nearby
   enrollment or creation of a new personal Space. Signing up later must
   preserve the existing Space and FileRefs. Signing in locates my Garden.
   A trusted device or recovery procedure must still authorize this one.
2. **Join nearby.** Use the same direct pairing to introduce a new
   machine. Joining my Space requires separate approval from its authority.
3. **Open Home.** Transfer verified policy, keys wrapped for this device
   and the index. Fetch contents on demand from reachable replicas or
   retained storage. Other Spaces may require their own device approvals.
   Source owns [ref history and merges](source.md#5-history-sync-and-merge).
   A filesystem conflict winner cannot replace those semantics.

Playbit can sell encrypted retention, account verification, assisted
recovery and hosted instances. A subscription ending must leave local
identities and grants intact except for the service entitlements themselves.
Distinguish recovery of identity from recovery of data. Restoring after
total device loss requires prior arrangements for both authority and
decryption, plus retained bytes. If Playbit alone can restore the keys,
it can read the backup. Specify an independent recovery factor and test
loss of the founding machine before promising recovery.

## Implementation plan

Each step has a test that can ship on its own. Start with one consumer
in G. Extend the shared interface only when a second consumer needs it.

**Direct Channels can proceed independently of the filesystem work.**
Prove reachability between two Mac hosts first. The [QUIC provider](quic.md)
currently initiates connections behind a NAT NIC. The existing
[AP adapter](../ap/guest.md#channels-between-instances) derives its link
secret from a shared account key. Give the link cell a direct transport
with an independently reviewed offline pairing protocol. Pass the
[two strangers test](#acceptance-test-for-two-strangers) before using
that path for enrollment. Start with one transport. Ethernet, multicast
discovery, Bluetooth and RDMA can wait for callers with measured needs.

1. **Save and run a program.** The [local trial](running.md#local-file-service)
   uses [a G caller](../src/tests/saved_program.g) on a disposable filesystem.
   [`sys.saved_program.save`](../src/sys/saved_program.g) creates an ordinary
   file of kind `garden.program` and returns its FileRef after synchronous
   close. The body is exactly 33 bytes. Version 1 is one byte followed by
   the 32-byte [function source hash](source.md#sharing-source-by-hash).
   Keep the Source pin separately. Copying the file retains no program.

   On Run, the caller supplies a read-only session scoped to Programs.
   Lookup pins a revision. Check both IDs on that result because another
   mount can issue the same number and lookup can follow an alias. Only
   Run sends the validated hash to the starter. The test gateway uses the
   [checked start](source-build.md) with no index grant. Home has no new
   grants or UI.

   ```mermaid
   flowchart LR
       P["Run Game"] -->|"Read-only session and (A, 101)"| F["sys.fs"]
       F -->|"Pinned reader and file info"| R["Check IDs, kind and body"]
       R -->|"Function source hash"| G["Test gateway"]
       G -->|"Link pinned source"| S["Source"]
       S -->|"Checked binary hash"| G
       G -->|"Start game"| I["Init"]
   ```
2. **Found a personal Space offline.** Today [private creation](../src/sys/fs/create.g)
   and the [founding journal](../src/sys/fs/membership/journal.g) depend
   on a confirmed account. Specify an account-independent founding proof,
   device delegation, recovery authority and durable bootstrap in
   `sys.fs` and `sys.vault`. Follow the [store contract](store.md) before
   writing a format. Start with an empty archive. Founding assigns a new
   logical ID, so leave the trial archive behind. Implement signed moves
   on private mounts and repeat step 1 there. Today
   [local publication](../src/sys/fs/publication.g) rejects those moves.
   Create and reopen while signed out, interrupt each
   durable step and verify a retry yields one identity. Reject a replay
   of a retired policy. Prove signer replacement without old authority
   returning before relying on this for personal data.
3. **Pair and sync two instances.** Extend [step 7](file_system_plan.md#7-share-an-encrypted-filesystem-between-accounts)
   to enroll a second writer with its own keys and disjoint File IDs. Use
   the direct Channel without an AP. Only after enrollment can the
   second device open the index.
   The [paired sync path](../src/sys/fs/peer.g) excludes private mounts.
   Exchange signed private edits and transfer encrypted file bodies
   directly. Edit offline on both and reconnect. Have the second device
   open and retain the program record from its peer. Disconnect the
   founder, reboot the second device and check the hash read through
   the original FileRef. Running it also requires the program bytes.
   Recover authority without the founder. Repeat with a rejected
   pairing and verify no filesystem keys or private names escape.
4. **Open two Spaces.** Scope mount selection, vault compartments and
   grants to the right principal on one instance. Introduce a contact.
   Implement cross-mount [alias installation](../src/sys/fs/archive.g)
   and [traversal](../src/sys/fs/tree.g). Follow a shared root alias
   with both grants and deny access without the target grant. Give an
   editor a document subtree. Verify it sees existing and later children
   but cannot open a sibling.
   Remove the work device, rotate keys and exercise both delivery orders
   in the [offline edit example](file_system.md#membership-and-epochs-step-7-design).
   Personal files must remain usable. Verify an old delegated grant
   cannot return through re-enrollment.
5. **Reach a machine and a service.** Add the Studio and Build records
   with a single caller for each. Reboot Studio and move Build. Reject
   a provider substitution and a mismatched protocol. Extend the
   [two-instance Channel test](../ap/guest.md#channels-between-instances)
   to cut the AP, then restore it and cut the direct path during a
   transfer. Within the lease, verify ordered delivery without duplicates.
   After expiry require a new session.
6. **Restore from Playbit.** Retain an authenticated index checkpoint,
   policy history and encrypted contents. Restore on a blank device with
   all original machines off. Check the original FileRefs, a cold file
   open and an unavailable local-only file. Verify account reset alone
   cannot decrypt a backup. Exercise cancellation with a local replica
   and a hosted worker whose job grant has ended.
