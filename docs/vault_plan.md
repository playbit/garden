# Implementing the Garden vault

The vault keeps what a copy of an instance's disk must not reveal: first
the Playbit account key, then any cell's secrets. Nothing here is built.
Today `sys.ap` seals one credential record itself and holds the account key
in memory while it runs. Remove this plan with its last step, after moving
what is then true into the permanent documents.
[Account custody today](../ap/guest.md#account-custody-and-vault-direction) ·
[Accounts milestone](project.md#6-milestones-after-m0) ·
[Open choices](#open-choices)

## Boundaries and sequence

One G cell, `sys.vault`, is the only holder of the instance key. It has no
network Channel. It serves fixed-size requests from cells of its own
instance and seals items one by one in its own persistent root. `sv` and
the store gain no cryptography. G already has HMAC-SHA256, AES-256-GCM,
SHA-512, Ed25519 signing and `randombytes`.
[Sealing today](../src/sys/ap/account.g) · [Signing today](../src/std/ap/sign.g)

| Part | Holds | Does not hold |
| --- | --- | --- |
| Mac runner, or `sv`'s Linux side on hardware | The device secret | Items |
| `sv` | Every cell's memory. It copies the device secret's bytes to the vault's Channel and parses none. | A decision about items |
| Init | Which cell gets which compartment | Keys |
| `sys.vault` | The instance key, compartment keys and the secrets of key items | A network Channel, an access list |
| A client cell | Its compartment Channel and the data items it reads | The instance key, another compartment, a key item's secret |

```mermaid
flowchart LR
    U["Unlock source · Mac runner or sv on hardware"] -->|device secret| V["sys.vault"]
    H["Home"] -->|optional password| V
    I["init"] -->|client end and data label| V
    I -->|compartment Channel| A["sys.ap"]
    I -->|compartment Channel| C["Another cell"]
    A <-->|sign and derive| V
    C <-->|put and get| V
    V --> S["Sealed items in the vault's local root"]
```

```mermaid
flowchart LR
    A["1 · Vault cell and the account key"] --> B["2 · Mac Keychain"]
    A --> C["3 · A second cell's compartment"]
    A --> D["4 · Password on hardware"]
    C --> E["5 · Account tier and sync"]
```

`sv`, init, the kernel and the host stay in the trust set, as they are for
everything. Steps 1 and 3 change cell authority, and step 1 adds a console
port to `sv`. Flag both for review.

## Keys

- **Instance key.** 32 bytes from `randombytes`, made at the first unlock
  and never stored in the clear. It seals local items.
- **Slots.** The vault's header holds the instance key wrapped once per way
  of unlocking, as LUKS2 key slots do. Changing a password or a device
  secret rewrites one slot and no item.
- **Device secret.** 32 bytes the host or the hardware supplies at boot.
- **Password.** Optional. Argon2id stretches it with a salt and parameters
  the slot records. Where a device secret exists, the slot key mixes both,
  so a guess needs the device as well as the disk.
- **Compartment key.** HMAC of the instance key over the compartment's
  label. The Channel a request arrives on selects this key, so a request
  cannot name another compartment and a mix-up fails the tag check.
- **Item.** A fresh random salt, then AES-256-GCM under HMAC of the
  compartment key over the salt. The associated data binds the item's
  name, kind and use. The stored row is keyed by an HMAC of the name, so
  the disk does not list what a cell keeps.

```mermaid
flowchart TB
    D["Device secret"] --> W["Slot key"]
    P["Password through Argon2id"] -.->|when one is set| W
    W -->|unwraps| K["Instance key"]
    K -->|HMAC over the label| C["Compartment key"]
    C -->|HMAC over a fresh salt| E["Item key"]
    Y["Account key · a local item"] -.->|step 5| T["Account tier key"]
    T --> F["Synced item key"]
```

| Host | Where the device secret lives | Step |
| --- | --- | --- |
| Garden.app on a Mac | A Keychain item only the signed app can read | 2 |
| Development instance on a Mac | A mode-0600 file, as today. A rebuilt tool is a new code identity to the Keychain. | 1 |
| Hardware | None at first. A password protects the vault, or nothing does. | 4 |
| Browser tab | Not designed. The web host keeps no store between loads. | — |

[LUKS2 key slots](https://gitlab.com/cryptsetup/LUKS2-docs) ·
[Argon2 specification](https://www.rfc-editor.org/rfc/rfc9106.html) ·
[Web host](web.md)

## Compartments and authority

A compartment belongs to a cell's data label, the name init already uses
to open that cell's heap and default store. Init creates one Channel per
client, gives the client one end and sends the vault the other end with
the label. The vault keeps no access list. Its whole rule is that a
request arriving on a Channel acts on that Channel's compartment. The
policy is init's choice of label, which already decides whose stored data
a cell sees. A new build started under the same label finds the same items.
[Starts by label](project.md#5-direction-volatile-and-persistent-halves-of-the-address-space) ·
[G service precedent](clipboard.md#garden-clients)

iOS reaches the same end by another road. Its keychain service looks up
the caller's signed access groups on every request. Garden's Channel is
the identity, so nothing is looked up. Sharing an item with another cell
is handing it a narrower Channel, which waits for a caller.
[Apple Platform Security](https://support.apple.com/guide/security/welcome/web)

## Items

A data item is a small value its cell reads back. A key item is stored once
and used by reference. No operation returns a key item's secret. Each key
item has one use, fixed when it is kept.

| Operation | On | Result |
| --- | --- | --- |
| `put name value` | Data item | Stored, replacing an earlier value |
| `get name` | Data item | The value, or absent |
| `keep name secret use` | Key item | Stored for `sign` or for `derive` |
| `sign name message` | Key item kept for `sign` | An Ed25519 signature |
| `derive name context` | Key item kept for `derive` | HMAC-SHA256 of the context |
| `move from to` | Either | `to` replaced by `from` in one commit |
| `forget name` | Either | Removed |

Every request and reply is a fixed-layout message with fixed limits on
name, value and message length and on a compartment's items and bytes.
Choose the limits with the first client and record them with the format.
A locked vault answers every request with Locked. For large data a cell
derives a key and seals in its own store. Encrypting whole spaces in `sv`
waits for a caller that needs it, since the plaintext would sit in the
cell's memory either way.

## 1. Serve one compartment and move the account key

Add `sys.vault`, the client library `std.vault` and a `vault=` role. Init
starts the vault before the AP cell and gives the AP cell its compartment
Channel. Give the device secret a console port of its own, bound to the
vault's Channel. The profile port then carries the relay's address, name
and trust anchor and no key. Headless enrollment sends the fields Home
sends, on the profile port, and takes the same path.
[Console ports](../sv/port.h) · [Roles](../apps/init.c) ·
[Profile record](../host/macos/profile.mjs)

`sys.ap` keeps the typed account key as a `derive` item and the Ed25519
seed it yields as a `sign` item, under pending names, and zeroes its copy.
The vault signs the login proof. Confirmation moves the pending items into
place. Cancel and a refused proof forget them. The account ID, display
label and email become one data item. `sys.ap` loses its `credential` root,
`decryptcredential`, `save`, the seed and unlock fields of its profile and
its use of `std.ap.sign`. The blob login proof and the ticket scope go
through `sign` and `derive`.
[Sign-in from Home](../ap/protocol.md#sign-in-from-home)

```mermaid
sequenceDiagram
    participant Home
    participant AP as sys.ap
    participant Vault as sys.vault
    participant Relay as Garden relay
    Home->>AP: Email, account key, attempt
    AP->>Vault: keep pending sign and derive items
    AP->>Relay: SignIn
    Relay-->>AP: Fresh challenge
    AP->>Vault: sign pending, transcript
    Vault-->>AP: Signature
    AP->>Relay: Signed proof
    Relay-->>AP: SignedIn
    AP-->>Home: Offer for this attempt
    Home->>AP: Confirm current attempt
    AP->>Vault: move pending into place
    AP-->>Home: Display identity
```

**Accept** a sign-in from Home that survives an offline reboot, and the
two-account AP transfer on both QUIC providers. The fixture account key
and email appear nowhere in the disk image. The `sys.ap` binary links no
signing code. Where the inspector can read a cell's memory, the AP cell's
holds no account key after the proof. A `get` of a key item's name returns
absent, and a stored row whose kind byte is flipped fails to open. Cancel
and a refused sign-in leave the earlier credential in use. With a wrong
device secret the vault stays locked, Home opens signed out and a confirmed
sign-in replaces the unreadable items. Cut power on either side of the
move and find the old credential or the new one. End the vault cell while
the AP cell runs and lose no item. Record the signing round trip beside
today's in-cell signature.
[AP fixture](../tools/sharing/test-ap.py) · [Guest AP client](../ap/guest.md)

## 2. Keep the Mac's device secret in the Keychain

Garden.app creates the device secret as a Keychain item that stays on this
Mac and that only the app's signing identity reads. An existing
`~/.garden/account.unlock` is imported once and removed. Development
instances keep their file.
[Runner's unlock key](../host/macos/account.swift) · [Runner](vzrun.md)

**Accept** a fresh profile with no unlock file. Copy `~/.garden` to another
user or Mac and find the vault locked and Home signed out. A process
outside the app that runs as the same user cannot read the item without a
prompt. An updated, notarized Garden.app still unlocks the profile.

## 3. Give a second cell a compartment

A start that asks for `vault`, as one asks for `clipboard`, gives the
program its compartment Channel, and `std.vault.open` finds it. Bound the
clients init admits and each compartment's items and bytes. Deleting a
label's stored data removes its compartment, so no item outlives its app.

**Accept** a fixture cell that stores a data item and a key item and uses
both after reboot. A second fixture under another label finds neither,
under the same names. A new build under the first label finds both. A
compartment at its limit returns Full and keeps what it has. Ending a
client frees its place for the next.

## 4. Unlock with a password on hardware

Add Argon2id and BLAKE2b in G with the RFC 9106 vectors. Measure the hash
on a Pi 5 and record the chosen cost in the slot. Home sets, changes and
removes the password over a Channel only it holds, and asks for it at
boot when a password slot exists. Until then the vault is locked and Home
is signed out. The vault delays repeated wrong attempts.

Without a password, hardware has no device secret in this step, and the
slot key is stored beside the vault. That protects nothing at rest, and
Home says so. This is debt. The cure is a device secret the disk does not
hold. On a Pi 5 that is a device key in OTP, a one-time write to the
person's board that needs their consent. Without secure boot any system
booted on the board can read it, so it stops a stolen disk and not a
stolen board. On a board with a TPM 2.0 the kernel's trusted keys can seal
it. Confirm the firmware interface on a Pi and cite it in the code.
[Raspberry Pi OTP](https://pip-assets.raspberrypi.com/categories/1260-security/documents/RP-003611-WP-2-Using%20the%20One-time%20programmable%20memory%20on%20Raspberry%20Pi%20single%20board%20computers.pdf) ·
[Raspberry Pi secure boot provisioner](https://www.raspberrypi.com/documentation/security/secure-boot-provisioner.html)

**Accept** on a Pi 5 a wrong password that leaves the vault locked and a
right one that signs Home in offline. Changing the password leaves every
item's bytes as they were. Cut power during the change and unlock with the
old password or the new one. Remove the password and boot without a
prompt.

## 5. Add the account tier and sync

Items sync across an account's instances unless marked local. A local item
is sealed under the instance key and stays in the vault's local root. A
synced item is sealed under the account tier key and stored as a ciphertext
row in a tree store, which the replicator carries without a key. The
account tier key is derived from the account key, so every signed-in
instance reaches it and the relay, which holds a public verifier, does
not. The account key is therefore always local. Init names the item that
is the account key in the vault's boot message. Sign-out drops the tier
key and removes the synced rows from this instance. Rows merge as other
tree stores do, the last writer winning by row.

This step needs an account's instances to sync at all. Today the
replicator pairs two instances by a socket on one Mac and knows no account.
Deriving the tier key means a changed account key reseals every synced
item. That is debt, and a wrapped random tier key is the cure.
[Replicator](kvr.md#3-the-replicator) ·
[Replicated data](concurrency.md#51-replicated-data-the-playbit-way-primary) ·
[Account authority checks](../ap/protocol.md#sign-in-from-home)

**Accept** two instances signed in to one account. An item put on one is
read on the other after sync, and a key item kept on one signs on the
other. A local item never leaves its instance. The relay and the link
between the instances carry no plaintext, name or key. A third instance
signed in to another account receives rows it cannot open. Edit one item
on both instances offline and find the same value on both after sync.
After sign-out an instance holds no synced row and cannot open a saved
copy of one.

## After the account tier

- **Narrowed Channels.** A cell hands another cell a Channel limited to
  one item and one operation, such as signing with one key.
- **Presence.** An item that needs the person's confirmation before each
  use, asked on a path the requesting cell does not draw.
- **Encrypted filesystem keys.** Filesystem membership keys are items.
  [Encrypted sharing](file_system_plan.md#7-share-an-encrypted-filesystem-between-accounts)

## What the vault does not protect

- A host that controls the VM, a changed `sv` or init, or the kernel.
- The vault cell's memory while it runs, which holds the instance key.
- A client that is compromised while it runs. It can use its key items and
  read its data items for as long as it runs. It cannot take a key away.
- An old copy of a row or of the whole disk written back. Nothing counts
  generations outside the disk.
- Hardware without a password, until a device secret exists (step 4).
- An offline guess at a weak password by someone holding the disk.
- Every synced secret from someone who has the account key (step 5).

## Open choices

Decided: a vault cell that seals items, an optional password on hardware,
no secure boot requirement, and an account tier that syncs, with items
that can be marked local and an account key that always is. The choices
below are this plan's proposals and wait for a decision.

1. **The password's role.** This plan wraps a random instance key under the
   hashed password. Using the hash as the instance key is less code and
   reseals every item on a password change.
2. **Existing signed-in profiles.** Step 1 retires the credential root the
   [stored-data contract](store.md#a-persistent-roots-object) names. Signing
   in again loses no data and is the least code. Importing the old record
   keeps its reader in `sys.ap` for one release.
3. **The default for a new item.** This plan syncs an item unless it is
   marked local. Apple's default is the reverse.
4. **A second factor for a new instance.** With the account key as the only
   factor, a stolen key opens the account tier. Approval from an instance
   already signed in is the usual cure.
5. **The account authority's custody.** The relay checks a proof against
   a public key. If the authority that issued the account also keeps the
   16-byte account secret, its operator can open the account tier. This
   repository does not say whether it does.
6. **Hardware without a password.** Step 4 stores the slot key on the disk.
   Refusing to keep secrets there is the alternative.
