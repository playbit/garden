# 2026-12-29, G4, what vouches for a selection after a restart

Third study of [Making build results disposable](../source_plan.md#making-build-results-disposable).
[Reproduce it](../../tools/approval-study/README.md). The base is `030991f26`.
Production code is unchanged.

**Keep the dedicated key. Let it vouch for the selection the owner approved,
in place of three compiler rows.** That is stricter than today, survives an
empty compiler cache and adds no credential, database or commit. An expected
digest outside the store can replace the key only with a second durable
record and an update protocol on every target. It is worth that where the
owner must detect an old disk and already keeps such a record, as a hosted
control plane could.

## One example

I edit my desktop from A to B, choose B and restart. Init gives B's gateway
the management endpoint. Something must tell init that B is what I chose.

```mermaid
flowchart LR
    Owner["Owner stages B<br/>with a reviewed condition"] --> Init
    Init -->|"slot B and its approval,<br/>one commit"| Store[("Store")]
    Host["Key held by<br/>the boot owner"] -->|each verified boot| Init
    Store -->|"slot, bytes, approval"| Init
    Init -->|approved| Full["Gateway, clipboard, vault"]
    Init -->|not approved| Local["Local desktop,<br/>files intact"]
```

The approval is 32 bytes of HMAC-SHA-256 under the existing installation
key. It covers a domain, the installation ID, the slot's binding and the
three service codes the image permits. The binding already covers Bedrock,
init, every ordered P and B, the catalog and the child edges.

## Who decides, and what remembers it

| | Build rows, today | Approval under the key | Digest held by the runner |
|---|---|---|---|
| Covers | P, T and B of the gateway, clipboard and vault | The whole selection and its three services | The same |
| Written by | Init, at each compile | Init, at stage | The boot owner, told by init |
| Changed by | Whoever has the key and the store | The same | Whoever writes the runner's record |
| Lost with | The compiler cache, or a new T | The key, or the entry | The runner's record |
| Second durable record | No | No | Yes |
| New commit protocol | No | No | Yes |
| Detects an older genuine disk | No | No | Yes, past the choices it still holds |

The slot's own binding is a digest beside an editable selection. Every
change below recomputes it, and Bedrock and init accept the slot.

On the Mac and the Pi the key lies next to the disk. Someone who can write
that directory can take the key or edit a digest kept there. Either one
protects a store that travels without it: a copy, a restore, or a hosted
volume whose key is held elsewhere.

## Results

Each row is a real boot of a fresh clone, on a Mac. The disks come from a
real desktop that was edited, staged, chosen, restarted and confirmed.
"All" is gateway, clipboard and vault, checked by asking the gateway for the
slots or cells. The runner's digest was given by the test.

| Case | Build rows | Approval | Runner holds B and A |
|---|---|---|---|
| Confirmed B | all | all | all |
| Compiler rows deleted | **none** | all | all |
| One child's bytes changed, same P | **all** | none | none |
| One child edge added | **all** | none | none |
| Gateway's bytes changed, same P | clipboard | none | none |
| Older disk with A, same key | all | all | all |
| C staged, then moved to current by editing | all | all | none |
| Disk copied without its key | none | none | **all** |

**Today's rows let a changed child through.** The changed desktop printed
its altered line, was confirmed and copied to good, while all three services
were granted. An unmodified init did the same for the child and the edge.
This needs write access to the stopped disk.

More cases under the approval:

| Case | Result |
|---|---|
| Chosen edit, first restart | B confirmed, all |
| Explicit trial of C | all, not promoted |
| Power cut before confirmation | B's second attempt, confirmed, all |
| Both attempts of B spent | A from good, all |
| Authorized return, `system=previous` | A confirmed. No services in that boot, all after the next restart |
| The same without compiler rows | the same |
| Approval deleted | none |
| Approval of B copied to a changed selection | none |
| Unkeyed digest in place of the approval | none |
| Return after a changed child was confirmed | B, all after the next restart |
| Gateway edited, staged and chosen by the owner | clipboard only. The image permits its own gateway |
| Disk without its key, then stage and activate again | none, then all under a new key, about 12 s with the compiles |
| Cuts 0 to 120 ms after `choose`, 24 in four runs | B or C, both seen, approved every time |
| Cuts 100 to 1,000 ms into `stage`, 48 in four runs | no slot and no approval, or both |

No boot compiled anything to start a selection, and every boot read back the
note written before the update.

A return typed as `system=previous` has no services because the Mac runner
gives the key only to command lines it recognizes, today as well.

## What a digest outside the store costs

The test played the runner. It remembered each statement that init printed.
A real one needs:

- a record per installation holding current, good, previous and trial, with
  atomic replacement: a file on the Mac, a file on the Pi's SD card that
  Bedrock can write, a row in a hosted control plane
- a message from init to its owner, and an answer, before a stage commits
- an order. Add the new digest, commit the store, then remove the old one.
  Compare the two again after a crash
- a way to approve a restore.

The boots show why the order matters:

| Runner's record | Disk | Services |
|---|---|---|
| B and A | power lost before B was chosen | all, for A |
| A only | B already chosen | **none**, B still confirmed itself |
| C and B | restored backup of A | **none** until told |

In three of the 48 stage cuts init had announced the approval and the store
had not committed. The middle row turns a lost message into a desktop that
cannot be managed.

The digest needs no secret. It also does not tell a copied disk from the
original, since the installation ID is in the store.

## Four situations

- **Local edit.** Real boots, above.
- **Deployed Pi.** Simulated. Every case starts from a prepared disk and key
  moved to a new profile and started with no compile. That is the
  deployment procedure, on a Mac. The board was not used. A physical Pi 5
  has [started prepared selections with its key](https://github.com/playbit/garden/blob/claude/installation-grant/docs/measurements/pi5-installation-grant.md),
  under today's rows, in the unmerged #989.
- **Keyless hosted worker.** A real Garden on the Mac took `tests/hello`
  by push and ran it by the hash of its bytes. Its store then had no build
  row and no approval. A worker has no durable choice to approve. The
  person or service that sends the hash decides. #995 ran one in a Nitro
  Sandbox on Graviton.
- **Hosted installation.** Simulated, by the same move as the Pi. The control
  plane would hold the key and give it to each new VM with the volume. Not
  run on a hosted machine.

## Size and time

One disk with A, B and C had 16 compiler rows, 3,692 bytes of keys and
values. Their three approvals take 195 bytes. Neither includes KV pages.
On a Mac under heavy load, 77 boots spent a median 29 µs reading three rows
and 19 µs reading one approval. The spread was several times larger, so read
these as "both small".

## Limits

- The approval detects no replay. A disk from last month with the same key
  starts what was approved last month. So do today's rows.
- An editor of the disk can choose among approved selections.
- A copy of the whole profile is the same installation.
- A selection without approval still confirms itself and replaces good. The
  selection it replaced stays reachable as previous. A production change
  should refuse that promotion.
- The study keeps old approvals. Production should drop those no slot names.
- A changed image with other service codes was not tried. The statement names
  them, so it would need a new approval, as today's exact code check needs
  a new selection.
- The packaged roots, the Pi's banks and a shared store were not covered.
- Collection still reads the rows. That is the second study.

## Recommendation

1. Keep the key and its delivery on each target. #989 has already separated
   it from the compiler.
2. In a change of its own, with human review of the authority it moves:
   init approves at stage, admits the three services by that approval, and
   promotes no unapproved selection. Then no admission depends on a row.
3. Keep the rows until the collection and restart studies are done. Their
   tags can go with their last durable reader.
4. Add no digest outside the store now. Reconsider it for hosted
   installations if detecting an old volume becomes a requirement.
