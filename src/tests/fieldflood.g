-- tests.fieldflood: what the FIELD puts and records of one present cost
-- the cell that owns the display before the scene takes no more of
-- them (std.scene.FIELD_WORK), with no display and no GPU: the times
-- are the cell's own. A field of one line holds 65,000 bytes of words,
-- then of the two brackets that cost the most to shape, then of
-- arrows, each a ligature, then of one letter under combining marks: a
-- byte is put in near its end again and again until one is refused,
-- and then the field is put at another width again and again. A secret
-- line has the same done, and all of it selected again and again. A
-- field of many rows holds one paragraph of words, then 3,750 lines of
-- 16 bytes; then its last byte is edited while its selection starts
-- after 60,000 bytes of letters that are not ASCII, and then after one
-- letter under as many bytes of marks, and 60,000 empty lines are put
-- at another width, which shapes nothing. Then one EDIT is made
-- around eight runs of 8,000 bytes put in since the revision it names,
-- which is the most one record has worked over, in letters, in
-- brackets and in a letter that is not ASCII, each at a width where
-- the paragraph has a field's most rows. Then 21,800 INSERTs into a
-- field at its limit, which do nothing, and 200 EDITs against a
-- revision too old to follow, each dropped with a line on the log.
-- Each line says how many were taken, the bytes of text they had the
-- scene work over and the time.
--   ./run.sh incognito=1 _build/tests/fieldflood.g.bin
-- run: fieldflood: done
global sample arr 65536 byte = arr 65536 byte

-- Microseconds since ticks t0.
fn since t0 int -> int = (cpuTicks () - t0) * 1000000 / cpuHz ()

fn fieldnode id u32, flags u32 -> std.scene.Node = std.scene.Node { id = id, kind = std.scene.Field, field = flags, w = 232, h = (if flags == std.scene.FIELD_MULTI then 104 else 24), color = 0x3C00000000000000, em = 14, weight = u32 (std.text.variation.coord 500 + std.text.variation.ONE), line = 16, padx = 4, pady = 4 }

-- A record of client 0's ring, as the host reads one.
fn record d std.scene.FieldDone, s str -> std.scene.RefusalReason = {
  use std.scene
  var v = arr 256 byte
  store v 0 d
  for i in 0..s.len { v[scene.FIELD_BYTES + i] = s[i] }
  scene.host.applied 0 scene.host.RecordHead { kind = u32 scene.FieldOp } v 0 (scene.FIELD_BYTES + s.len)
}

fn put n std.scene.Node -> std.scene.RefusalReason = {
  var v = arr 256 byte
  store v 0 n
  std.scene.host.applied 0 std.scene.host.RecordHead { kind = u32 std.scene.NodePut } v 0 std.scene.NODE_BYTES
}

-- The sample filled with first and then unit again and again, up to n
-- bytes: how many.
fn fill first str, unit str, n int -> int = {
  var k = 0
  for i in 0..first.len {
    sample[k] = first[i]
    k = k + 1
  }
  while k + unit.len <= n {
    for i in 0..unit.len { sample[k + i] = unit[i] }
    k = k + unit.len
  }
  k
}

-- Node n made anew, a field that holds the first len bytes of the
-- sample: its entry.
fn fresh n std.scene.Node, len int -> int = {
  use std.scene.field
  let _ = std.scene.store.delete 0 n.id
  field.work = 0
  assert put n == std.scene.NoReason
  let e = field.of 0 n.id
  assert e >= 0 && field.set e 0 0 sample[0..len]
  field.work = 0
  e
}

-- Record d with bytes s again and again, until one is refused or most
-- are done: how many were taken.
fn again d std.scene.FieldDone, s str, most int -> int = {
  var taken = 0
  while taken < most && record d s == std.scene.NoReason { taken = taken + 1 }
  taken
}

fn said name str, what str, taken int, us int = {
  print "fieldflood: " name ": " taken " " what " taken, " std.scene.field.work " bytes worked over, " (us / 1000) "." (us % 1000 / 100) " ms\n"
}

-- Bytes lo..hi of field e, node id, become an x, again and again until
-- a record is refused or a ring's 21,800 are done.
fn edits name str, id u32, e int, lo int, hi int = {
  use std.scene
  scene.field.work = 0
  var taken = 0
  var full = false
  let t0 = cpuTicks ()
  while taken < 21800 && !full {
    let d = scene.FieldDone { id = id, verb = scene.FieldEdit, revision = scene.field.fields[e].revision, start = u32 lo, end = u32 hi, size = 1 }
    if record d "x" == scene.NoReason then taken = taken + 1 else full = true
  }
  said name "EDITs" taken (since t0)
}

-- Node n put at one width and another until a put is refused or a
-- ring's 5,000 are done.
fn puts name str, n std.scene.Node = {
  std.scene.field.work = 0
  var node = n
  var taken = 0
  var full = false
  let t0 = cpuTicks ()
  while taken < 5000 && !full {
    node.w = if taken % 2 == 0 then 240 else 232
    if put node == std.scene.NoReason then taken = taken + 1 else full = true
  }
  said name "puts at another width" taken (since t0)
}

