-- Weather 100, A3 and B2 as folders on Garden's disk, each read through a
-- snapshot in place of an exact revision. The first boot prepares a
-- candidate and loses power. The second finishes the review.
const ICON str = "<svg/>\n"

-- Longer than one read or write of the filesystem.
const EDITED str = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 24 24\"><path d=\"M3 12a9 9 0 1 0 18 0 9 9 0 1 0-18 0M12 3v2M12 19v2M3 12h2M19 12h2M5.6 5.6l1.4 1.4M17 17l1.4 1.4M5.6 18.4l1.4-1.4M17 7l1.4-1.4\"/><circle cx=\"12\" cy=\"12\" r=\"4\"/><circle cx=\"12\" cy=\"12\" r=\"2\"/><circle cx=\"12\" cy=\"12\" r=\"1\"/></svg>\n"

fn mount rx rchan std.fs.Attach, first int = {
  var m = sys.fs.Mount { root = rx, first = first, last = first + 99 }
  m.filesystem[0] = 7
  m.epoch[0] = u64 first
  sys.fs.run m std.fs.Ok
}

fn save s ref std.fs.Session, path str, bytes str = {
  use std.fs
  let old = fs.open s path fs.READ (fs.any ())
  let expected = if old.status == fs.Ok then old.info.revision else fs.any ()
  if old.status == fs.Ok then fs_namespace.release s old.file
  assert sys.review.project.saved s path expected bytes == fs.Ok
}

fn base -> buffer byte = source_review.text "fn read -> int = 10\n\n" "const SCALE int = 1\n\nconst POLL int = 60\n\n" "fn display  -> int = read () * SCALE -- shown\n"

fn anna scale str -> buffer byte = {
  var line = buffer byte
  for b in "const SCALE int = " { push line b }
  for b in scale { push line b }
  for b in "\n\nconst POLL int = 60\n\n" { push line b }
  source_review.text line source_review.SHOWN "\nfn trend -> int = 1\n"
}

-- Exits with what the reviewed files hold. Nobody changes this one.
const APP str = "const ICON str = blob \"./weather/icon.svg\"\n\nfn main = exit (weather.display () + ICON.len)\n"

fn ben -> buffer byte = source_review.text "const SCALE int = 3\n\nconst POLL int = 30\n\n" source_review.SHOWN ""
fn settled -> buffer byte = source_review.text "const SCALE int = 4\n\nconst POLL int = 30\n\n" source_review.SHOWN "\nfn trend -> int = 1\n"
fn name i int -> str = if i == 0 then "w100" else if i == 1 then "a3" else if i == 2 then "b2" else "candidate"

-- The seed's files in order, six for each of four folders. Candidate
-- starts as a fork of A3.
fn seedpath i int -> buffer 64 byte = {
  var p = buffer 64 byte
  for b in name (i / 6) { push p b }
  for b in if i % 6 == 0 then "/weather.g" else if i % 6 == 1 then "/weather/icon.svg" else if i % 6 == 2 then "/notes.txt" else if i % 6 == 3 then "/bindings" else if i % 6 == 4 then "/weather/sensor.g" else "/app.g" {
    push p b
  }
  p
}

fn seedbody i int -> buffer byte = {
  let who = if i / 6 == 3 then 1 else i / 6
  if i % 6 == 0 then return if who == 0 then base () else if who == 1 then anna "2" else ben ()
  var out = buffer byte
  for b in if i % 6 == 1 then if who == 2 then EDITED else ICON else if i % 6 == 2 then if who == 0 then "old\n" else if who == 1 then "Anna\n" else "Ben\n" else if i % 6 == 3 then "G1\n" else if i % 6 == 4 then source_review.SENSOR else APP {
    push out b
  }
  out
}

fn reading v ref std.fs.Session, whole bool, out ref buffer byte = {
  trim out
  assert sys.review.project.read v whole out == std.fs.Ok
}

