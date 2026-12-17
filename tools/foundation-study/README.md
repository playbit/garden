# Can installed init select a G root?

**Yes, for two compatible Bedrocks with the same runtime, bootstrap, Source
and privileges.** Keep the existing boot reader for installed disks. On new
media start a verified first cell from the foundation and let it own the
choice. A successful root launch alone cannot confirm a foundation upgrade.

This is an isolated [G4 experiment](../../docs/source_plan.md#separating-the-root-from-the-foundation)
at [#406](https://github.com/playbit/garden/pull/406). See the
[measurements and failure cases](../../docs/measurements/foundation-root.md).

## Run on a Mac from the repository root

Use this branch with the normal
[build dependencies](../../docs/running.md#build-dependencies).

```sh
gmake
tools/foundation-study/run.sh
```

The script prints a fresh directory under `/private/tmp`. It exports the
pinned commit there, meters the original design, then edits and rebuilds
only the export. It leaves the export, logs, counters, images and disposable
profiles there for inspection. The final legacy check runs the checkout's
ordinary loader on a **copy** of the control. The VM tests run offscreen.
Only run the exported binaries on these disposable disks. The export has
no upgrade path and expects different boot contents.

## One example

```mermaid
flowchart LR
    M[Runner] -->|Select image B| B[Bedrock B]
    B -->|Installed init and boot writer| I[Trusted C init]
    I -->|Look up B and init digests| S[(Protected directory)]
    S -->|B selected binding| P[Immutable manifest for H]
    P -->|Exact executable and asset digests| K[(Local cache)]
    K -->|Verified bytes| I
    I -->|Commit attempt then send readiness writer| R[G root H]
    R -->|Start child and check 7| R
    R -->|Ready| I
    I -->|Confirm this launch in B only| S
    A[Foundation A] -->|Independent selection for H2| S
```

The firmware or runner owns the outer trial. It must consume that trial
before transfer and verify the actual kernel, Bedrock, init and launched
binding before promotion. On development installations also demand a fresh
build. Here the Mac runner picks the archive. No firmware code changes.

[split.py](split.py) removes slot execution from the export. Bedrock reads
the image manifest even offline, checks its own executable, verifies
`/apps/init.bin` and preserves the original heap and store labels. It uses
the existing private WORDS message to pass public digests and an optional
explicit request. It can restart itself. The store cannot supply the
restart path. Explicit management boots with checkout binaries remain
available for setup.

The new desktop entry still names `binary platform.SOURCE`. A declaration-free
root passes through Source's checked closure and argument checks. The study
accepts the C owner's readiness-writer convention only. The manifest binds
the exact source, owner digests, code and executable pairs and retained
catalog using the existing v3 binding function. Runtime identity travels
in the hashed binaries and is checked on admission. Old headers are reused
as in-memory gateway views and as fixed-size manifest records. There is
no inline executable region.

The existing compiler endpoint, authentication key, Source byte check,
gateway, vault and clipboard verification and Home's restricted grants
stay in place. A hash or readiness writer cannot confer a service grant.
Only the trusted owner gets the boot writer. Explicit unchecked choices
remain restricted to the existing setup path. The live desktop still
requires the verified operator and conditional review.

[owner.c](owner.c) is inserted into C init. Two entries are keyed by the
Bedrock and first-cell digests. Each holds four 32-byte bindings, an attempt
count and a revision. Four immutable records suffice per entry since
selected, confirmed, previous and candidate may all differ. Two references
can name one record. Preparation reuses an unreferenced record. A review
includes the revision in the header view, so reuse cannot revive approval.
Every transition prepares the protected block, publishes with SYNC and
restores the old bytes on refusal. Collection validates both entries before
sweeping. It conservatively marks every program code and artifact, including
the catalog and service build rows. Replacing an unselected candidate
releases its last reference.

[start.c](start.c) counts an automatic trial durably before launching it.
An exhausted or unwritable attempt falls back to confirmed. With neither
a count nor a fallback the experiment stops. An explicit hash never spends
an attempt or promotes. Only readiness from the eligible running binding
rotates confirmed into previous. Return checks the retained closure,
changes selected, then restarts the installed image. A failure ends this
VM life. Recovery runs on following power-ons. A failed selection remains
visible beside the fallback.

## Smallest production sequence

1. **Establish the boundary first.** Add a regression for the observed
   loader substitution. Have the installed launch report the measured
   foundation and running binding independently of the mutable next
   choice. Coordinate the receipt and one-shot foundation trial with
   firmware. Keep the legacy reader and runner pair available.
2. **Decouple the G entry using current storage.** Allow checked preparation
   of an ordinary entry on the installed C owner. Preserve the native
   Source leaf and check grants independently. Initially fill v3 only
   with that exact foundation's own bytes. Require the matching installed
   owner before dispatch. Keep declared and packaged roots on their
   existing paths. Retest the shipped desktop and the G offline bootstrap.
3. **Introduce retained manifests and references on new installations.**
   Specify a protected owner namespace and a crash-safe publication
   contract first. Key by the verified foundation manifest, including the
   kernel and policy when these can vary independently. Keep exact runtime,
   assets, toolchain and privilege evidence reachable for every retained
   foundation. Use one collector and one owner transition for choice,
   counted trial, confirmation and return. Keep the ordinary G4 review
   and restart UI independent of firmware selection.
4. **Gate adoption on recovery.** Test interrupted commits, missing objects,
   corruption, disk exhaustion, hangs, stale replies, local rebuilds and
   return across software generations. Keep v2/v3 boots on their original
   loader and disk contract until every reader and collector that can run
   understands the new retention rules. An old collector can otherwise
   delete new dependencies. Preserve an independently bootable legacy copy
   until rollback with newer data is proved. Only then retire inline
   staging, self-replacement and the previous index as their last callers
   disappear.
