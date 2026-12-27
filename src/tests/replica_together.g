-- What must stay together, and who decides (docs/file_system_plan.md), for
-- tests/fs-together.py. A weather station's project has settings that people
-- change independently, a calibration that is only right as a whole, and
-- alert rules that use a name another file defines. The filesystem knows
-- nothing of this. `choose` and `rename` belong to an ordinary program that
-- does. The test builds the program once per PART.
const PART int = 0

type Edit = rec name str, text str
type Text = buffer 128 byte

fn request n int -> std.fs.RequestId = std.fs.RequestId { u64 (100 + PART), u64 n }

fn write s ref std.fs.Session, edit Edit, n int = {
  use std.fs
  let old = fs.open s edit.name fs.READ (fs.any ())
  let seen = if old.status == fs.Ok then old.info.revision else fs.any ()
  if old.status == fs.Ok then assert (fs.close s old.file 0 (fs_client.noid ())).status == fs.Ok
  fs_peer_left.author (replica_weather.store s edit.name edit.text seen fs.SYNC (request n))
}

-- Files that belong together change on a draft, and one publication makes all
-- of them current. Nobody ever sees half of it. `shown` is what the
-- author has read, and the publication is refused if another has come since.
fn change root ref std.fs.Root, s ref std.fs.Session, target std.fs.FileRef, shown str, edits ref buffer Edit, n int = {
  use std.fs
  let draft = replica_weather.store s "Draft" shown (fs.any ()) fs.SYNC (request n)
  var files = replica_weather.branch root draft.file
  for i in 0..edits.len { write (ref files) edits[i] (n + 1 + i) }
  let made, next = fs.revision (ref files)
  assert made == fs.Ok
  assert (fs.publish s target (sha256 shown) next (request (n + 8))).status == fs.Ok
  let entry = fs.lookup s draft.file
  assert (fs.delete s entry.file (request (n + 9))).status == fs.Ok
}

fn entry s ref std.fs.Session, name str -> std.fs.FileRef = {
  use std.fs
  let r = fs.open s name fs.READ (fs.any ())
  assert r.status == fs.Ok && (fs.close s r.file 0 (fs_client.noid ())).status == fs.Ok
  fs.FileRef { r.info.filesystem, r.info.file }
}

fn now s ref std.fs.Session, target std.fs.FileRef -> std.fs.Revision = {
  let status, shown = std.fs.selected s target.file
  assert status == std.fs.Ok
  shown
}

-- Every version of a file, in the order that all devices agree on.
fn texts root ref std.fs.Root, s ref std.fs.Session, file std.fs.Token -> Text = {
  var all = buffer 128 byte
  var n = 0
  loop {
    use std.fs
    let status, head = fs.head s file n
    if status == fs.End then break
    assert status == fs.Ok
    let granted, pin = fs.pin root head.blob
    assert granted == fs.Ok
    var reader = try pin
    let mapped, _, bytes = fs.mappayload (ref reader)
    assert mapped == fs.Ok
    if n != 0 then push all 124
    for b in bytes { push all b }
    n = n + 1
  }
  all
}

fn text root ref std.fs.Root, s ref std.fs.Session, name str -> Text = {
  use std.fs
  let r = fs.open s name fs.READ (fs.any ())
  if r.status == fs.Missing then return buffer 128 byte
  assert r.status == fs.Ok
  let all = texts root s r.file
  assert (fs.close s r.file 0 (fs_client.noid ())).status == fs.Ok
  all
}

-- Each revision that somebody selected for this entry and nobody replaced.
fn selections s ref std.fs.Session, name str -> buffer 4 std.fs.Digest = {
  use std.fs
  var all = buffer 4 fs.Digest
  let r = fs.open s name fs.READ (fs.any ())
  assert r.status == fs.Ok
  loop {
    let status, head = fs.head s r.file all.len
    if status == fs.End then break
    assert status == fs.Ok
    push all (try decode fs.Digest head.descriptor[32..64])
  }
  assert (fs.close s r.file 0 (fs_client.noid ())).status == fs.Ok
  all
}

