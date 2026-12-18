# Music Box on a Garden without a compiler

Run the [G4 two-installation experiment](../../docs/sharing_plan.md#two-installation-experiment)
on an Apple silicon Mac with the [normal build dependencies](../../docs/running.md#build-dependencies).
From the repository root run

```sh
gmake
python3 -u tools/share-study/exercise.py
```

The script creates and removes three temporary 512 MiB disks. A builds
Music Box. A separate Garden retains public blobs. B starts with an empty
binary cache and a small local launcher. All VMs run offscreen with the
network disabled. See the [transfer measurements](../../docs/measurements/shared-prepared.md).

```mermaid
sequenceDiagram
    participant A as Garden A
    participant S as Garden blob store
    participant O as Test operator
    participant B as Garden B
    A->>S: Missing executables, then checked inventory
    A->>O: Reviewed request and exact result
    Note over A: Powered off before retrieval
    O->>B: List cached digests
    S->>O: Inventory and missing bodies by Blob ID
    O->>B: Push and pin candidate dependencies
    B->>B: Open the approved Program in a disposable VM
    O->>B: Move local music pin on success
    B->>B: Play 440 and collect
    Note over S: Powered off
    B->>B: Reboot and export 440 × 2 for the first time
```

## Which parts are fixtures?

- **Preparation.** The app uses an ordinary typed entry and named worker.
  Player and exporter each start tone. Only exporter starts gain. The root
  declares the checkout's Bedrock and accepts a ready Channel so A can use
  `garden stage` to enumerate the checked closure and run it locally.
  The operator reads the existing trial listing, exports each G executable
  with `src build` and checks its digest against that list. A different
  cache answer would stop the run. There is no portable export by result yet.
- **Approval.** The Python caller stands in for a trusted handoff. It
  explicitly chooses one result for a request. Both are Python values
  in one process. The request fixes `player.main`, H, P, startup type,
  aarch64 ISA, embedded runtime and the checkout's default build recipe
  and toolchain. The owner approves the exact inventory digest and ordered
  lengths too. The public provider has no say in that decision. There is
  no proof that untrusted builders compiled the source they claim.
- **Transfer.** The CLI bridges the two agent sockets. Only public test
  bytes go through `blob put` and `blob read`. The existing 1,280-byte
  v4 trial listing is one of those blobs, used as a convenient list of
  checked P → B pairs and direct masks. B never writes it into a boot slot or follows its
  foundation fields. B already has the runtime. This fixture has no assets
  or native leaves. Source, build cache authorizations and personal data
  stay local.
- **Retention.** The operator uses ordinary `binaries`, `push`, `pin`
  and `collect`. It keeps one temporary pin per executable until the
  choice moves. The test interrupts between whole blobs, halts B and
  keeps the verified inventory in the requesting process for resume.
  Clean halts commit pin changes. This tests neither interrupted byte
  ranges nor crash durability. A production owner needs a durable
  reference to the whole result and collection through that reference.
- **Local admission.** B's cache-management image has a gateway and
  init. Its check and launch images have only the cell launcher, Bedrock
  and the G first cell. None has Source, a compiler endpoint, an SDK or
  a shared directory. The test-only [pin adapter](pin.c) resolves the
  first cache read through the local candidate or music pin. The
  [G caller](receiver.g) reuses the checked cache reader and
  `sys.bootstrap.install`. A failed check releases the temporary Images.
  The separate start reopens a Program and supplies its own label,
  Spaces, 64 MiB budget and reply Channel. Ordinary start still decides
  resource admission. A checked Program cannot guarantee a future start.

## What could go away?

Expose the checked selection that staging already made to a local
holder. That would remove the trial slot, fake system declaration,
repeated builds for export and boot-specific fields from this path.
The next useful test is to export that selection by its existing
digests even after A's build cache changes. A local retained reference
readable by the launcher would replace the pin adapter and individual
pins. The extra management boots and CLI bridge are test scaffolding.
A recipient given the choice directly can skip discovery, local
compilation and a shared build index. Keep H for independent source
review and rebuilding, which require their own source retention.