fn view root ref std.fs.Root, file int, editable bool -> std.fs.Session = {
  let status, grant = if editable then std.fs.subtree root file else std.fs.snapshot root file
  assert status == std.fs.Ok
  try grant
}

fn folder s ref std.fs.Session, i int -> std.fs.FileRef = {
  let f = fs_moves.reader s (name i)
  fs_namespace.release s f.file
  fs_aliases.reference f.info
}

fn stored s ref std.fs.Session, path str, out ref buffer byte = {
  var set = buffer byte
  assert sys.review.project.alone s path (ref set) == std.fs.Ok
  let f = try sys.review.file set 0
  trim out
  sys.review.put out set[f.bytes.start..f.bytes.end]
}

-- Install the reviewed files' program. Its hash is all a launch needs.
fn derive state ref sys.gateway.State, set str -> arr 32 byte = {
  var q = std.gateway.AskSource { kind = std.gateway.MsgSource, op = std.gateway.SourceDerive, text = u32 set.len, base = sha256 set }
  assert std.gateway.address (ref q) "" "" "app.main" ""
  var payload = buffer byte
  sys.review.put (ref payload) (encode q)[8..1384]
  sys.review.put (ref payload) set
  var out = sys.gateway.Output { }
  let r = sys.gateway.service.source.call state out payload
  let answer = state.service.answers.ready
  var reply = try answer
  if r.status != 0 then print reply.bytes[8..int r.bytes]
  assert r.status == 0 && r.bytes >= 72
  let hex = copy reply.bytes[8..72]
  state.service.answers.ready = Some reply
  sys.home.look.unhex hex
}

const RECORD str = "reviews-one"

-- One pass of a loop per step. G copies a function that waits into each
-- place that calls it, so each has one place here.
type Step = enum#byte Plan#0 | Written#1 | Reopened#2 | Edited#3 | Continued#4 | Moved#5

-- The first view of A3 outlives Anna's later save to the same folder.
-- When Main has A4, the candidate that has A3 is what joins it.
-- A second writing of the same plan finds nothing to do.
-- set still holds the candidate's whole files, the ones just checked.
fn steps state ref sys.gateway.State, root ref std.fs.Root, s ref std.fs.Session, first int, last int = {
  var a3 = buffer byte
  var set = buffer byte
  var saved = buffer byte
  var question = arr 32 byte
  var held = view root (folder s 1).file false
  for n in first..last {
    use sys.review sys.review.record std.fs
    let edited = n == int (byte Edited)
    let continued = n == int (byte Continued)
    let moved = n == int (byte Moved)
    if edited then save s "candidate/weather.g" (settled ())
    if continued then save s "a3/weather.g" (anna "6")
    if n == int (byte Reopened) then {
      stored s RECORD (ref saved)
      assert !record.read saved[0..saved.len - 1] && record.read saved
      assert record.current.phase == record.Open && record.rounds.len == 1
    }
    reading (ref held) false (ref set)
    if a3.len == 0 then review.put (ref a3) set else assert review.same a3 set
    review.reset ()
    for side in 0..5 {
      if side == 4 && !edited then break
      if side == 3 && (n == 0 || moved) then break
      if side == 1 && !moved || side == 0 && moved then {
        review.give side a3
        continue
      }
      var now = view root (folder s (if moved && side == 2 || side == 4 then 3 else side)).file false
      reading (ref now) (side == 4) (ref set)
      if side < 4 then review.give side set
    }
    assert source_review.ask state "" == 0
    if n == 0 then {
      let where = folder s 3
      record.start where where
      var pins = arr 3 arr 32 byte
      for i in 0..3 { pins[i] = sha256 review.revisions[review.sets[i].start..review.sets[i].end] }
      assert record.compare pins[0] pins[1] pins[2]
      trim set
      review.put (ref set) review.planned
      var work = view root where.file true
      var icons = view root (folder s 2).file false
      for _ in 0..2 { assert review.project.write (ref work) set (ref icons) == fs.Ok }
      record.current.phase = record.Open
    } else if n == int (byte Written) || n == int (byte Reopened) then {
      assert review.open () == 2 && !review.ready ()
      question = (source_review.item review.Conflict "weather.SCALE").key
      let icon = source_review.item review.FromSource "weather/icon.svg"
      assert EDITED.len > fs.CHUNK
      source_review.has icon review.CANDIDATE (sha256 EDITED)
      source_review.item review.Whole "notes.txt"
      print (if n == 1 then "review: prepared a candidate with two questions\n" else "review: reopened with the same two questions\n")
      for i in 0..3 {
        let r = record.rounds[0]
        let p = if i == 0 then r.base else if i == 1 then r.target else r.source
        assert review.same record.revisions[p.start..p.end] (sha256 review.revisions[review.sets[i].start..review.sets[i].end])
      }
    } else if edited then {
      let scale = source_review.item review.Conflict "weather.SCALE"
      assert review.same scale.key question && review.open () == 2
      review.decide (source_review.item review.Whole "notes.txt") review.Target
      assert !review.ready ()
      review.decide scale review.Edited
      assert review.ready ()
      print "review: settled both questions\n"
      save s "installed" (derive state set)
    } else if continued then {
      assert review.ready ()
      print "review: kept A3 while Anna went on\n"
    } else {
      let again = source_review.item review.Conflict "weather.SCALE"
      assert review.open () == 1
      source_review.has again review.BASE "const SCALE int = 2"
      source_review.has again review.TARGET "const SCALE int = 6"
      source_review.has again review.SOURCE "const SCALE int = 4"
      print "review: compared again after the target moved\n"
    }
    save s RECORD (record.write ())
  }
}