fn exact root ref std.fs.Root, digest std.fs.Digest -> std.fs.Session = {
  let status, view = std.fs.exact root digest
  assert status == std.fs.Ok
  try view
}

-- The selection that an ordinary read of the entry shows, the last in event
-- order. One that arrives later takes over only if it also comes later in that
-- order, and Carol's comes before Ben's choice. A reader that must never switch
-- keeps the digest it chose.
fn current s ref std.fs.Session, name str -> std.fs.Digest = {
  use std.fs
  let r = fs.open s name fs.READ (fs.any ())
  assert r.status == fs.Ok && (fs.close s r.file 0 (fs_client.noid ())).status == fs.Ok
  try decode fs.Digest r.info.descriptor[32..64]
}

-- A reader takes one selection whole. The others stay available, and so do
-- those that a later choice replaced.
-- The branch itself joins all selections file by file. That suits settings,
-- and makes up a calibration that nobody measured.
fn report root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  var main = replica_weather.branch root fs.MAIN
  for i in 0..2 {
    let folder = if i == 0 then fs.lookup (ref main) 1 else fs.open (ref main) "rules" fs.READ (fs.any ())
    let l = fs.list (ref main) folder.file
    assert l.status == fs.Ok
    loop {
      let r = fs.next (ref main) l.file
      if r.status == fs.End then break
      assert r.status == fs.Ok
      if fs.hasblob r.info then print "replica: Main " r.data[0..r.count] ": " (texts root (ref main) r.file) "\n"
      assert (fs.close (ref main) r.file 0 (fs_client.noid ())).status == fs.Ok
    }
  }
  var used = exact root (current s "Calibration")
  print "replica: in use: " (text root (ref used) "offset") " " (text root (ref used) "gain") "\n"
  let all = selections s "Calibration"
  for i in 0..all.len {
    var view = exact root all[i]
    print "replica: calibration " i ": " (text root (ref view) "offset") " " (text root (ref view) "gain") "\n"
    let before = text root (ref view) "replaced"
    for k in 0..before.len / 32 {
      var old = exact root (try decode fs.Digest before[32 * k..32 * k + 32])
      print "replica: calibration " i " replaced: " (text root (ref old) "offset") " " (text root (ref old) "gain") "\n"
    }
  }
  var joined = replica_weather.branch root (entry s "Calibration").file
  print "replica: file by file: " (text root (ref joined) "offset") " " (text root (ref joined) "gain") "\n"
}

-- Keep the calibration in use, and remember what it replaced.
fn choose root ref std.fs.Root, s ref std.fs.Session = {
  let target = entry s "Calibration"
  let reviewed = now s target
  let all = selections s "Calibration"
  if all.len == 1 then return
  var view = exact root (current s "Calibration")
  let offset = text root (ref view) "offset"
  let gain = text root (ref view) "gain"
  var before = buffer 128 byte
  for d in all { for b in d { push before b } }
  var edits = buffer Edit
  push edits Edit { "offset", offset }
  push edits Edit { "gain", gain }
  push edits Edit { "replaced", before }
  change root s target reviewed (ref edits) 20
  print "replica: chose among " all.len " calibrations\n"
}

-- Whatever rules there are. Others can have written some that this device
-- has not seen before.
fn rules files ref std.fs.Session -> buffer 8 Text = {
  use std.fs
  var names = buffer 8 Text
  let folder = fs.open files "rules" fs.READ (fs.any ())
  let l = fs.list files folder.file
  assert l.status == fs.Ok
  loop {
    let r = fs.next files l.file
    if r.status == fs.End then break
    assert r.status == fs.Ok && (fs.close files r.file 0 (fs_client.noid ())).status == fs.Ok
    var name = buffer 128 byte
    for b in "rules/" { push name b }
    for b in r.data[0..r.count] { push name b }
    push names name
  }
  assert (fs.close files l.file 0 (fs_client.noid ())).status == fs.Ok && (fs.close files folder.file 0 (fs_client.noid ())).status == fs.Ok
  names
}

fn starts line str, word str -> bool = line.len >= word.len && sys.fs.blobs.same line[0..word.len] word

