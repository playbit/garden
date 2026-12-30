# Approving a selection instead of a build

G4, milestones 12 and 14. This is the third study in
[Making build results disposable](../../docs/source_plan.md#making-build-results-disposable).
See the [results, limits and recommendation](../../docs/measurements/approval-study.md).
Nothing here is part of Garden.

On an Apple silicon Mac with the [build dependencies](../../docs/running.md#build-dependencies),
from the repository root, run

```sh
tools/approval-study/run.sh
```

It patches and builds a clone of `030991f26` in a new `/tmp/approval.*`
directory, makes its own disks and boots every case there, three small
guests at a time. The boots take about two minutes, the build much longer.
No case opens a profile, disk or key it did not make. Remove the directory
after inspecting it.

- [guest.diff](guest.diff) is the experiment. Init tags the whole selection
  as prepared when it stages one and as chosen when the owner chooses it,
  each in the slot's own commit. On every boot it prints what the build
  rows, the tags and an expectation from the runner each say. A `study=`
  word chooses which of them the grants follow. Without the word they
  follow the build rows, as in Garden today.
- [tamper.c](tamper.c) is a foreign first cell for a stopped disk. It has
  what anyone who can write the disk has, and no key.
- [exercise.py](exercise.py) edits, stages, chooses and confirms a real
  desktop, keeps a copy of the disk at each step, and boots a fresh clone
  for each question. It checks the services, build, confirmation and files
  of each boot against the table it expects.

Name some cases to run only those, for example
`tools/approval-study/exercise.py cases DISKS "changed child"`. Run
`exercise.py control NEW_DIR DISKS PATCHED_TREE` from an unpatched, built
checkout to repeat four of them against an unmodified init.
