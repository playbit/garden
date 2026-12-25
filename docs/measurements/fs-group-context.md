# 2026-12-25, divergent filesystem replay, checking one causal context

When a GRDNFIL7 group observes only part of a mount, the decoder must
reject a list that omits any dependency of any listed group. The previous
check expanded and sorted each ancestor set and searched the decoded
prefix once per ancestor. The resolver already stores exact sets indexed
by local slot. Checking each set against the slots already decoded uses
128 bytes of scratch at the 1,024-group bound.

| Listed dependencies | Previous median (range), µs | Slot sets median (range), µs |
|---:|---:|---:|
| 64 | 47.92 (44.71–51.67) | 2.98 (2.88–6.54) |
| 128 | 194.54 (192.46–214.21) | 3.85 (3.63–19.38) |
| 256 | 1,117.73 (1,090.92–1,186.58) | 5.90 (5.50–6.21) |
| 512 | 7,480.52 (7,424.63–7,596.08) | 10.58 (10.42–11.04) |

Apple M4 Pro, macOS Darwin 27.0.0, 16 KiB host pages, Garden Linux
7.3.3, 4 KiB guest pages, EL0 without nesting, four vCPUs and 2 GiB.
One VM per build, da215f051 first, then the same tree with the change
to group_wire.g. Six consecutive calls per length including the first,
guest monotonic clock, shared machine. The full dependency count takes a
different fast path. This linear chain in slot order stresses closure and
makes token lookup cheap. Reordered tokens can still require a linear
search each. Times include the staged record read and decoding through
unpack. They exclude row admission, projection, disk barriers and transport.
Do not extrapolate this ratio to mount or peer synchronization.

## Reproduction

Build Garden at the chosen revision. Run the following from the root
of the branch containing this note on an Apple silicon Mac. To compare
with da215f051, keep a copy of this note and set note to its path there.
Use a new temporary directory for the second build.

```sh
trial=$(mktemp -d)
cp -R src "$trial/src"
note=docs/measurements/fs-group-context.md
awk '/^```g$/ {copy=1; next} /^```$/ {copy=0} copy' "$note" > "$trial/src/tests/closure.g"
_build/lang build "$trial/src" tests.closure.main > "$trial/bench.c"
_build/app-backend --direct _build/app.env "$trial/bench.c" "$trial"
cp "$trial/app.bin" _build/closure.bin
./run.sh incognito=1 _build/closure.bin
```

The synthetic header ends at the dependency list. Each printed sample is
in nanoseconds. Three controls remove one observed dependency, including
both sides of a word boundary.

```g
fn run n int, gap int = {
  use sys.fs sys.fs.publication sys.fs.resolver sys.fs.group_wire
  var wire = buffer byte
  for _ in 0..group_wire.HEADER { push wire 0 }
  store wire 0 (load u64 "GRDNFIL7" 0)
  store wire 24 fs.filesystem
  for i in 0..n {
    if i == gap then continue
    let t = publication.token publication.groups[i].edit.stamp
    var b = arr 24 byte
    store b 0 t
    for c in b { push wire c }
  }
  store wire 128 (u32 ((wire.len - group_wire.HEADER) / 24))
  assert recordstage wire.len >= 0 && recordwrite 0 wire == 0
  for _ in 0..6 {
    var c = publication.Command { }
    var saved = fs.Saved { }
    var ctx = buffer resolver.Stamp
    let t = monotime ()
    let outcome = group_wire.unpack "" wire.len c saved ctx
    let elapsed = int (monotime () - t)
    assert outcome == (if gap < 0 then std.fs.Ok else std.fs.Damaged)
    if gap < 0 then { assert ctx.len == n; print "closure " n " " elapsed "\n" }
  }
  assert recordfinish "" == 0
}

fn main = {
  use sys.fs.publication sys.fs.resolver
  var epoch = arr 2 u64
  epoch[0] = 1
  for i in 0..513 {
    let e = publication.event std.fs.Token { epoch, u64 (i + 1) } (publication.context ())
    var changes = buffer resolver.Fact
    push changes resolver.Fact { op = resolver.Birth, id = 2 + i, name = "x", parent = 1, origin = e.stamp, rank = 1 }
    assert resolver.receive publication.groups publication.facts e changes
  }
  run 64 (-1)
  run 128 (-1)
  run 256 (-1)
  run 512 (-1)
  run 128 63
  run 128 64
  run 512 510
  print "closure passed\n"
}
```
