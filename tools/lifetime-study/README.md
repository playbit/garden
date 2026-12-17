# Prepared program lifetime experiment

Run `tools/lifetime-study/run.sh` from the Garden repository on an Apple silicon
Mac with the [usual dependencies](../../docs/running.md#build-dependencies).
The script exports `ce071c76` to a new directory under `/private/tmp`, builds
the control, then applies [the experimental patch](live.patch) **only in that
export**. Both images run headless Hello. Each case creates a 2 GiB sparse
disk and a new profile, imports source and builds the revisions through the
guest compiler. The long case can take tens of minutes. Keep the printed
directory private. It contains the local build key and the disposable stores.

Read [the measurements and deletion sequence](../../docs/measurements/prepared-lifetime.md).
To repeat a single case in the patched export, set `study` to the absolute
path of this directory and choose a fresh output directory. For example,

```sh
python3 -uB "$study/study.py" prepare ../repeat 17
python3 -uB "$study/study.py" concurrent ../repeat
```

Use `sequential` instead of `concurrent` with 30, 40 or 1000. Use `catalog`
with 30 or 40 on the control. Preparation halts the guest. The second
invocation reopens that profile, compiles the driver, aborts the edit
session and runs the trial in one boot. To repeat the second invocation,
clone the prepared directory **after halt and before the trial**. The
trial collects its inputs. Run one trial at a time per export because
the C probe uses a single generated test path. Do not run the driver in
a working checkout.

## What the driver checks

* [Sequential](sequential.g.in) decodes P from data, holds revision zero
  and a parent, checks a wrong direction, then checks the exit value of
  each subsequent revision and 100 repeat starts. The parent first uses
  its worker after collection. A missing result, an unexpected refusal
  or a new compiler job in the measured interval fails the run.
* [Concurrent](study.py) transfers a child to a new owner. The parent
  uses a grandchild by P. The child must refuse its sibling, then start
  its own worker both by received P and directly after collection.
  Seventeen distinct revisions plus a second independent start of one
  revision are held together. Only one named trial root occupies the
  ordinary image pool for them.
* [Native caller](reference.c.in) drops reply readers, discards delivered
  references, tries rejected starts, times fresh and reused starts, then
  prepares a leaf and a nine-image choice in A/B/B/A order. It stops 100
  ready sleepers, holds two unused preparations across collection, starts
  two cells from one, drops that handle before they finish, and leaves the
  other for exit cleanup. The two-slot fixture deliberately routes public
  font and shader content through init's private table path. After the
  caller drops the reference, both sleepers sum every byte of both assets
  and compare with sums computed on the host.
* Guest sleeps provide windows for the host probes. The assertions check
  the order and live populations. A slow machine can miss a window. Treat
  that as a failed trial. Inspect the console in the case directory.

## Reading a sample

The driver saves one text file per checkpoint and the guest console.
The first line of a checkpoint is the numeric part of the console's
`LIFE` record. Columns in order are

1. Images sealed and freed since boot.
2. Live and peak image bytes, then live and peak Memory charge in bytes.
3. Cumulative direct edges, asset tables attached and private tables attached.
4. Cumulative and maximum nanoseconds in the locked seal operation.
5. Init's Memory bytes, charged objects, occupied capability slots, whole
   share charge and charge per object.

`LIVE` gives the cell index, asset object plus one (zero for none), handles
and whole payer share in bytes. Shared payers repeat. Do not sum these rows.
The guest pagemap reader follows [the RX census](../executable-pages/probe.c).
`A9 cell` gives slot, object, binary size, shared length, writers and path.
The following three rows give runtime, task RX and backing guest frame
numbers. A dash is an absent PTE. Compare frame numbers within one snapshot.

`LOADS` gives the request number, cumulative init frozen reads (all purposes)
and selection copies from busy pool objects. It prints at the first and
every hundredth request. `SAMPLE` gives phase, revision, ns to spawn and
ns from spawn through send and await. C timings include console traffic
from Bedrock. All clocks are guest clocks.

### Repeat the indexed selection check

The script finishes by running the [foundation decoder](../prepared-study/compare.py)
over the observed graph. To repeat this step alone, substitute the temporary
directory printed by the script. No selection is installed.

```sh
study="$PWD/tools/lifetime-study"
tmp=/private/tmp/garden-life.XXXXXXXX
cd "$tmp/garden"
python3 -B "$study/projection.py" ../overlap
```

Each `CHOICE` line gives one B, the number of outgoing edges and that
many single-byte indexes in discovery order. Only the four-image survivor
case emits these rows. The [check](projection.py) rehashes the exported
executables, reads their P values, keeps the root at zero and renumbers
the rest by B. It checks the decoded graph and the bytes released against
the guest snapshots. This tests code-only selection.
