# The vault

The vault keeps what a copy of an instance's disk must not reveal. Today
that includes the Playbit account key, the Garden AP client's identity,
and per-program data and keys. One G
cell, `sys.vault`, holds the instance key, seals each item by itself and
serves fixed-size requests from cells of its own instance. Bedrock and the
store do no cryptography. What comes next is in the
[vault plan](vault_plan.md).
[The cell](../src/sys/vault.g) · [Protocol and client](../src/std/vault.g)

## Who holds what

| Part | Holds | Does not hold |
| --- | --- | --- |
| Mac runner | The device secret | Items |
| Bedrock | Every cell's memory. It copies the vault port's bytes and parses none. | A decision about items |
| Init | Which cell gets which compartment | Keys |
| Home | The control Channel, and an account key while the person types it. On a boot with the peer port, the Channel of the [pairs compartment](#secrets-shared-with-other-gardens), which it hands to its link cell | Items, the instance key |
| [Link cell](../src/sys/home/link.g) | The pairs compartment's Channel and the pair secrets in it | Home's control Channel, another label's items |
| `sys.vault` | The instance key, the selected account tier key, compartment keys, the secrets of key items, and the device secret it was given, kept for a reset | A network Channel, the Instance, an access list |
| Ordinary program | A private compartment Channel when granted at start | Home’s control Channel, another label’s items |
| `sys.ap` | Its compartment Channel and its identity | The account key, the signing seed, the instance key |

```mermaid
flowchart LR
    U["Mac runner"] -->|device secret, port 9| V["sys.vault"]
    H["Home"] -->|deposit, reset| V
    I["init"] -->|unlock port, compartment and control Channels| V
    I -->|compartment Channel| A["sys.ap"]
    A <-->|expand, sign, derive, put, get, forget| V
    I -->|requested vault grant| P["Program under its data label"]
    P <-->|items in this label| V
    V --> S["Local sealed rows in the vault's own root"]
    V --> T["Private child KVT of marked rows"]
    T -->|snapshot| R["Selected KVR"]
    R -->|owner APPLY| V
```

Bedrock, init, the Linux kernel and the host are in the trust set, as they are for
everything. Init starts the vault under the role `vault=`, before the AP
client when present. A line or root can name the vault independently. The AP
client requires it. The raw replicator and vault cannot share a boot.
Init holds the private boot Channel for binding and retiring compartments
and granting Home its control Channel.
A paired mount uses its remaining grant slots for its configured peer.
The [source desktop](source.md#desktop-services-and-authority) mounts
its archive without a vault compartment, including on service restart.
On other boots an unpaired filesystem mounted with the vault gets a
dedicated compartment.
The compartment key uses the domain
`garden.vault.filesystem.v1` followed by a zero byte, even when an
ordinary program has the same label. Restarting the filesystem gives its
new incarnation a fresh Channel to the same compartment.

[Init's wiring](../apps/init.c) · [Roles of a root](store.md#the-boot-space)

## Keys

- **Instance key.** 32 bytes from `randombytes`, made at the first unlock
  and never stored in the clear.
- **Slot.** The root holds the instance key wrapped once per way of
  unlocking, as LUKS2 key slots do. It has room for four. A device secret
  takes one.
- **Device secret.** 32 bytes the host supplies at boot.
- **Compartment key.** Derived from the instance key and the compartment's
  label. The Channel a request arrives on selects it, so a request cannot
  name another compartment.
- **Item.** A fresh random salt, then AES-256-GCM under a key derived from
  the compartment key and the salt. The associated data binds the item's
  name, kind and use.

```mermaid
flowchart TB
    D["Device secret"] -->|HMAC over a slot's salt| W["Slot key"]
    W -->|unwraps| K["Instance key"]
    K -->|HMAC over the label| C["Compartment key"]
    C -->|HMAC over a fresh salt| E["Item key"]
    C -->|HMAC over the name| N["Row's name"]
```

Every HMAC is HMAC-SHA256 over an ASCII label that ends in a zero byte and
then the data, so no use of a key gives the output of another.

| Value | Key | Label, then data |
| --- | --- | --- |
| Slot key | Device secret | `garden.vault.slot.v1`, the slot's salt |
| AP compartment key | Instance key | `garden.vault.compartment.v1`, the role name `gardenap` |
| Ordinary compartment key | Instance key | `garden.vault.program.v1`, the program’s data label |
| Row's owner, first 16 bytes | Compartment key | `garden.vault.owner.v1` |
| Row's name | Compartment key | `garden.vault.name.v1`, the item's name |
| Item key | Compartment key | `garden.vault.item.v1`, the row's salt |

Both sealings are AES-256-GCM with the 12-byte nonce `00` eleven times and
`01`. Each key seals once. A slot's associated data is
`garden.vault.slot.v1`, a zero byte and the slot's kind. An item's is
`garden.vault.item.v1`, a zero byte, the row's 32-byte name, its kind and
its use. A row copied under another name or into another compartment, or
with its kind or use changed, fails the tag and gives no plaintext.
[LUKS2 key slots](https://gitlab.com/cryptsetup/LUKS2-docs) ·
[GCM](https://nvlpubs.nist.gov/nistpubs/Legacy/SP/nistspecialpublication800-38d.pdf)

| Host | Where the device secret lives |
| --- | --- |
| Provisioned Garden.app on a Mac | One device-only password item per profile directory in the macOS user’s data protection Keychain, in the signed app’s private access group |
| Development instance on a Mac | A mode-0600 file the person names to `profile.mjs` |
| Hardware, a browser tab | None. The vault stays locked. |

## Compartments and authority

A compartment belongs to a cell's data label, the name init uses to open
that cell's heap and default store. Init makes one Channel per client,
gives the client one end and sends the vault the other with the label. The
vault keeps no access list. Its whole rule is that a request arriving on a
Channel acts on that Channel's compartment. The AP grant uses the stable role name `gardenap` on both
direct and staged boots. Home's deposits go to that account. Init sends the AP client up to seven capabilities in its first boot message.
The second carries the two vault directions and, when a store is selected
for replication at boot, the store control and selection directions. The
two messages can grant eleven capabilities in total.
[Starts by label](project.md#5-direction-volatile-and-persistent-halves-of-the-address-space)

Start an ordinary program with `garden start HASH LABEL vault` or
`garden load BINARY vault`. Its `std.vault.open (ref grants)` returns an optional
`std.vault.Link`. The first open takes the grant. Use `std.vault.share`
to give another coroutine a link with the same request token.
With both services, `std.clipboard.open` and
`std.vault.open` can be called in either order. A graphical vault client can use
`std.ui.window`. The clipboard client also carries the scene ends for
callers using `std.ui.windowon`.
The program takes [desktop grants](system.md#desktop-grants) as its
argument. The vault ends carry SEND and RECV respectively without
delegation. Item requests have no compartment selector.

Init admits four simultaneous program or AP compartments and reserves a fifth
for the unpaired filesystem. The AP client takes one of the four on an AP
boot. A live replacement reuses the outgoing incarnation’s slot. An
additional label at capacity returns Full. Init revokes the slot on the owning
incarnation’s exit, including a stopped cell. When the vault's queue is
full, init keeps the slot until it can queue the end message. Init stages
the binary pin before publishing a start's vault grant and commits the pin
when the grant succeeds. Restart and replacement get a fresh Channel to the
same items.

### Secrets shared with other Gardens

A [pairing](pairing.md) is a 32-byte secret in the vaults of two Gardens. On a boot with
the [peer port](kvts.md#projects-on-one-port), init gives Home the Channel of one
ordinary compartment with that port. Its label is `#pairs`, which no operator can start
or retire, since init refuses a label with `#`. It takes one of the four slots. Each new
Home gets a fresh Channel to the same items and the old Channel ends. A trial desktop
gets none.

Home passes the Channel to its link cell when it starts that cell. **Home could read the
secrets, and doesn't.** The link cell keeps all eight pairings in one data item,
`gardens`, so a change is stored whole or not at all. Each has a number that the Garden
made up, the person's name for the other Garden, the secret, and which side this one
was. Nobody else ever hears the number. While the vault is absent, or locked since the
start, or its item cannot be read, this Garden pairs with nobody and connects to
nobody. If the vault refuses a change, the link cell reads the item again. What the
vault has counts, and the page says that the new pairing was not kept, that the
Garden was not forgotten or that all is as it was.

### Retiring a program’s stored data

`garden retire LABEL` on the operator port removes the inactive label’s
heap, default store and instance-local vault items. Stop the program first. Init refuses
system labels and Bedrock refuses roots another holder still uses.
Init keeps the vault’s first data label in its own heap. A later boot
under another vault binary path or from a staged root opens the same
vault storage, including any existing account rows. Unpinning a binary, stopping a cell and a development `discard` start
all preserve the compartment.

```mermaid
sequenceDiagram
    participant I as Init
    participant S as Store
    participant V as Vault
    I->>S: Open the two inactive label roots for retirement
    I->>S: Commit the pending label in init’s heap
    I->>V: Erase this ordinary compartment
    V->>S: Commit removal of its sealed rows
    V-->>I: Erased
    I->>S: Commit both root deletions and clear the pending label
```

An interrupted retirement survives reboot. Init fences the label until
the open vault confirms erasure and both roots retire in one commit.
The operator sees `retirement pending (-38)` once the intent is durable.
Retry `garden retire LABEL` after unlock. A subsequent start at the
label can also finish a pending retirement before opening fresh roots.
While waiting for the acknowledgement, init handles lifecycle events and
answers competing cache operations with Busy.
Other labels keep their items. The store’s owner walk reclaims the
retired roots’ owned children. On historical v3 disks a [named worker
table created before ownership](store.md#objects) remains independently
addressable. It holds no vault rows.

## Items and operations

A data item is a small value its cell reads back. A key item is stored
once and used by reference. No operation returns a key item's secret, and
each key item has one use, fixed when it is kept.

| Operation | On | Result |
| --- | --- | --- |
| `put name value` | Data item | Stored, replacing an earlier value |
| `putaccount name value` | Account data item | Stored in the selected tree |
| `keepaccount name secret use` | Account key item | Stored in the selected tree to sign or derive |
| `get name` | Data item | The value |
| `keep name secret use` | Key item | Stored to sign or to derive |
| `sign name message` | Key item kept to sign | A 64-byte Ed25519 signature |
| `signaccount` | AP compartment and named account slot | A control-stream sign-in proof over the server name, normalized email and fresh nonce. The sealed credential selects the suite. |
| `derive name context` | Key item kept to derive | HMAC-SHA256 of the context, 32 bytes |
| `expand source salt info to use` | Key item kept to derive | A new key item `to` holding 32 bytes of HKDF-SHA256 of `source` |
| `forget name` | Either | Removed |

Home's control Channel selects no compartment and has two operations.

| Control operation | Result |
| --- | --- |
| `deposit name secret` | A key item kept to derive, in the account's compartment |
| `reset` | A new instance key under the device secret held, and no item |

Item writes and removals commit before their replies. A
cell that must change several items together writes the new ones under
new names and then puts the one data item that names them.
[HKDF](https://www.rfc-editor.org/rfc/rfc5869.html) ·
[Ed25519](https://www.rfc-editor.org/rfc/rfc8032.html)

| Status | Meaning |
| --- | --- |
| Ok 0 | Done |
| Absent 1 | No item of the kind and use the operation needs under that name. A `get` of a key item's name is Absent. |
| Locked 2 | No device secret has opened the vault. Every request but `reset` gets this. A `reset` gets it when no device secret is held. |
| Exists 3 | A store onto a name another item holds. Only `put` onto a data item replaces. |
| Full 4 | Storage or quota prevented the operation from finishing. On `reset`, the new wrapped instance key and empty local vault are already committed. Retirement of the old replica is pending. |
| Invalid 5 | An empty name, a secret of the wrong length, an operation the Channel does not serve, or bytes that are no request |
| Damaged 6 | The row no longer opens under its key |
| Closed 7 | The client's own: the vault's Channel is gone |

| Limit | Value | Why |
| --- | --- | --- |
| Name | 64 bytes | |
| Data value, message to sign, derive context, expand salt | 1,024 bytes | The AP client's identity is at most 528 bytes and a login transcript 562 |
| Expand info | 256 bytes | |
| Ordinary key item's secret | 16 to 64 bytes, 32 to sign | A classical account key is 16 bytes and an Ed25519 seed is 32 bytes |
| Dual account credential | 68 bytes | The two deposit slots accept the account ID, classical secret and ML-DSA seed in one sealed `GAC1` row |
| Ordinary or AP compartment items / value bytes | 16 / 4,096 | The AP client keeps an identity and two key pairs |
| Filesystem compartment items / value bytes | 37 / 4,096 | Owner, writer and recipient keys, plus generated and imported secrets for 17 policies |
| Rows in the root | 64 ordinary or AP, 37 reserved for the filesystem | Four ordinary or AP compartments and one filesystem compartment may be open at once |

### Filesystem membership keys

An ordinary compartment can generate device-local membership keys. The
vault stores a fresh 32-byte seed or epoch secret under a name, with one
authenticated role. Existing names return Exists. A caller holding another
compartment sees Absent. The account and control Channels refuse membership
requests. Generic get, sign, derive and expand cannot read these rows.

| Operation | Result |
|---|---|
| `fsaccount` | On the filesystem grant, return the confirmed account ID and Ed25519 verifier. A pending sign-out or missing confirmed identity gives Absent. |
| `fsstamp` | Return a selection digest for this account login and its device keys, plus a revision covering the sealed identity and both account signing slots. File sessions bind to the selection at admission. A revision change makes the filesystem verify its public credentials again. Signing out and signing back in requires a fresh file session. |
| `fsattest` | On the same grant, sign an invitation, device certificate or possession proof under its own purpose. The request must name the currently confirmed ID and verifier. |
| `fsgenerate` | Create an owner signer, writer signer, hybrid recipient key or epoch secret. |
| `fspublic` | Return the ML-DSA-65 public key, hybrid recipient public key or epoch commitment for the requested role. |
| `fssign` | Sign a 32-byte digest of a canonical statement with the named owner or writer key. The ML-DSA context is respectively `garden.fs.owner.v1` or `garden.fs.writer.v1`, without a terminator. |
| `fschallenge` | On the filesystem grant, open an enrollment nonce with a named hybrid recipient key. |
| `fsenvelope` | Wrap the named epoch secret to the supplied authenticated recipient key using a fresh encapsulation and the filesystem wrap context. |
| `fsimport` | Open a wrap under the named recipient key. Check the commitment from the verified epoch statement before storing the secret under the target name. Retrying the identical import returns Ok. An occupied name with another secret returns Exists. |
| `fsworking` | Derive a 32-byte policy, group, descriptor or payload key from an epoch secret. |
| `forget` | Retire the named membership item once the filesystem releases its last use. |

The commitment is HMAC-SHA256 keyed by the epoch secret over
`garden.fs.epoch.commit.v1` followed by a zero byte. A working key uses
`garden.fs.epoch.working.v1`, a zero byte and one purpose byte
(policy 1, group 2, descriptor 3 or payload 4). The filesystem verifies
the signed policy and selects each enrolled recipient before requesting a
wrap or import. [Filesystem authority](file_system.md#who-may-grant-access)

Version 1 wraps one 32-byte value using HPKE base mode with KEM
MLKEM768-X25519 (0x647a), HKDF-SHA256 (0x0001) and AES-256-GCM
(0x0002). The recipient public key is the 1,184-byte ML-KEM key followed
by the 32-byte X25519 key. A 1,169-byte envelope contains version byte
1, the 1,120-byte X-Wing encapsulation and 48 bytes of authenticated
ciphertext. Each envelope starts a fresh HPKE context at sequence zero.
Garden pins the following draft revisions for this format.
[HPKE base mode](https://www.rfc-editor.org/rfc/rfc9180.html#section-5.1.1) ·
[HPKE PQ draft 05](https://www.ietf.org/archive/id/draft-ietf-hpke-pq-05.html) ·
[X-Wing draft 11](https://www.ietf.org/archive/id/draft-connolly-cfrg-xwing-kem-11.html)

HPKE setup info and AEAD associated data use the same bytes,
`garden.fs.epoch.wrap\0 || version[1] || filesystem[16] || scope[32] ||
device[32] || use[1]`. An epoch wrap uses its signed policy head as
scope and use 1. An enrollment challenge uses SHA-256 of the pinned
owner public key as scope and use 2. An owner wraps a fresh nonce to the
candidate, then checks both the account proof and writer signature on the
same challenge digest. Acceptance consumes the challenge. A reboot
discards outstanding challenges. Epoch import and challenge opening each
enforce their own use. [Membership records](store.md#private-membership-records)

Init grants the filesystem a receive channel. Its first message carries the
vault RPC ends. When an account selection retires, the vault wakes this
channel. The filesystem rereads the live stamp, closes idle private sessions
bound to the retired selection and releases their handles. A source session
is bound to no selection.

## Requests on the wire

A request and its reply cross as the bytes of their records, in C layout,
little-endian. A counted field is its length as 8 bytes, then its room.
The reply repeats the request's serial. Bytes that are no request get
Invalid with serial 0.

| Request, 1,456 bytes | Offset | Size |
| --- | --- | --- |
| Serial | 0 | 4 |
| Operation: put 1, get 2, keep 3, sign 4, derive 5, expand 6, forget 7, deposit 8, reset 9, putaccount 10, keepaccount 11, confirm 12, signout 13, selectaccount 14, forgetunused 15, signaccount 16 | 4 | 4 |
| Use: none 0, sign 1, derive 2 | 8 | 4 |
| Name | 16 | 8 + 64 |
| Expand's new name | 88 | 8 + 64 |
| Value, secret, message, context or salt | 160 | 8 + 1,024 |
| Expand's info | 1,192 | 8 + 256 |

| Reply, 1,040 bytes | Offset | Size |
| --- | --- | --- |
| Serial | 0 | 4 |
| Status | 4 | 4 |
| Value, signature or derived bytes | 8 | 8 + 1,024 |

For signaccount, the reply carries the serial, status, 16-byte canonical account ID
and a counted proof of up to 3,374 bytes. Classical credentials return a zero
account field and a 64-byte signature. For dual credentials both signatures
cover the account ID and its complete verifier. [AP proof format](../ap/protocol.md#email-sign-in)

Membership calls use a separate fixed-size request and reply on the same
compartment Channel. The request holds the serial, operation, role, source
and destination names, authenticated wrap context, expected commitment and
a counted field of at most 1,216 bytes. The reply holds the serial, status
and up to 3,309 bytes. Both encodings fit one Channel message. Existing
callers continue to exchange the records above. A membership call to a
version 1 implementation returns Invalid from its unknown-request reply.
[Wire records](../src/std/vault.g)

A client cell's coroutines share one Channel. `std.vault` passes a token
between them so one request is out at a time, and builds and reads the
records in functions that do not suspend: held in a suspending caller,
the two records would be part of every coroutine frame of the cell. One
function sends a request and another takes its reply, so the two byte
arrays share a data stack, and a signature or a derived key comes back
as a fixed array. The AP's account worker keeps its reservation
across Home restarts. Each pending account proof has a separate worker
that ends when the proof completes or its Home binding closes.
[Frame and stack cost](measurements/vault-signing.md#static-data)

## The stored root

The vault's persistent root `kept` is one fixed-size entry of 114,256
bytes in its own table. Init opens an ownerless PRIVATE Space as the
vault's default store. The raw replicator skips private spaces on every
boot. See the
[stored-data contract](store.md#the-vaults-root).

| `kept` | Offset | Size |
| --- | --- | --- |
| Version, 1, 2 or 3 when ready or 0x80000001 during reset | 0 | 4 |
| Four slots | 4 | 4 × 81 |
| 64 ordinary or AP rows | 328 | 64 × 1,128 |
| 37 filesystem rows | 72,520 | 37 × 1,128 |

| Slot | Offset | Size |
| --- | --- | --- |
| Kind: empty 0, device secret 1 | 0 | 1 |
| Salt | 1 | 32 |
| Instance key, sealed, then the tag | 33 | 48 |

| Row | Offset | Size |
| --- | --- | --- |
| In use | 0 | 1 |
| Kind: data 1, key 2, deposited key 3, filesystem membership key 4 (v2), dual account credential 5 (v3) | 1 | 1 |
| Use for data or key rows: none 0, sign 1, derive 2. For membership rows: owner 0, writer 1, recipient 2, epoch 3 | 2 | 1 |
| Value's length | 4 | 4 |
| Owner | 8 | 16 |
| Name | 24 | 32 |
| Salt | 56 | 32 |
| Value, sealed, then the tag, then zeros | 88 | 1,040 |

The disk therefore shows how many items each compartment keeps and how
long each is, and names no cell and no item.

## Account items

Use `std.vault.putaccount` and `keepaccount` on a program compartment. The same
`get`, `sign`, `derive` and `forget` address its items. The AP compartment
accepts only local items. An ordinary program’s unmarked writes stay local.
A live local item takes precedence if an offline peer used the same name.
A write onto a name already present in the other storage class returns Exists.

After verifying the account, AP names the identity and its credential slot.
The vault requires a 16-byte derive key whose authenticated kind records a
Home or headless deposit. AP names the slot again on startup. Earlier type-2
credentials can still authenticate to AP. Their user signs in again to
deposit the credential and enable account items.

| Derivation or stored bytes | Format |
| --- | --- |
| Tier key | HKDF-SHA256 of the deposited key with salt `garden.vault.account-tier.v1` and info `garden.vault.rows.v1`, NUL and the 16-byte canonical account ID. Output is 32 bytes. Public expand refuses this effective HMAC salt. |
| Program compartment | HMAC-SHA256 under the tier key over `garden.vault.program.v1`, NUL and the program’s label. The existing owner and name derivations use this compartment key. |
| KVT key | 16-byte owner tag followed by the 32-byte name tag. |
| KVT value | Kind and use (one byte each), a fresh 32-byte salt, then ciphertext and a 16-byte GCM tag. The row key, nonce and associated data follow the local item format. An explicit forget produces a KVT tombstone. |
| Local lifecycle | The private parent records the issuing compartment label, logical and physical IDs and creation or retirement phase. The transition journal records the AP label, any retained slot and the sealed identity for confirmation or replacement. Sign-out records an empty identity. Recovery completes the transition before the vault serves ordinary items. |

The vault owns one private child Space. KVR receives a snapshot grant and
an APPLY Channel scoped to that child and account generation. AP carries
KVR frames on its own authenticated same-account connection. Sign-out
fences that connection, clears the tier key, retires the child and removes
the AP identity and its credential slots. It works offline. Program-label
retirement is local to the instance. Account-wide deletion of a marked
item uses the program’s explicit `forget`.

Device unlock reopens a saved child from its sealed confirmed identity and
deposited credential, including on a boot without the AP role. The owner compacts
the selected tree as it consumes free blocks, on both local writes and incoming
APPLY. Ordinary writes must account for that child before
accepting a local name or growing a compartment. Each ordinary request retries
an unavailable child. A busy or full child returns Full for operations that need
it. A missing or unreadable ready child returns Damaged. Local reads and removals
can still use local rows. After a local edit admits metadata but fails
later, the owner commits the restored logical state to release its write
reservations. This can advance the Space generation with unchanged rows.
AP also retries temporary refusals on its store clock.

The owner counts local and selected rows against the compartment limits.
On import, an inactive local compartment’s label is unavailable. For an
unknown owner tag the vault conservatively reserves the largest inactive
local balance. A live program grant supplies its exact balance.
[Selected KVR handoff](kvr.md#one-selected-replica) · [AP admission](sharing.md#account-sync-for-one-selected-store)

## Unlocking

The vault's unlock source is console port 9, which Bedrock binds to a Channel
only the vault holds. The runner writes records there and the vault
answers each one. A record is a big-endian 16-bit length, then a kind, a
4-byte tag and a body. An answer is `00 06`, the kind, a status and the
record's tag, so a sender tells its own answer from one an earlier sender
left unread.

| Record | Kind | Body |
| --- | --- | --- |
| Device secret | 1 | 32 bytes, or none when the host has no secret |
| Deposit, a headless enrollment's account key | 2 | The name's length, the name and the secret |

The first device secret a new root sees makes the instance key. Later, a
secret that opens no slot leaves the vault locked and stays held, and a
further secret may still open it. On an open vault a device secret is
answered Ok when it is the one that opened the vault and Locked when it
is another, and changes nothing. Requests wait until the unlock source
has spoken once. A record with no secret is the host saying it has none:
the vault stays locked and answers. With no unlock source the vault is
locked from the start.

```mermaid
stateDiagram-v2
    [*] --> Waiting: an unlock port
    [*] --> Locked: no unlock port
    Waiting --> Open: a secret opens a slot, or the root is new
    Waiting --> Locked: the secret opens no slot, or the host has none
    Locked --> Open: the right secret, or a reset
    Open --> Open: a reset
```

At VM startup, Garden.app reads the profile's item in the
`playbit.garden.vault` Keychain service. The signed application identifier
selects the access group. The volume UUID and the profile directory's
persistent file ID select the item. An update provisioned for the same
identifier can read it. Renaming the directory on the same volume keeps
access. A copy in another directory gets its own secret. To restore a disk
on this Mac, put it back in its original profile directory. The item is
accessible while the Mac is unlocked and stays on that Mac.
A volume without a persistent UUID or file IDs leaves the vault locked.

Only a missing item causes Garden to generate 32 random bytes. If two
launches race, the loser reads the winner’s item. A locked Keychain,
denied access, a malformed item or another failure sends the empty unlock
record. Home opens signed out and the vault keeps its stored items. The
console records the failure’s OSStatus. Restarting Garden after restoring
access retries the lookup.

A start without the installation's key, after `buildport=0` or with a
damaged `build-cache.key`, sends the empty record too and never asks the
Keychain. A later start with the key opens the vault as before. Restore a
damaged key from a backup. Without one, delete the file. The next start
makes a new key and offers the same secret, but it refuses kept builds and
earlier approvals, so a source root gets no vault until it is
[approved again](system.md#approving-a-system-on-one-instance).

An older standalone profile’s `account.unlock` file is ignored. Its vault
stays locked until the person chooses **Reset vault** while signing in
through Home. Copying the profile to another Mac or macOS user also
leaves it locked. An ad hoc standalone build lacks the provisioned app ID
and starts with its vault locked.
[Mac Keychains](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)

With the built-in AP profile, init gives the vault a writer and the AP
cell its reader. The vault releases the writer when it opens. An AP that
first read a locked identity can then retry when the correct device secret
arrives, including on a headless boot.

For a named development instance, `profile.mjs` sends the device secret
to `<name>.vault`, waits for the answer and can supply a development profile
through the named agent on an `apsetup=1` boot. It exits 2 when its secret does not open
the vault.
[Runner](../host/macos/account.swift) · [Profile tool](../host/macos/profile.mjs) ·
[Port](../bedrock/port.h)

## The account key and the Garden AP client

The account key never reaches `sys.ap`. Home deposits the key the person
typed with the vault and tells the AP client the email and the key slot.
The AP client requests an account proof on the shared connection’s control stream.
The vault authenticates the deposited row, derives its Ed25519 seed and,
for a dual credential, uses the independent ML-DSA seed in that same row.
The classical secret also supplies the QUIC ticket scope. Sharing and retained uploads use the admitted connection.

| Item in the account's compartment | Kind | Holds |
| --- | --- | --- |
| `account-key.1`, `account-key.2` | Key, to derive | A 16-byte account key or a 68-byte recovered dual account package |
| `signing-key.1`, `signing-key.2` | Key, to sign | The seed: HKDF with salt `app.playbit.account-key.v1` and info `app.playbit.account.signing.v1` |
| `identity` | Data | `01`, the slot in use, the 16-byte account ID, then the display label and the email, each after its length as one byte |

An attempt uses the slot the credential in use does not, and claims it
until it ends. Confirmation stores the identity and selects the deposited
key in the new slot. AP cleans up each candidate item with the AP-only
`forgetunused`. The vault finishes pending retirement and checks the sealed
identity in the same request. It returns Exists for the current slot.
The sealed transition record also covers first confirmation. If retiring an old
Space is still blocked, AP can read the authenticated replacement identity
from that record. Signing and replica use wait until cleanup succeeds.
AP fences source transfers, uploads and the store connection before a live
transition, drops its resume token and clears enrollment if the outcome
cannot be read back. At
the first profile record after each start, and when a new Home takes
over, it reads `identity` again and forgets every pair that `identity`
does not name and no attempt has claimed. An `identity` that does not
read names none, though a cell that is signed in keeps the pair it uses.
Cancel, a refused proof and an unreachable relay forget the attempt's
pair, the account key first.

A claim starts when the AP client hears of the attempt, at BEGIN or at
the profile record. The key is in the vault from its deposit, a moment
earlier. A read of the vault between the two forgets that key: the
attempt finds none and is refused, and the next one works. Nothing is
stored by such an attempt.

```mermaid
sequenceDiagram
    participant Home
    participant AP as sys.ap
    participant Vault as sys.vault
    participant Relay as Garden relay
    Home->>Vault: deposit account-key.N
    Vault-->>Home: Ok
    Home->>AP: BEGIN, slot N, email
    AP->>Vault: expand account-key.N into signing-key.N
    AP->>Relay: SignIn
    Relay-->>AP: Fresh challenge
    AP->>Vault: SignAccount, slot, audience, selector and nonce
    Vault-->>AP: Account ID and suite-selected proof
    AP->>Relay: Signed proof
    Relay-->>AP: SignedIn
    AP->>Vault: derive account-key.N, token
    AP-->>Home: Offer for this attempt
    Home->>AP: Confirm current attempt
    AP->>Vault: Confirm identity naming deposited slot N
    AP-->>Home: Display identity
```

When the device secret does not open the vault, the AP client is signed
out and Home opens signed out. A sign-in then gets Locked from its
deposit, and Home asks the person before it resets the vault. The original
device secret opens the earlier items until the reset commits. If replica
cleanup is pending, Home reports the accepted reset and keeps the
typed sign-in key in memory. **Retry sign-in** retries the deposit, which
finishes any pending cleanup. Cancel discards the typed key. After a reboot
the device secret that authorized the reset can finish cleanup on unlock.
Enter never starts a reset.
[Home's dialog](../src/sys/home/sign_in.g) · [AP custody](../src/sys/ap/account.g)

A headless enrollment takes the same path. `profile.mjs` deposits the
account key on the vault's socket and sends the slot, the account ID and
the email through the development agent. The AP client signs in through the relay
and confirms the identity when the relay admits the account the host named.
The AP client keeps the resume token in memory. An enrollment may replace a
credential in use, or an identity that no longer reads, as a confirmation
from Home does. Sharing and retained uploads wait for the AP client's
profile and use the account admitted on its connection. A tool that ends
between its deposit and its profile record leaves a key the AP client
forgets at the first profile record after its next start.
[Running two Gardens](../ap/guest.md#run-two-gardens)

When Home restarts, the AP account worker releases any pending proof and
its unconfirmed key. It reloads the vault to clear a key deposited just
before the old Home ended. The new Home receives the resulting account
status and starts its own sequence of sign-in attempts on fresh channels.

When the vault's cell ends, init says so and the run goes on. The AP
client's requests then get Closed, and what it holds in memory still
serves: a resume token joins without a proof. During desktop recovery,
init skips a program whose requested vault grant is unavailable and
continues restoring Home and the other programs. The next vault boot
finds every item.

## What the vault does not protect

- A host that controls the VM, a changed Bedrock or init, or the Linux kernel.
  Garden.app refuses a packaged root other than its own, and offers the
  secret only [with the installation's key](system.md#approving-a-system-on-one-instance).
  Someone who can write the disk and read or replace `build-cache.key` can
  forge the approval of a source root, whose vault program then gets the secret.
- The vault cell's memory while it runs, which holds the instance key.
- A client that is compromised while it runs. It can use its key items
  and read its data items for as long as it runs. It cannot take a key
  away.
- A secret while it is typed. Home and the input path see the account
  key, and a copy can stay in Home's memory until it is written over.
- An old copy of a row or of the whole disk written back. Nothing counts
  generations outside the disk.
- A file-backed development disk or older standalone disk copied with its unlock file.
- Hardware and the browser, which have no device secret.

## Tests

| Check | Where |
| --- | --- |
| Operations, limits, tag checks, the unlock port's records, the client over Channels, across two boots. Opens a slot and an item that Node's crypto sealed by the [key table](#keys). Signs the published account-key vector through `expand` and `sign`. | `./run.sh _build/tests/vault.g.bin`, twice. [Test](../src/tests/vault.g) |
| Damaged child open and retirement, and 4,096 replacements of one maximum-size sealed row | Boot `./run.sh incognito=1 _build/tests/vaultreplica.bin`. |
| Marked data and signing keys across three guests, offline conflicts, quotas, cross-account captured ciphertext, staged boot, offline sign-out and re-enrollment | Run `python3 tools/sharing/test-vault-account.py --host ADDRESS` using the [disposable AP fixture](../ap/guest.md#run-two-gardens). |
| Normal starts, optional grants, same-name data and keys, reboot and build replacement, quota refusals, live slot reuse, interrupted retirement and label reuse | `python3 tools/sharing/test-vault-clients.py` using a private development unlock file. [Guest harness](../tools/sharing/test-vault-clients.py) |
| A refused replacement, power cuts around the confirming `put`, a vault cell that ends, an enrollment over an identity that does not read, the disk image scanned for keys and emails, and the functions the AP client reaches | [Headless harness](../tools/sharing/test-vault.py) |
| Sign-in, cancel, refusal, offline reboot, a wrong device secret, the earlier credential under the right one, and reset | [Home harness](../tools/sharing/test-home-signin.py) |
| A Home that faults and restarts nine times beside the AP client and the filesystem, then signs in with a typed key, and the disk image scanned after it | [Home restart harness](../tools/sharing/test-home-restart.py) |
| Two accounts on the native QUIC provider, with a wrong device secret before the right one | [AP harness](../tools/sharing/test-ap.py) |
| A retained upload on the admitted AP connection | [Blob harness](../tests/blob-transfer.py) |
| What a signature costs through the vault | [Measurement](measurements/vault-signing.md) |

No inspector reads a cell's memory, so no test looks into the AP client's
for the account key. What stands in for it is that no message to that cell
carries the key and that its program reaches no signing function.
