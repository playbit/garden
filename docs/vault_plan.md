# Implementing the Garden vault

The vault keeps what a copy of an instance's disk must not reveal. Its
cell, account-key custody, sign-in, Mac Keychain storage and ordinary
program compartments and account-marked items are built. Hardware
unlock and offline Space credentials remain.
Remove this plan with its last step, after moving what is then true into
the permanent documents.
[The vault as built](vault.md) · [Accounts milestone](project.md#6-milestones-after-m0)

## Sequence

```mermaid
flowchart LR
    A["Vault cell and the account key · built"] --> B["Mac Keychain · built"]
    A --> C["Program compartments · built"]
    A --> D["4 · Password on hardware"]
    C --> E["5 · Account tier and sync · built"]
    C --> F["Offline Space credentials"]
```

Bedrock, init, the Linux kernel and the host stay in the trust set.

## Offline Space credentials

For [offline founding](file_system_plan.md#offline-founding), use the
existing instance-local filesystem compartment and [membership key
roles](vault.md#filesystem-membership-keys). Let the archive reservation
and creation nonce name the local slots before the Space ID exists.
Resume the same prepared keys after a cut. Keep the binding to the
selected slots across restart. A second archive or enrollment needs
its own credentials. Neither the reservation nor the device unlock
secret is a public identity.

For new mounts bind a file session to the unlocked compartment, its
enrollment and current policy. Preserve the revision checks around
credential selection and recheck before publication. Replace the
dependency on the active Playbit login. Lock, removal or key replacement
must stop stale sessions. Account sign-out still retires account items.
Check that a local mount survives account switching without handing
its sessions to another user. Existing account-bound mounts retain
their documented checks.

Prove [planned signer replacement](spaces.md#replacing-the-signer)
first. Separately specify authority for recovery after signer loss,
how to recover decryption keys and where to obtain a fresh trusted
checkpoint. Test restoration on a blank device with the founder gone,
with missing bytes and with only a provider account reset. Keep
ordinary writer devices free of the membership signing secret.

## Owed by what is built

The AP client claims a sign-in's key slot when it hears of the attempt,
which is after the key's deposit. A read of the vault between the two, at
a tool's profile record or a new Home's start, forgets that key. The
attempt then finds none, and a right key is refused once. Nothing is
stored and the next attempt works. This is debt. The cure is one more
word to the AP client before the deposit, naming the slot, from Home on
its account Channel and from a tool through the development agent, so that the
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
    Y["Account key · a local item"] --> T["Account tier key"]
    T --> F["Synced item key"]
```

| Host | Where the device secret lives | Step |
| --- | --- | --- |
| Garden.app on a Mac | A device-only Keychain item in the signed app’s private access group | Built |
| Development instance on a Mac | A mode-0600 file, as today. A rebuilt tool is a new code identity to the Keychain. | — |
| Hardware | None at first. A password unlocks the vault. A public display can run while locked. | 4 |
| Browser tab | Not designed. The web host keeps no store between loads. | — |

[Argon2 specification](https://www.rfc-editor.org/rfc/rfc9106.html) ·
[Web host](web.md)

iOS reaches the vault's rule by another road. Its keychain service looks
up the caller's signed access groups on every request. Garden's Channel is
the identity, so nothing is looked up. Sharing an item with another cell
is handing it a narrower Channel, which waits for a caller.
[Apple Platform Security](https://support.apple.com/guide/security/welcome/web)

For large data a cell derives a key and seals in its own store.
Encrypting whole spaces in Bedrock waits for a caller that needs it, since
the plaintext would sit in the cell's memory either way.

## 2. Mac Keychain (built)

The signed app creates a device-only item when the Keychain reports
that the item is missing. An old file-backed standalone profile opens
locked until the person resets it in Home. Development instances keep
their file. [Unlocking](vault.md#unlocking) · [Signing Garden.app](vzrun.md#9-gardenapp-by-itself)

**Accept** a fresh profile with no unlock file. Copy `~/.garden` to another
user or Mac and find the vault locked and Home signed out. A process
outside the app that runs as the same user cannot read the item without a
prompt. An updated, notarized Garden.app still unlocks the profile.

## 4. Unlock with a password on hardware

At interactive hardware setup ask for an installation password through
trusted setup UI. Generate a fresh [instance key](vault.md#keys) and a
separate random signing key pair for machine identity. Keep the private
key in the vault. Two installations from the same medium with the same
password must have different identities. A password change leaves the
public key unchanged. Keep credentials off distributable media.

Add Argon2id and BLAKE2b in G with the [RFC 9106](https://www.rfc-editor.org/rfc/rfc9106.html)
vectors. Measure on a Pi 5 and record the salt and cost in the slot.
Keep password entry under the trusted owner's control across root changes.
Delay repeated wrong attempts. A forgotten password may require vault
reset and reenrollment. An unattended [map](machines_plan.md#deploy-a-facility-map)
can display public local data while locked. Require a separate protected
unlock method for unattended access to secrets.

The hashed password wraps the instance key, so a change rewrites one slot
and keeps the key. An old password therefore still opens an earlier copy
of the header, and with it every item kept since. This is debt. The cure
is an operation that makes a new instance key and reseals every local
item.

Without a password or device secret, leave protected items locked.
Never write an unlock key beside the vault to make a restart unattended.
One option on a Pi 5 is a device key in OTP, a one-time write to
the person's board that needs their consent. Without secure boot any
system booted on the board can read it, so it stops a stolen disk and not
a stolen board. On a board with a TPM 2.0 the kernel's trusted keys can
seal it. Confirm the firmware interface on a Pi and cite it in the code.
[Raspberry Pi OTP](https://pip-assets.raspberrypi.com/categories/1260-security/documents/RP-003611-WP-2-Using%20the%20One-time%20programmable%20memory%20on%20Raspberry%20Pi%20single%20board%20computers.pdf) ·
[Raspberry Pi secure boot provisioner](https://www.raspberrypi.com/documentation/security/secure-boot-provisioner.html)

**Accept** on a Pi 5 a wrong password that leaves the vault locked and a
right one that signs Home in offline. Changing the password leaves every
item's bytes as they were. Cut power during the change and unlock with the
old password or the new one. Require another working unlock method
before removing the last password slot on a populated vault. Boot a
public display without a prompt and verify protected items stay locked.

## 5. Add the account tier and sync

**Verified 2026-12-02 for ordinary Playbit accounts.** Programs opt in with
`std.vault.putaccount` and `keepaccount`. Existing `put` and `keep` store
items on the instance. Sign-out retires the selected replica as a whole.
[Account items and storage format](vault.md#account-items)

| Step 5 acceptance | Evidence |
| --- | --- |
| Same-account read and signing, with local-only data isolated | A wrote data and a signing key through an ordinary program grant. B read the marked data, signed a challenge verified with the original Ed25519 public key and returned Absent for the unmarked item. |
| Authority, relay and link confidentiality | Production authority owner Rasmus Andersson confirmed on 2026-12-02 that retained material cannot open credential backups, reconstruct the account key or derive the tier key. An independent decoder opened the disposable AP transport, inspected the opaque KVTS keys and sealed values, then authenticated both rows with the fixture account key. |
| Mark and derivation restrictions | The owner guest refused a mark while signed out and in the AP compartment. A client-kept key could not select a tier. The reserved expand salt and its zero-padded encoding were refused. The output of public derive over the salt failed row authentication. |
| Another account | C signed into Bob’s account. Its vault failed to authenticate Alice’s captured row under the same program label. |
| Offline conflict | A and B wrote different values to one name with the relay down. Both reopened their own disks, reconnected and read the later edit. |
| Sign-out | Home signed A out offline on a staged root. After reboot A retained its local item and could neither read the marked value nor sign. B still read both data items and signed. A fresh sign-in on A pulled B’s surviving edit. The owner fixture checked the old child ID no longer opened, the credential and tier key were gone, and a saved row failed authentication. |

[Three-guest acceptance harness](../tools/sharing/test-vault-account.py) ·
[Independent capture check](../tools/sharing/check-vault-row.mjs) ·
[Owner fixture](../tests/fixtures/vault-account/owner.g) ·
[Production custody decision](sharing.md#production-authority-review)

**Account-key rotation** remains a separate design decision. Production
accounts currently have no rotation procedure. Changing the account key
would require resealing these rows or introducing a wrapped random tier key.
[Account-key rotation](sharing.md#account-key-rotation)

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

- Data outside the vault, including files used by a locked public display.
- An offline guess at a weak password by someone holding the disk.
- Items kept after a password change, from someone who has the old
  password and an earlier copy of the disk (step 4).
- Every synced secret from someone who has the account key (step 5).
- An account's items once its key is lost and no instance is signed in
  (step 5).