-- Each boot writes with its own File IDs, so count them on the disk.
fn boots_before -> int = {
  var nothing = arr 8 byte
  for n in 0..8 {
    let key = sha256 (encode n)
    if recordread key 0 nothing[0..0] == -66 then {
      assert recordstage 8 == 0 && recordwrite 0 "one boot" == 0 && recordfinish key >= 0
      return n
    }
  }
  panic "too many boots"
}

fn check state ref sys.gateway.State = {
  let past = boots_before ()
  let tx, rx = channel std.fs.Attach 1
  let _ = try spawn cell mount "project" rx (1000 + 100 * past)
  var root = std.fs.Root { tx }
  var s = fs_client.connected (ref root)
  if past == 0 then for i in 0..24 {
    if i % 6 == 0 then save (ref s) (name (i / 6)) "folder"
    if i != 4 then save (ref s) (seedpath i) (seedbody i)
  }
  if past == 2 then {
    var hash = buffer byte
    stored (ref s) "installed" (ref hash)
    var id = arr 32 byte
    std.blit id hash
    assert saved_program.launch state id >= 0
    print "review: launched by the reviewed hash\n"
    return
  }
  steps state (ref root) (ref s) (2 * past) (if past == 0 then 2 else 6)
}

fn main boots rchan sys.gateway.Boot = {
  var state = sys.gateway.State { boots = clone boots }
  for message in boots {
    var b = message
    let portgrant = b.port
    if b.kind == 7 then state.inspect.instance = b.instance else if b.kind == u32 sys.BootSource then {
      sys.gateway.sourceport (ref state) (try portgrant)
    } else if b.kind == u32 sys.BootInit then {
      let tx, rx = std.mailbox.packets (try portgrant)
      var checked = rx
      assert std.mailbox.valid checked
      state.service.initTx = Some tx
      state.service.initRx = Some checked
    } else if b.kind == u32 sys.BootAgent then {
      check (ref state)
      print "review: passed\n"
      let tx, rx = std.mailbox.split arr byte (try portgrant)
      var port = sys.gateway.Output { channel = Some tx }
      sys.gateway.run state port (Some rx)
      return
    }
  }
}
