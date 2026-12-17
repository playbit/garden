# Checking an opening function once

G4, milestones 12 and 13. Reproduce the [third preparation experiment](../../docs/source_plan.md#preparing-the-selected-function)
and a small part of [sharing a build](../../docs/sharing_plan.md#reusing-a-build-from-another-machine).
See the [measurements and limits](../../docs/measurements/checked-launch.md).

On a Mac with the [Garden build dependencies](../../docs/running.md#build-dependencies),
from the committed checkout, run

```sh
tools/checked-launch/run.sh
```

This builds an archive of [the original experiment](https://github.com/playbit/garden/pull/415)
at `f1d6ae41` in a new ignored directory. The checkout needs that commit
in its history. The experiment patches the original pin and asset code.
See the [production measurements](../../docs/measurements/live-pin.md)
for the current Source path.

The directory printed at startup contains the scripts, the disposable Garden tree,
the logs, table.md and evidence by run. It needs room for a second build
and up to four concurrent 2 GiB guests. No test uses the person's data.
The disposable persistent profiles are temporary directories outside the
guest share. Each profile's disk.img is linked from the archive's _build
directory. The other runs have independent disks in that directory.
The test never copies a cache key. The driver removes its temporary
profiles on exit. Remove the study directory after inspecting the results.

## What runs

1. [experiment.sh](experiment.sh) applies [guest.diff](guest.diff) to
   copies of five source files under _build/prep. A Makefile overlay
   compiles these copies. The override warnings are expected. Run hello
   on each image. Build the instrumented gateway and Home variants from
   temporary G trees. Leave the imported drawing source unchanged.
2. [compare.sh](compare.sh) runs [bench.py](bench.py) on four fresh disks.
   p0 and v0 are the existing Home path, p1 and v1 the checked path.
   p uses a persistent profile key, v a new key per boot. The same
   instrumented services run in both. Only the seed fixture supplies
   the volume executable. All measured Home boots use service=0,
   network=0, offscreen=1, no program preload and the same named
   volume across restarts of each disk.
3. Drive the real file browser, draw a stroke, close and reopen the file
   five times, move main, restart and repeat. Delay an open before the
   file grant, move main again and run both collectors. The delayed
   prototype repeats the cheap pin and declaration check after the pause.
   Try two other Sketch revisions and the pair of probe declarations,
   then drop the original pin. Compare scene identity and canvas bytes
   after refusals. [verify.py](verify.py) checks the event logs.
4. The separate CLI copy in [ondemand.sh](ondemand.sh) requests ordinary
   on-demand retention of two extra Sketch roots without starting them.
   Full installation would require the complete offline assets.
   The normal CLI is used elsewhere. The donor exports the probe
   via the existing pinned build command, restarts, exercises its
   authenticated local hit and shuts down.
5. [approve.py](approve.py) models an owner who explicitly trusts this
   one test build. It refuses Sketch's unresolved code edge. It checks
   the probe's build record and exported bytes, then puts the owner's
   decision and the requested byte hash in a fixture header. Rebuild
   init in the archive. The receiving instance has an independent store
   and a fresh key. Its ordinary typed opening requests must match the
   one approved result. The volume still uses ordinary code lookup.
6. Open without the bytes, push them, try a different source revision
   with identical code and declaration, try the same layout with a
   different declaration, and open the approved entry. The probe
   validates the received file, revision and entry, then deliberately
   replies Denied. An unavailable opener never starts a child.
   A normal pinned export then checks whether an ordinary cache row
   exists. Retry the unapproved revision with that row available.
   Drop the pin and verify refusal with the executable still resident.

## Reading the traces

The seven TRACE times values are guest microseconds from request to
selection, selection to checked answer, answer to spawn, spawn duration,
spawn return to ready, ready to handoff, and total to handoff. TRACE
present measures request to the first scene message. TRACE worker
measures the compiler interval. They overlap. Trace counts distinguish
verified closure walks, raw run-pin restoration, collector reads and
searches within a loaded unit. Inspect coldboot and restartboot for work
before an opening request, first-full for the whole first boot and last
for the final boot. The intentional 4.5 s pause is excluded from the
ordinary timing rows.

This is a trusted local laboratory. The console records and generated
header are fixtures, unsuitable as a remote verification protocol. No
new grant, build service, storage encoding, transport or live executable
reference ships with the study.