-- Somebody renamed the unit while others wrote rules that use the old name.
-- No file conflicts, and the result is still wrong. The base shows which name
-- is old. The candidate is checked before Main moves.
fn rename root ref std.fs.Root, s ref std.fs.Session = {
  use std.fs
  let target = entry s "Main"
  let reviewed = now s target
  let all = selections s "Main"
  if all.len == 1 then return
  var base = reviewed
  for d in all {
    var side = exact root d
    let read, revision = fs.revision (ref side)
    assert read == fs.Ok
    let found, both = fs.common s base revision
    assert found == fs.Ok
    base = both
  }
  let draft = replica_weather.store s "Candidate" base (fs.any ()) fs.SYNC (request 40)
  var before = replica_weather.branch root draft.file
  let old = text root (ref before) "unit"
  let made = replica_weather.store s "Review" reviewed (fs.any ()) fs.SYNC (request 41)
  var files = replica_weather.branch root made.file
  let new = text root (ref files) "unit"
  var fixed = 0
  let names = rules (ref files)
  for name in names {
    let line = text root (ref files) name
    if !starts line old || sys.fs.blobs.same old new then continue
    var next = buffer 128 byte
    for b in new { push next b }
    for b in line[old.len..line.len] { push next b }
    write (ref files) Edit { name, next } (42 + fixed)
    fixed = fixed + 1
  }
  for name in names { assert starts (text root (ref files) name) new }
  let read, next = fs.revision (ref files)
  assert read == fs.Ok
  assert (fs.publish s target (sha256 reviewed) next (request 50)).status == fs.Ok
  for i in 0..2 {
    let entry = fs.lookup s (if i == 0 then draft.file else made.file)
    assert (fs.delete s entry.file (request (51 + i))).status == fs.Ok
  }
  print "replica: merged Main and changed " fixed " rules\n"
}

fn publish root ref std.fs.Root, s ref std.fs.Session, name str, edits ref buffer Edit, n int = {
  let target = entry s name
  let shown = now s target
  change root s target shown edits n
}

fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  var files = replica_weather.branch (ref root) fs.MAIN
  var edits = buffer Edit
  if PART == 0 then {
    write (ref files) Edit { "place", "40" } 1
    write (ref files) Edit { "color", "blue" } 2
    write (ref files) Edit { "unit", "temp" } 3
    write (ref files) Edit { "rules/frost", "temp < 0" } 4
    let status, shown = fs.revision (ref files)
    assert status == fs.Ok
    replica_weather.store (ref s) "Calibration" shown (fs.any ()) fs.SYNC (request 5)
    push edits Edit { "offset", "1" }
    push edits Edit { "gain", "100" }
    publish (ref root) (ref s) "Calibration" (ref edits) 10
  }
  if PART == 1 then {
    write (ref files) Edit { "place", "52" } 1
    write (ref files) Edit { "color", "red" } 2
    push edits Edit { "gain", "110" }
    publish (ref root) (ref s) "Calibration" (ref edits) 10
    edits = buffer Edit
    push edits Edit { "unit", "degrees" }
    push edits Edit { "rules/frost", "degrees < 0" }
    publish (ref root) (ref s) "Main" (ref edits) 20
  }
  if PART == 2 then {
    write (ref files) Edit { "color", "green" } 1
    write (ref files) Edit { "rules/heat", "temp > 30" } 2
    push edits Edit { "offset", "5" }
    publish (ref root) (ref s) "Calibration" (ref edits) 10
  }
  if PART == 3 then {
    let place = fs.open (ref files) "place" fs.READ (fs.any ())
    let folder = fs.lookup (ref files) 1
    assert (fs.move (ref files) place folder "position" fs.EXCLUSIVE (request 1)).status == fs.Ok
    write (ref files) Edit { "color", "yellow" } 2
    write (ref files) Edit { "rules/wind", "temp < 5 and gusts" } 3
    push edits Edit { "gain", "90" }
    publish (ref root) (ref s) "Calibration" (ref edits) 10
  }
  if PART == 4 || PART == 6 then {
    choose (ref root) (ref s)
    rename (ref root) (ref s)
  }
  if PART == 5 then report (ref root) (ref s)
  print "replica: part " PART " done\n"
}
