# Collection from selections

Run the [second G4 study](../../docs/source_plan.md#making-build-results-disposable)
on an Apple silicon Mac with the [normal build dependencies](../../docs/running.md#build-dependencies).
From the repository root run

```sh
gmake
python3 -u tools/retention-study/exercise.py --measure
```

Name groups to run only those, as in `exercise.py refusals conversion`.
The script makes and removes its own disks under `_build`. It never opens
a profile. The VMs run offscreen without a network. Except for the disk
that `installed` populates, their image has no Source, compiler, SDK or
build grant. [Results and decision](../../docs/measurements/retained-selections.md)

I keep two builds of Music Box. Both start from the same bytes and each
starts its own exporter. The collector reads what I chose and keeps both.

```mermaid
flowchart LR
    Slots["Boot slots and previous"] --> Read
    Names["s ‖ name: app or offline hold"] --> Read
    Uses["Starting and running choices<br/>in init's memory"] --> Read
    Read["Validate each selection"] -->|"exact B and catalog"| Mark
    Pins["p ‖ name: exact bytes"] -->|B| Mark
    Mark["Marks"] -->|"binary header"| Runtime["Runtime"]
    Runtime --> Mark
    Read -->|"any doubt"| Stop["Refuse, delete nothing"]
    Mark --> Sweep["Today's sweep"]
    Rows["i ‖ P ‖ T compiler rows"] -->|"never a root"| Sweep
```

## What is a fixture?

[owner.c](owner.c) includes production init with three edits that the
driver makes to a copy, each asserted to match exactly once. The mark is
swapped, a hook follows each deleted batch and a bare boot runs a plan
in place of the usual start. The sweep, slots, confirmation, previous
choice, return, pins, content writes and the opener of a selection are
production code. A boot of the slots runs production init from start to
finish. **Never run this init on a person's installation.**

[exercise.py](exercise.py) writes the plans. It computes the set of
digests each state must hold from the choices alone and compares it with
everything the cache holds after each step. The headers it writes encode
the existing 1,280-byte v4 record in Python, and init validates them.

| Input | Stands for |
|---|---|
| Workers that differ in one equal-length diagnostic | Results of different toolchains for the same P |
| Compiler rows written with a zero key | Rows authenticated by the installation's key |
| A toolchain digest set by the plan | An updated or missing compiler grant |
| [second.g](second.g) | A second root that shares tone, requires a font and starts its child late |
| A driver that kills its own runner at a marker | Power loss |

## What each group shows

| Group | Checks |
|---|---|
| `release` | Current, good, previous, trial, app, offline and live holds, released in two orders |
| `comparison` | Today's walk and the candidate on clones of one disk |
| `recovery` | Real boots: collect, reboot, first start of the exporter, return to previous |
| `applications` | Two choices with one entry, a live cell, a release and collection inside an open |
| `interruptions` | Power lost around publication and between batches of a collection |
| `refusals` | Seven damaged or incomplete roots, and how each one is resolved |
| `conversion` | Pins by P and by B under an active, replaced, ambiguous or missing compiler |
| `requirements` | A runtime Bedrock does not embed, for an app and for a slot, and the rows service admission reads |
| `installed` | A disk written by Source, the compiler and production init, with an app loaded by its bytes |
