# 2026-12-25, blank session publication, elapsed time

[Usual M5 Max Garden VM](README.md#the-usual-machine), EL0, no nesting,
network off. Checkout `da215f051`, fresh 1 GiB profile, named Personal
volume, preloaded filesystem. The host was shared with other builds.
One run, ten pairs, alternating which operation went first. Guest
monotonic clock, microseconds.

| Operation | Minimum | Median | Maximum |
|---|---:|---:|---:|
| Create blank | 9,921 | 10,695.5 | 16,205 |
| Check and shallow-copy blank | 9,503 | 10,973 | 15,686 |

Seed `Drawings/Blank` once with `std.session.create` and
`sourceof sketch.window.main` (12,958 µs including the first path).
Keep the returned record. For each pair use two new names in Drawings.

* Direct creation times a fresh request ID through the synchronous close
  of a 33-byte blank with the same opener.
* Copy times opening the parent, looking up the seed by ID, checking
  for competing bodies and matching its FileRef, revision and entry,
  then `fs.copyat` with a fresh request ID, EXCLUSIVE and COPY_SHALLOW
  through closing both handles. Check the distinct file ID and read back
  the opener before the next sample. The readback is outside the timer.

Both operations publish one new file. Neither timing includes Source
retention, program preparation, listing or launch. The ranges overlap.
A reusable blank adds the seed publication, a persistent file identity
and a choice about when to refresh it. Copying is useful when the
session already carries state the person wants to reuse.
