# Prepared program experiment

See the [measurement entry](../../docs/measurements/prepared-programs.md) for results.
This follows [#408](https://github.com/playbit/garden/pull/408), [#411](https://github.com/playbit/garden/pull/411) and the
[G4 production plan](../../docs/source_plan.md#retiring-the-executable-catalog).
Use the [foundation experiment](../foundation-study/README.md) as the VM
control. Neither script installs a new reader. The encodings below are
disposable comparison inputs.

From a Garden checkout on Apple silicon with the usual dependencies and
an APFS temporary directory, run

```sh
gmake
tools/foundation-study/run.sh
# Substitute the directory printed by that command.
tools/prepared-study/run.sh /private/tmp/garden-foundation.XXXXXXXX
# Recompute the object comparison from that run's captured observations.
python3 -B tools/prepared-study/compare.py /private/tmp/selection.XXXXXXXX
python3 -B tools/prepared-study/portable.py /private/tmp/selection.XXXXXXXX
```

Use the completed foundation export, after it built B. The new script
clones the export and creates new profiles and disks. macOS cp may report
skipping leftover Unix sockets. A full build refreshes the runner's
manifest for the changed guest. The runner refuses compiler access if
the manifest is stale. Outputs stay under the printed temporary directory.

```mermaid
flowchart LR
    H[Source H] -->|Verified private endpoint| C[Compiler rows and image checks]
    C -->|P, B, edges and asset IDs| E[Prepare once per design]
    E -->|Exact result digest| A[Installation approval]
    A -->|Retained reference| O[Open offline]
    O -->|Verify B and read P and R| M[Bindings in memory]
    M -->|Child and accessible dependents| W[Worker]
    F[Other compatible foundation] -->|Separate approval for same digest| O
```

## What ran where

* [trace.py](trace.py) observes each accepted G image in the exported C
  init. It records P from the checked trailer, B and size, the runtime
  digest at offset 24, toolchain, compiler edges and asset slots. The
  existing code admits the exact native Source digest and packs the
  retained catalog. No secret or guest authenticator is exported.
* [guest.py](guest.py) uses the [foundation VM helpers](../foundation-study/exercise.py).
  In the small case the root waits for a sibling and a branch which starts
  the edited worker. It consumes a retained font and names native Source.
  B and C build the same two versions on one disk. C differs by a linked
  diagnostic. B selects the second, C the first. An abandoned candidate
  tests reclamation. The separate desktop changes the GPU relay's
  diagnostic. It must reach Home with the expected relay. The desktop is
  long-lived so each offline probe uses a fresh clone of the collected
  disk and a timeout.
* The explicit management collection replaces ordinary 65-byte compiled
  keys' values with a one-byte stale value, reads each back, runs the
  real collector and checks every key for absence. The harness requires
  coverage of both choices. Offline probes use the reduced archive with
  the public grants, no compilation service or cache key, and check the
  rehashed Bedrock at readiness. The VM still uses the foundation study's
  fixed manifests, executable checks and launch path.
* [compare.py](compare.py) persists the alternatives in ordinary files on
  the Mac. They all reopen the same checked inventory. It uses the observed
  verified headers and payload sizes as a stand-in for reloading the full
  binaries. It measures metadata costs separately from common guest I/O.
  It models collection, rollback, a receiver's inventory and the surviving
  child's references. It does not replace the Bedrock catalog or measure
  when guest memory is actually released.
* [portable.py](portable.py) reopens the indexed selections, checks that
  changing toolchain metadata and traversal order leaves their identities
  intact, and rebuilds each catalog from the image manifests and local
  system assets. It compares retaining the packed digest with serving
  the asset IDs directly. The inventory calculation assumes public v1
  lookup and a receiver with either no payloads or the previous edition.
  It neither publishes any bytes nor starts a transfer.

## Three candidates and two reductions

1. **Versioned rows.** Retain key, tag, metadata and counted edges,
   173 bytes of fixed fields plus 33 bytes per edge. An entry-first
   vector of immutable version digests selects the rows and pins the
   packed catalog. References hash the public row fields. The local tag
   is a replaceable envelope. Synthetic tags reproduce the cost of the
   private cache. A remote receiver needs independent approval and can
   regenerate its local envelope. Following current P and T lookups would
   lose the choice as soon as one lookup changed.
2. **Flat.** One entry-first vector of P and B pairs, distinct native
   digests and the catalog. The remaining pairs are ordered by P. This
   is enough to resolve any known P directly. It loses which program can
   start which other programs when the compiler rows disappear.
3. **Linked.** Each node names B and the sorted child result digests
   and direct content digests. The root also retains the packed catalog.
   A child result is addressable separately. Resolving the table at boot
   still requires reading the verified trailers. Count one record per G
   program, with identical nodes shared across retained results.

**Eager flat** keeps just B for each program. The entry is first,
the rest sorted by B. After hashing each executable, reconstruct P
from its last 140 bytes and R from its header. **Indexed flat** adds
one byte per G image for degree and one per outgoing edge for a sorted
local target index. The index space includes the native leaves. The
current bound of 16 makes a byte sufficient. Both are illustrations of
redundancy, with no proposed bound or assigned format tag for Garden.

All candidates use distinct domains and counted fields. The trusted
preparer checks reachability and one result per P before hashing. Keep
the externally approved digest fixed on reopen. A flat vector alone
cannot establish that its maker included every child. An untrusted
sender's own digest cannot replace that evidence. Read and verify the
actual image bytes, checked declaration, runtime, target, native recipients,
catalog and grants before use. Tools here exercise the selection relation.
Production admission remains the existing trusted path.

The model checks missing programs, missing content, conflicting P, stale
references, altered bytes, a second B for the same P, eviction of the
ordinary dictionary, return after collection and a partial receiver. It
can also compare the local vault image when its P agrees with the guest
and B differs. This comparison never starts or grants that alternate.
