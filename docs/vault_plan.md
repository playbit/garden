# Implementing the Garden vault

The vault keeps what a copy of an instance's disk must not reveal. Its
cell, the account key's custody and a sign-in through it are built. The
steps below are what is left: the Mac's Keychain, compartments for other
cells, a password on hardware and items that sync across an account.
Remove this plan with its last step, after moving what is then true into
the permanent documents.
[The vault as built](vault.md) · [Accounts milestone](project.md#6-milestones-after-m0)

## Sequence

```mermaid
flowchart LR
    A["Vault cell and the account key · built"] --> B["2 · Mac Keychain"]
    A --> C["3 · A second cell's compartment"]
    A --> D["4 · Password on hardware"]
    C --> E["5 · Account tier and sync"]
```

`sv`, init, the kernel and the host stay in the trust set. Step 3 changes
cell authority. Flag it for review.

## Owed by what is built

The AP client claims a sign-in's key slot when it hears of the attempt,
which is after the key's deposit. A read of the vault between the two, at
a tool's profile record or a new Home's start, forgets that key. The
attempt then finds none, and a right key is refused once. Nothing is
stored and the next attempt works. This is debt. The cure is one more
word to the AP client before the deposit, naming the slot, from Home on
its account Channel and from a tool on the profile socket, so that the
claim comes first.
[Claims](vault.md#the-account-key-and-the-garden-ap-client)

## Keys to come

- **Password.** Optional. Argon2id stretches it with a salt and
  parameters the slot records. The hash wraps the instance key and seals
  no item. Where a device secret exists, the slot key mixes both, so a
  guess needs the device as well as the disk.
- **Account tier key.** Derived from the account key, for items a cell
  marks for the account (step 5).

```mermaid
flowchart TB
    D["Device secret"] --> W["Slot key"]
    P["Password through Argon2id"] -.->|when one is set| W
    W -->|unwraps| K["Instance key"]
    Y["Account key · a local item"] -.->|step 5| T["Account tier key"]
    T --> F["Synced item key"]
```

| Host | Where the device secret will live | Step |
| --- | --- | --- |
| Garden.app on a Mac | A Keychain item only the signed app can read | 2 |
| Development instance on a Mac | A mode-0600 file, as today. A rebuilt tool is a new code identity to the Keychain. | — |
| Hardware | None at first. A password protects the vault, or nothing does. | 4 |
| Browser tab | Not designed. The web host keeps no store between loads. | — |

[Argon2 specification](https://www.rfc-editor.org/rfc/rfc9106.html) ·
[Web host](web.md)

iOS reaches the vault's rule by another road. Its keychain service looks
up the caller's signed access groups on every request. Garden's Channel is
the identity, so nothing is looked up. Sharing an item with another cell
is handing it a narrower Channel, which waits for a caller.
[Apple Platform Security](https://support.apple.com/guide/security/welcome/web)

For large data a cell derives a key and seals in its own store.
Encrypting whole spaces in `sv` waits for a caller that needs it, since
the plaintext would sit in the cell's memory either way.

## 2. Keep the Mac's device secret in the Keychain

Garden.app creates the device secret as a Keychain item that stays on this
Mac and that only the app's signing identity reads. Nothing imports an
existing `~/.garden/account.unlock`. A profile made before this step opens
locked, and a reset from Home starts a new vault. Development instances
keep their file.
[Runner's device secret](../host/macos/account.swift) · [Runner](vzrun.md)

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
removes the password over its control Channel, and asks for it at boot
when a password slot exists. Until then the vault is locked and Home is
signed out. The vault delays repeated wrong attempts. A person who has
forgotten the password resets the vault.

The hashed password wraps the instance key, so a change rewrites one slot
and keeps the key. An old password therefore still opens an earlier copy
of the header, and with it every item kept since. This is debt. The cure
is an operation that makes a new instance key and reseals every local
item.

Without a password, hardware has no device secret in this step, and the
slot key is stored beside the vault, so a restart needs no one at the
keyboard. That protects nothing at rest. The disk of such a board yields
the account key. Home says so when the person signs in, which is when the
key reaches the disk. This is debt. The cure is a device secret the disk
does not hold. On a Pi 5 that is a device key in OTP, a one-time write to
the person's board that needs their consent. Without secure boot any
system booted on the board can read it, so it stops a stolen disk and not
a stolen board. On a board with a TPM 2.0 the kernel's trusted keys can
seal it. Confirm the firmware interface on a Pi and cite it in the code.
[Raspberry Pi OTP](https://pip-assets.raspberrypi.com/categories/1260-security/documents/RP-003611-WP-2-Using%20the%20One-time%20programmable%20memory%20on%20Raspberry%20Pi%20single%20board%20computers.pdf) ·
[Raspberry Pi secure boot provisioner](https://www.raspberrypi.com/documentation/security/secure-boot-provisioner.html)

**Accept** on a Pi 5 a wrong password that leaves the vault locked and a
right one that signs Home in offline. Changing the password leaves every
item's bytes as they were. Cut power during the change and unlock with the
old password or the new one. Remove the password and boot without a
prompt. Sign in with no password set and find Home's notice that the disk
holds the account key unprotected.

## 5. Add the account tier and sync

An item is local unless its cell marks it for the account. `put` and `keep`
gain that mark in this step. A local item is sealed under the instance key
and stays in the vault's local root. A marked item is sealed under the
account tier key and stored as a ciphertext row in a tree store, which the
replicator carries without a key. With no account signed in, the vault
refuses the mark. Rows merge as other tree stores do, the last writer
winning by row. Sign-out drops the tier key and discards this instance's
replica of that store whole. It deletes no row, since a deletion is a
tombstone the replicator would carry to every instance.

The account tier key is derived from the account key, so every signed-in
instance computes the same key without a message. The relay holds a public
verifier and cannot. The account's compartment is therefore always local,
and the vault refuses the mark there. The AP cell names the account key in
use when a sign-in is confirmed and at each start, and only a key Home
deposited qualifies. The derivation uses a salt the vault refuses from a
client, so neither `derive` nor `expand` reaches the tier key.

The account key is the only factor. Signing in on a new instance opens the
account's items, and so does a stolen account key. This step therefore
requires an account authority that keeps a public verifier and nothing
from which the account key or the tier key follows. Confirm that before
building the step. A person who loses the account key while no instance is
signed in loses the account's items.

This step needs an account's instances to sync at all. Today the
replicator pairs two instances by a socket on one Mac and knows no account.
Deriving the tier key means a changed account key reseals every synced
item. That is debt, and a wrapped random tier key is the cure.
[Replicator](kvr.md#3-the-replicator) ·
[Replicated data](concurrency.md#51-replicated-data-the-playbit-way-primary) ·
[Account authority checks](../ap/protocol.md#sign-in-from-home)

**Accept** two instances signed in to one account. An item put with the
mark on one is read on the other after sync, and a key item kept with it
on one signs on the other. An item without the mark never leaves its
instance. The vault refuses the mark in the account's compartment, and in
any compartment while signed out. An `expand` with the tier's salt is
refused, and a `derive` over it gives a key that opens no synced row. Sign
out on one instance and read every synced item on the other. Nothing the
account authority stores for the account opens a synced row. The relay and
the link between the instances carry no plaintext, name or key. A third
instance signed in to another account receives rows it cannot open. Edit
one item on both instances offline and find the same value on both after
sync. After sign-out an instance holds no synced row and cannot open a
saved copy of one.

## After the account tier

- **Approval of a new instance.** An instance already signed in admits a
  new one after the person confirms there, so a stolen account key opens
  nothing by itself. It brings a random tier key wrapped for each
  instance, a rule for two instances that each make one, and an answer for
  a person who has lost every instance.
- **Narrowed Channels.** A cell hands another cell a Channel limited to
  one item and one operation, such as signing with one key.
- **Presence.** An item that needs the person's confirmation before each
  use, asked on a path the requesting cell does not draw.
- **Encrypted filesystem keys.** Filesystem membership keys are items.
  [Encrypted sharing](file_system_plan.md#7-share-an-encrypted-filesystem-between-accounts)

## What the later steps will not protect

[What the vault does not protect today](vault.md#what-the-vault-does-not-protect)
stays true. The steps add these.

- Hardware without a password, until a device secret exists (step 4).
- An offline guess at a weak password by someone holding the disk.
- Items kept after a password change, from someone who has the old
  password and an earlier copy of the disk (step 4).
- Every synced secret from someone who has the account key (step 5).
- An account's items once its key is lost and no instance is signed in
  (step 5).