-- A line of 65,000 bytes or so of unit after first: edits near its
-- end, at a code point, and puts.
fn line name str, flags u32, first str, unit str = {
  let n = fieldnode 1 flags
  let len = fill first unit 65000
  let e = fresh n len
  edits name 1 e (len - unit.len) (len - unit.len)
  puts name n
}

-- One EDIT of nine bytes that eight runs of 8,000 were put into since
-- the revision it names, in a field w units wide: ten changes, each of
-- which lays out all of a paragraph that has a field's most rows, at a
-- width where it has them, and brings the caret, which is in the
-- middle of it, to a grapheme's edge: a walk of half the paragraph
-- where the runs are not ASCII.
fn islands name str, unit str, w f32 = {
  use std.scene.field std.scene
  var n = fieldnode 2 scene.FIELD_MULTI
  n.w = w
  let _ = fill "" "012345678" 9
  let e = fresh n 9
  field.move e 4 false
  let r0 = field.fields[e].revision
  let _ = fill "" unit 8000
  for i in 0..8 { assert field.set e (8 - i) (8 - i) sample[0..8000] }
  field.work = 0
  let t0 = cpuTicks ()
  assert record scene.FieldDone { id = 2, verb = scene.FieldEdit, revision = r0, end = 9, size = 1 } "#" == scene.NoReason
  let us = since t0
  assert field.fields[e].len == 64001 && field.fields[e].rows == field.ROWS
  said name "EDIT" 1 us
}

-- A field of many rows whose selection starts after a paragraph of
-- first and then 60,000 bytes of unit, which is not ASCII, and ends at
-- the text's end, a line later: the last byte becomes an x again and
-- again. Each change brings the selection's start to a grapheme's
-- edge, a walk of the grapheme before it, which nothing of the edit
-- is in: two bytes where unit is a letter, and the paragraph where it
-- is a mark on first.
fn far name str, first str, unit str = {
  use std.scene std.scene.field
  let n = fieldnode 3 scene.FIELD_MULTI
  let _ = fill "" "\ny" 2
  let e = fresh n 2
  assert record scene.FieldDone { id = 3, verb = scene.FieldFocus, start = scene.FIELD_ALL } "" == scene.NoReason
  let len = fill first unit 60000
  assert field.set e 0 0 sample[0..len] && field.fields[e].anchor == len && field.fields[e].head == len + 2
  edits name 3 e (len + 1) (len + 2)
}

fn main = {
  use std.scene std.scene.field std.scene.host std.scene.store
  host.mode = host.Mode { w = 200, h = 200, period = 16000000 }
  store.setperiod host.mode.period
  host.clients[0] = host.Client { used = true, gen = 1 }
  store.stamps[0] = store.Stamp { gen = 1 }
  store.make 0
  field.clear 0
  line "a line of words" 0 "" "The quick brown fox jumps over the lazy dog. "
  line "a line of brackets" 0 "" "}]"
  line "a line of arrows" 0 "" "->"
  line "a line of a letter under marks" 0 "a" "́"
  line "a secret line" scene.FIELD_SECRET "" "The quick brown fox jumps over the lazy dog. "
  field.work = 0
  let t0 = cpuTicks ()
  let all = again scene.FieldDone { id = 1, verb = scene.FieldFocus, start = scene.FIELD_ALL } "" 21800
  said "a secret line" "FOCUSes of all of it" all (since t0)
  let many = fieldnode 3 scene.FIELD_MULTI
  var len = fill "" "The quick brown fox jumps over the lazy dog. " 65000
  var e = fresh many len
  edits "a paragraph of words" 3 e (len - 1) (len - 1)
  puts "a paragraph of words" many
  len = fill "" "}]" 65000
  e = fresh many len
  edits "a paragraph of brackets" 3 e (len - 1) (len - 1)
  len = fill "" "aaaaaaaaaaaaaaa\n" 60000
  e = fresh many len
  edits "3,750 lines of 16 bytes" 3 e 0 1
  far "a selection from after 60,000 bytes of e acute" "" "é"
  far "a selection from after a letter under marks, 59,999 bytes" "a" "́"
  len = fill "" "\n" 60000
  e = fresh many len
  puts "60,000 empty lines" many
  islands "one EDIT around eight runs of letters" "a" 100
  islands "one EDIT around eight runs of brackets" "}]" 40
  islands "one EDIT around eight runs of e acute" "é" 40
  var short = fieldnode 4 0
  short.limit = 5
  let _ = fill "" "abcde" 5
  let _ = fresh short 5
  field.work = 0
  let t1 = cpuTicks ()
  let typed = again scene.FieldDone { id = 4, verb = scene.FieldInsert, size = 1 } "x" 21800
  said "a field at its limit" "INSERTs that do nothing" typed (since t1)
  let old = field.fields[field.of 0 4].revision
  for _ in 0..field.LOG + 1 { assert field.set (field.of 0 4) 0 1 "a" }
  field.work = 0
  let t2 = cpuTicks ()
  let stale = again scene.FieldDone { id = 4, verb = scene.FieldEdit, revision = old, start = 1, end = 2, size = 1 } "x" 200
  said "an edit too old" "EDITs dropped with a line" stale (since t2)
  print "fieldflood: done\n"
}
