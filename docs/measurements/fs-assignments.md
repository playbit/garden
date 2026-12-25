# 2026-12-25, filesystem replay, projecting every prefix of a history

A direct body assignment has the stamp of its group. Compare that stamp
before using the current slot. A move or metadata change can carry an
older body and still needs the original assignment's slot. The projection
also borrows each group and fact instead of copying their owned slices.

For one direct assignment per group, projecting every prefix through
1,024 groups visits 524,800 facts. Searching from the first slot for
each assignment took 179,481,600 stamp comparisons in total. Checking
the current slot takes 524,800. These counts cover only the search for
the assigning group. Replay still projects every prefix.

## Workload

One writer observes every preceding group. Each group contains one
fact. Create one or eight files, then cycle through them assigning the
same 64 bytes with a fresh stamp. Mixed runs alternate rounds of kind
changes and body assignments. Time the whole loop including receive,
base validation, projection and checking every head's assigning slot.
The 2,048-group case exercises the resolver alone. The owner retains its
1,024-generation limit. These times exclude archive decoding, storage,
publication and transport.

## Results

Apple M4 Pro, Darwin 27.0.0, 16 KiB host pages, Garden Linux 7.3.3,
4 KiB guest pages, four vCPUs, 2 GiB, EL0 without nesting. Three
pairs on a shared machine. Each pair ran the original at 1e4f82914,
then the changed resolver, one new VM per run, the cases in table
order within each VM. Guest monotonic clock, milliseconds, median
and range. The smallest case overlaps. The change includes borrowing
the group and fact. These runs cannot separate the two savings.

| Files | Mixed | Groups | Original ms | Changed ms |
|---:|:---:|---:|---:|---:|
| 1 | no | 128 | 1.50 (1.50–1.90) | 1.49 (1.23–1.72) |
| 1 | no | 512 | 22.37 (22.23–25.29) | 12.50 (11.95–12.92) |
| 1 | no | 1,024 | 110.07 (108.25–117.55) | 51.36 (48.06–54.52) |
| 8 | no | 1,024 | 210.87 (205.55–225.01) | 133.94 (128.38–143.34) |
| 8 | yes | 1,024 | 156.77 (148.66–171.14) | 119.97 (119.56–128.31) |
| 1 | no | 2,048 | 699.91 (689.89–750.40) | 182.90 (173.67–183.45) |

## Reproduction

Build Garden at the revision under test. From its root, set `note` to
a copy of this entry and use a fresh directory for each build.

```sh
trial=$(mktemp -d)
cp -R src "$trial/src"
awk '/^```g$/ {copy=1; next} /^```$/ {copy=0} copy' "$note" > "$trial/src/tests/slot.g"
_build/lang build "$trial/src" tests.slot.main > "$trial/bench.c"
```

To run the same workload in Garden, continue with the guest backend.
Each `prefix` line gives files, mixed mode, groups and elapsed nanoseconds.

```sh
_build/app-backend --direct _build/app.env "$trial/bench.c" "$trial"
cp "$trial/app.bin" _build/fs-replay.bin
./run.sh incognito=1 _build/fs-replay.bin
```

```g
-- Exercise the owner’s existing resolver path on every prefix. Alternate
-- metadata changes carry a previous body's assignment across the new group.
fn run files int, mixed bool, n int = {
  use sys.fs.resolver sys.fs.publication
  var groups = buffer resolver.Group
  var facts = buffer resolver.Fact
  var ctx = buffer resolver.Stamp
  var rows = buffer resolver.Row
  var heads = buffer resolver.Head
  var ready = buffer resolver.Admission
  var work = resolver.Work { }
  assert resolver.snapshot 1 groups facts ready rows heads (ref work)
  var epoch = arr 2 u64
  epoch[0] = 3
  let start = cpuTicks ()
  for i in 0..n {
    let id = i % files + 2
    let ev = publication.event std.fs.Token { epoch, u64 (i + 1) } ctx
    var changes = buffer resolver.Fact
    if i < files then {
      push changes (tests.fs_resolver.birth ev id 1 "abcdefghijklmnop"[i..i + 1] "first")
    } else {
      let row = resolver.rowof rows (publication.file id)
      var fields = rows[row].fields
      if mixed && i / files % 2 == 1 then {
        fields.kind = resolver.Value { ev.stamp, (if i / files % 4 == 1 then "text" else "binary") }
      } else fields.body = resolver.Value { ev.stamp, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+-" }
      push changes resolver.Fact { op = resolver.Change, id = id, fields = fields }
    }
    assert resolver.receive groups facts ev changes && resolver.validbase rows changes ev
    push ready resolver.Ready
    assert resolver.snapshot 1 groups facts ready rows heads (ref work)
    push ctx ev.stamp
    assert rows.len == heads.len + 1 && heads.len == (if i < files then i + 1 else files)
    for h in heads {
      let k = h.id - 2
      var j = i - (i - k) % files
      if mixed && j / files % 2 == 1 then j = j - files
      assert h.group == j && resolver.same h.body.stamp groups[j].edit.stamp
    }
  }
  let ns = (cpuTicks () - start) * 1000000000 / cpuHz ()
  assert work.facts == n * (n + 1) / 2
  print "prefix " files " " mixed " " n " " ns "\n"
}

fn main = {
  run 1 false 128
  run 1 false 512
  run 1 false 1024
  run 8 false 1024
  run 8 true 1024
  run 1 false 2048
}
```
