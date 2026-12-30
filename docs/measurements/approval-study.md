# 2026-12-29, G4, what vouches for a selection after a restart

Third study of [Making build results disposable](../source_plan.md#making-build-results-disposable).
[Reproduce it](../../tools/approval-study/README.md). The base is `030991f26`.
Production code is unchanged.

**Keep the dedicated key. Let it vouch for the selection the owner chose,
in place of three compiler rows.** That is stricter than today, survives an
empty compiler cache and adds no credential, database or commit. An expected
digest outside the store can replace the key only with a second durable
record and an update protocol on every target. It is worth that where the
owner must detect an old disk and already keeps such a record, as a hosted
control plane could.

[Usual Garden VM](README.md#the-usual-machine) on an M5 Max, macOS 27.2,
16 KiB host pages, Linux 7.3.3 with 4 KiB pages, no nesting, 512 MiB
disposable stores, three guests at a time under heavy load from other work.

## One example

I edit my desktop from A to B, choose B and restart. Init gives B's gateway
the management endpoint. Something must tell init that B is what I chose.

```mermaid
flowchart LR
    Stage["Owner stages<br/>a source hash"] --> Init
    Choose["Owner chooses<br/>the exact build B"] --> Init
    Init -->|"slot B with its prepared tag,<br/>then current with its chosen tag,<br/>one commit each"| Store[("Store")]
    Host["Key held by<br/>the boot owner"] -->|each verified boot| Init
    Store -->|"slot, bytes, tags"| Init
    Init -->|chosen| Full["Gateway, clipboard, vault"]
    Init -->|not chosen| Local["Local desktop,<br/>files intact"]
```

Staging names a source hash. `choose` names the exact build. `activate`
names a source hash and takes the first of trial, good and current that has
it. So init writes a *prepared* tag when it stages and a *chosen* tag when
the owner asks for `choose` or `activate`. With the key, both refuse a
selection whose prepared tag fails. Only the refusal of `choose` was booted.
Recovery and a return install an earlier choice and write no tag.

Each tag is 32 bytes of HMAC-SHA-256 under the existing installation key. It
covers its kind, the installation ID, the slot's binding and the three
service codes the image permits. The binding covers Bedrock, init, every
ordered P and B, the catalog and the child edges. Current and good need the
chosen tag. An explicit trial needs the prepared one, since the boot line
names it.

## Who decides, and what remembers it

| | Build rows, today | Tags under the key | Digest held by the runner |
|---|---|---|---|
| Covers | P, T and B of the gateway, clipboard and vault | The whole selection and its three services | The same |
| Written by | Init, at each compile | Init, at stage and choice | The boot owner, told by init |
| Changed by | Whoever has the key and the store | The same | Whoever writes the runner's record |
| Lost with | The key, the compiler cache or a new T | The key, or the entry | The runner's record |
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
"All" is gateway, clipboard and vault. The test asked the gateway for its
slots or cells. For the clipboard and vault it read init's decision. The
test also supplied the runner's digest.

| Case | Build rows | Prepared tag only | Prepared and chosen tags | Runner holds B and A |
|---|---|---|---|---|
| Confirmed B | all | all | all | all |
| Compiler rows deleted | **none** | all | all | all |
| One child's bytes changed, same P | **all** | none | none | none |
| One child edge added | **all** | none | none | none |
| Gateway's bytes changed, same P | clipboard | none | none | none |
| C staged, then moved to current by editing | **all** | **all** | none | none |
| Older disk with A, same key | all | all | all | all |
| Disk copied without its key | none | none | none | **all** |

**Today's rows let a changed child through.** The changed desktop printed
its altered line, was confirmed and copied to good, while all three services
were granted. An unmodified init did the same for the child and the edge.
This needs write access to the stopped disk.

More cases with both tags:

| Case | Result |
|---|---|
| Chosen edit, first restart | B confirmed, all |
| Explicit trial of C | all, not promoted |
| Killed before confirmation, with and without compiler rows | B's second attempt, confirmed, all |
| Both attempts of B spent, with and without compiler rows | A from good, all |
| Authorized return, `system=previous`, with and without compiler rows | A confirmed. No services in that boot, all after the next restart |
| C chosen after its prepared tag was deleted | refused, B stays with all |
| Changed child, key present | two attempts without services, never good, then B with all |
| Changed child confirmed by a boot without the key, then a return | B, all after the next restart |
| Tags deleted | none |
| B's tags copied to a changed selection | none |
| Prepared tag of C stored as its chosen tag | none |
| Unkeyed digest in place of the tags | none |
| Gateway edited, staged and chosen by the owner | clipboard only. The image permits its own gateway |
| Disk without its key, then stage and activate again | none, then all under a new key, about 13 s with the compiles |
| Killed 0 to 120 ms after `choose`, 36 times in six runs | B or C, both seen, chosen tag present every time |
| Killed 100 to 1,000 ms into `stage`, 72 times in six runs | no slot and no tag, or both |

Apart from that recovery, no boot compiled anything, and every boot read back the
note written before the update. The kills are SIGKILL of the VM. They test
the order of commits. Writes already handed to the Mac survive them, so they
say nothing about a lost device flush.

The final patch passed all 73 cases in two runs. Four runs before it wrote
the chosen tag in every change of current, recovery included, and had no
case for a deleted prepared tag. Three of those passed all 72. The other
missed one, where Home was ready before the kill. The driver now repeats
that case. Earlier runs of a smaller table timed out on the trial and
fallback cases, because the probe asked for slots, which init answers only
on a confirmed current.

**A boot without the key cannot check a tag.** It gives no services, and it
confirms as it does today. The Mac runner gives the key only to command
lines it recognizes, so a typed `system=previous` is such a boot. Refusing
to confirm it would undo an authorized return if the next boot had no key
either. Init refuses promotion only when it has the key and the tag fails.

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

The record must keep the trial apart from current. The test told init only
of B and A, so C got nothing. A plain list that also held the staged C would
admit it as current.

The boots show why the order matters:

| Runner's record | Disk | Services |
|---|---|---|
| B and A | B staged, not yet chosen | all, for A |
| A only | B already chosen | **none**, B still confirmed itself |
| C and B | restored backup of A | **none** until told |

In three of the 72 stage kills init had announced the selection and the
store had not committed. The middle row turns a lost message into a desktop that
cannot be managed.

The digest needs no secret. It also does not tell a copied disk from the
original, since the installation ID is in the store.

## Four situations

- **Local edit.** Real boots, above.
- **Deployed Pi.** Simulated. Every case starts from a prepared disk and key
  moved to a new profile and started with no compile. That is the
  deployment procedure, on a Mac. The board was not used. A physical Pi 5
  has started prepared selections with its key, under today's rows, in the
  unmerged [#989](https://github.com/playbit/garden/pull/989).
- **Keyless hosted worker.** A real Garden on the Mac took `tests/hello`
  by push and ran it by the hash of its bytes. Its store then had no build
  row and no tag. A worker has no durable choice to approve. The
  person or service that sends the hash decides. [#995](https://github.com/playbit/garden/pull/995),
  also unmerged, ran one in a Nitro Sandbox on Graviton.
- **Hosted installation.** Simulated, by the same move as the Pi. The control
  plane would hold the key and give it to each new VM with the volume. Not
  run on a hosted machine.

## Size and time

One disk with A, B and C had 16 compiler rows, 3,692 bytes of keys and
values. Three prepared and two chosen tags take 325 bytes. Neither includes
KV pages. 205 boots spent a median 24 µs reading three rows and 13 µs
reading one tag. The slowest took ten times longer or more, so read these as
"both small".

## Limits

- The tags detect no replay. A disk from last month with the same key
  starts what was approved last month. So do today's rows.
- An editor of the disk can choose among selections the owner once chose.
- A copy of the whole profile is the same installation.
- A boot without the key confirms a changed selection, which replaces good.
  The one it replaced stays reachable as previous.
- Falling back to B relies on an intact good slot. An editor of the disk can
  change good as well. The desktop then stays changed, without services.
- Panel recovery on the Pi copies good to current by itself. The Mac cannot
  start it, so that path was read and not run. It writes no tag.
- After a choice whose commit failed, its tag stays in the cache and a later
  commit can keep it. Production should remove it.
- The study keeps old tags. Production should drop those no slot names.
- A changed image with other service codes was not tried. The statement names
  them, so it would need a new choice, as today's exact code check needs
  a new selection.
- The packaged roots, the Pi's banks and a shared store were not covered.
- Collection still reads the rows. That is the second study.

## Recommendation

1. Keep the key and its delivery on each target. #989 proposes to separate
   it from the compiler.
2. In a change of its own, with human review of the authority it moves:
   init tags a selection when it prepares it and when the owner chooses it,
   and admits the three services by the chosen tag. With the key present it
   promotes no selection that fails the check. Then no admission depends on
   a row.
3. Keep the rows until the collection and restart studies are done. Their
   tags can go with their last durable reader.
4. Add no digest outside the store now. Reconsider it for hosted
   installations if detecting an old volume becomes a requirement.
