-- A test gateway asks the real Source cell about Weather 100, Anna's A3
-- and Ben's B2, held as sets. tests/source-review.py boots it.
const SENSOR str = "fn read -> int = 10\n"

const HEAD str = "-- Weather station\n\n"
const SHOWN str = "fn display  -> int = sensor.read () * SCALE -- shown\n"

fn weather side int, body str = {
  use sys.review
  var set = buffer byte
  review.add (ref set) "bindings" "G1\n"
  review.add (ref set) "weather.g" body
  if side != review.BASE then review.add (ref set) "weather/sensor.g" SENSOR
  review.give side set
}

fn text a str, b str, c str -> buffer byte = {
  var out = buffer byte
  sys.review.put (ref out) HEAD
  sys.review.put (ref out) a
  sys.review.put (ref out) b
  sys.review.put (ref out) c
  out
}

fn revisions = {
  sys.review.reset ()
  weather sys.review.BASE (text "fn read -> int = 10\n\n" "const SCALE int = 1\n\nconst POLL int = 60\n\n" "fn display  -> int = read () * SCALE -- shown\n")
  weather sys.review.TARGET (text "const SCALE int = 2\n\nconst POLL int = 60\n\n" SHOWN "\nfn trend -> int = 1\n")
  weather sys.review.SOURCE (text "const SCALE int = 3\n\nconst POLL int = 30\n\n" SHOWN "")
}

fn none -> sys.review.Picks = sys.review.Picks { }

fn one key arr 32 byte -> sys.review.Picks = {
  var out = sys.review.Picks { names = 1 }
  sys.review.put (ref out.keys) key
  out
}

fn ask state ref sys.gateway.State, picks sys.review.Picks -> int = send state (sys.review.request picks)

fn send state ref sys.gateway.State, body str -> int = {
  use sys.review sys.gateway.service
  let digest = sha256 body
  var out = sys.gateway.Output { }
  let began = monotime ()
  var r = service.SourceReply { }
  var sent = 0
  loop {
    let payload = std.gateway.review body digest sent
    r = service.source.call state out payload[8..payload.len]
    sent = std.gateway.next sent body.len
    if sent == body.len then break
    assert r.status == std.gateway.SOURCE_CONTINUE
  }
  let spent = monotime () - began
  review.begin ()
  if let reply = state.service.answers.ready then {
    let end = int r.bytes
    var pos = 0
    while pos < end {
      let size = int (load u32 reply.bytes (pos + 4))
      review.take (load u32 reply.bytes pos) reply.bytes[pos + 8..pos + 8 + size]
      pos = pos + 8 + size
    }
    state.service.answers.ready = Some reply
  }
  review.compared digest r.status
  print "review: status " r.status ", " review.items.len " items, " (review.open ()) " open, " body.len " bytes, " (int spent / 1000) " us\n"
  if review.said.len > 0 then print review.said[0..review.said.len]
  r.status
}

fn item kind sys.review.Kind, name str -> sys.review.Item = {
  for i in sys.review.items {
    if i.kind == kind && sys.review.same sys.review.texts[i.name.start..i.name.end] name then return i
  }
  panic "missing item"
}

fn has item sys.review.Item, side int, text str = {
  let p = item.pieces[side]
  assert p.present && sys.review.same sys.review.texts[p.start..p.end] text
}

fn file path str, text str = {
  let f = try sys.review.find sys.review.planned path
  assert sys.review.same sys.review.planned[f.bytes.start..f.bytes.end] text
}

fn theme side int, accent str, size str = weather side (text accent "\nconst HIGHLIGHT u32 = ACCENT\n\n" size)

fn constant name str -> sys.review.Constant = {
  for c in sys.review.constants {
    if sys.review.same sys.review.texts[c.name.start..c.name.end] name then return c
  }
  panic "missing constant"
}

fn worth c sys.review.Constant, side int, value str -> bool = {
  let v = c.value[side]
  v.present && sys.review.same sys.review.texts[v.start..v.end] value
}

-- Ben changes ACCENT, which HIGHLIGHT names. Anna writes 14 as 7 * 2. The
-- review has those two edits and no question. HIGHLIGHT is a consequence.
-- While a person types, what still checks has its value.
fn consequences state ref sys.gateway.State = {
  use sys.review
  review.reset ()
  theme review.BASE "const ACCENT u32 = 0x2F6FD0\n" "const FONT_SIZE int = 14\n"
  theme review.TARGET "const ACCENT u32 = 0x2F6FD0\n" "const FONT_SIZE int = 7 * 2\n"
  theme review.SOURCE "const ACCENT u32 = 0xFFD400\n" "const FONT_SIZE int = 14\n"
  for judging in 0..2 {
    if judging == 1 then theme review.CANDIDATE "const ACCENT u32 = 0xFFD400\n" "const FONT_SIZE int = 7 * 2\n"
    assert ask state (none ()) == 0 && review.open () == 0 && review.items.len == 3 && review.constants.len == 3
    item review.FromSource "weather.ACCENT"
    item review.FromTarget "weather.FONT_SIZE"
    item review.OnBoth "weather.sensor.read"
    let accent = constant "weather.ACCENT"
    assert review.effect accent review.TARGET == review.Changed && !review.consequence accent review.TARGET
    let highlight = constant "weather.HIGHLIGHT"
    for side in 0..4 {
      let w = highlight.written[side]
      assert w.present && review.same review.texts[w.start..w.end] "const HIGHLIGHT u32 = ACCENT"
    }
    assert worth highlight review.TARGET "3108816" && worth highlight review.CANDIDATE "16765952"
    assert review.consequence highlight review.TARGET && !review.consequence highlight review.SOURCE
    let size = constant "weather.FONT_SIZE"
    assert review.effect size review.SOURCE == review.Same && worth size review.CANDIDATE "14"
    assert !review.consequence size review.SOURCE && !review.consequence size review.TARGET
  }
  assert review.ready ()
  theme review.CANDIDATE "const ACCENT u32 = true\n" "const FONT_SIZE int = 15\n"
  assert ask state (none ()) == 1 && review.outcome == review.Unchecked
  let highlight = constant "weather.HIGHLIGHT"
  assert review.effect highlight review.TARGET == review.Unknown && review.consequence highlight review.TARGET
  assert worth (constant "weather.FONT_SIZE") review.CANDIDATE "15"
  theme review.TARGET "const ACCENT u32 = true\n" "const FONT_SIZE int = 7 * 2\n"
  theme review.CANDIDATE "const ACCENT u32 = true\n" "const FONT_SIZE int = 15\n"
  assert ask state (none ()) == 1
  let neither = constant "weather.HIGHLIGHT"
  assert review.effect neither review.TARGET == review.Unknown && !review.consequence neither review.TARGET
  assert review.consequence neither review.SOURCE
  print "review: told what an edit led to from the edits\n"
}

-- A person writes a third scale, then accepts it.
-- The accepted answer does not cover a later edit of it.
-- Errors and unreadable text stay the person's to edit or accept.
fn check state ref sys.gateway.State = {
  use sys.review
  revisions ()
  assert ask state (none ()) == 0 && review.outcome == review.Planned
  let scale = item review.Conflict "weather.SCALE"
  has scale review.BASE "const SCALE int = 1"
  has scale review.TARGET "const SCALE int = 2"
  has scale review.SOURCE "const SCALE int = 3"
  item review.FromTarget "weather.trend"
  item review.FromSource "weather.POLL"
  item review.OnBoth "weather.display"
  has (item review.Move "weather.read") review.TARGET "weather.sensor.read\n"
  assert review.open () == 1 && !review.ready ()
  file "weather/sensor.g" SENSOR
  file "weather.g" (text "const SCALE int = 2\n\nconst POLL int = 30\n\n" SHOWN "\nfn trend -> int = 1\n")
  print "review: retained the common move once, trend and the poll fix\n"
  assert ask state (one scale.key) == 0
  file "weather.g" (text "const SCALE int = 3\n\nconst POLL int = 30\n\n" SHOWN "\nfn trend -> int = 1\n")
  weather review.CANDIDATE (text "const SCALE int = 4\n\nconst POLL int = 30\n\n" SHOWN "\nfn trend -> int = 1\n")
  assert ask state (none ()) == 0 && review.open () == 1
  let edited = item review.Conflict "weather.SCALE"
  assert review.same edited.key scale.key && !review.same edited.holds scale.holds
  has edited review.CANDIDATE "const SCALE int = 4"
  review.decide edited review.Source
  assert !review.ready ()
  review.decide edited review.Target
  assert !review.ready ()
  review.decide edited review.Accepted
  assert review.ready ()
  review.release review.CANDIDATE
  assert !review.ready ()
  revisions ()
  weather review.CANDIDATE (text "const SCALE int = 5\n\nconst POLL int = 30\n\n" SHOWN "\nfn trend -> int = 1\n")
  assert ask state (none ()) == 0 && review.open () == 1 && !review.ready ()
  print "review: bound the decision to the candidate that was checked\n"
  revisions ()
  weather review.CANDIDATE (text "const SCALE int = true\n\nconst POLL int = 30\n\n" SHOWN "")
  assert ask state (none ()) == 1 && review.outcome == review.Unchecked && review.said.len > 0
  item review.Unread ""
  revisions ()
  weather review.CANDIDATE "fn ("
  assert ask state (none ()) == review.UNLIKE && review.outcome == review.Files
  item review.Whole "weather.g"
  item review.Unread ""
  assert !review.ready ()
  print "review: malformed candidates remain open\n"
}

-- A build makes the numbers in made, so the result lacks them. What is wrong
-- beside that is said too, and nothing is said of what is right.
fn beside state ref sys.gateway.State = {
  use sys.review
  review.reset ()
  for side in 0..4 {
    var set = buffer byte
    review.add (ref set) "app.g" (if side >= review.SOURCE then "fn main = exit (made.SIZE + half 2)\n\nfn half n int -> int = n / true\n" else "fn main = exit (made.SIZE + half 2)\n\nfn half n int -> int = n / 2\n")
    review.add (ref set) "bindings" "G1\n"
    review.give side set
  }
  assert ask state (none ()) == 1 && review.outcome == review.Unchecked && review.open () == 1
  item review.Unread ""
  item review.FromSource "app.half"
  assert review.same review.said "E007 app.main:1 Unresolved made.SIZE (pending)\nE008 app.half:1 Type expected int, got bool\n"
  print "review: named an error beside a name that a build makes\n"
}

-- One project's caller and the name it reads, which one side brings nearer.
fn caller side int, body str = {
  var set = buffer byte
  sys.review.add (ref set) "bindings" "G1\n"
  sys.review.add (ref set) "w.g" "fn read -> int = 1\n"
  sys.review.add (ref set) "w/a.g" body
  sys.review.give side set
}

-- A side's text with another meaning is not that side.
fn meanings state ref sys.gateway.State = {
  use sys.review
  trim review.decisions
  review.reset ()
  caller review.BASE "fn show -> int = read ()\n"
  caller review.TARGET "fn show  -> int = read ()\n"
  caller review.SOURCE "fn read -> int = 2\n\nfn show -> int = read ()\n"
  assert ask state (none ()) == 0
  var plan = buffer byte
  review.put (ref plan) review.planned
  review.give review.CANDIDATE plan
  assert ask state (none ()) == 0 && review.open () == 2
  review.decide (item review.Conflict "w.a.show") review.Target
  let nearer = item review.Rebound "w.a.show"
  review.decide nearer review.Target
  assert review.open () == 1
  review.decide nearer review.Accepted
  assert review.ready ()
  review.reset ()
  caller review.BASE "fn show -> int = 0\n"
  caller review.TARGET "fn show -> int = read ()\n"
  caller review.SOURCE "fn read -> int = 2\n\nfn show -> int = read ()\n"
  caller review.CANDIDATE "fn read -> int = 2\n\nfn show -> int = read ()\n"
  assert ask state (none ()) == 0 && review.open () == 1
  let same = item review.Conflict "w.a.show"
  review.decide same review.Source
  assert review.open () == 1
  review.decide same review.Accepted
  assert review.ready ()
  trim review.decisions
  print "review: told one text with two meanings apart\n"
}

-- An answer that arrives after an input changed says nothing about it.
fn late = {
  use sys.review
  revisions ()
  let digest = sha256 (review.request (none ()))
  weather review.TARGET "const SCALE int = 5\n"
  for n in 0..2 {
    if n == 1 then review.request (none ())
    review.begin ()
    review.compared digest 0
    assert review.outcome == review.Unasked && !review.ready ()
  }
  print "review: dropped a late answer\n"
}

-- Both changed a file Source does not read. Ben's comes into the plan.
fn whole state ref sys.gateway.State = {
  use sys.review
  var picks = review.Picks { }
  trim review.decisions
  for n in 0..2 {
    review.reset ()
    for side in 0..3 {
      var set = buffer byte
      review.add (ref set) "app.g" "fn main = exit 1\n"
      review.add (ref set) "bindings" "G1\n"
      review.add (ref set) "city.txt" (if side == 0 then "Oslo" else if side == 1 then "Bergen" else "Lund")
      review.add (ref set) "note.txt" (if side == 0 then "old" else if side == 1 then "Anna" else "Ben")
      review.give side set
    }
    assert ask state picks == 0
    file "city.txt" "Bergen"
    file "note.txt" (if n == 0 then "Anna" else "Ben")
    review.decide (item review.Whole "city.txt") review.Target
    review.decide (item review.Whole "note.txt") review.Source
    assert review.open () == 1 - n && !review.ready ()
    picks = review.picks ()
    assert picks.names == 0 && picks.keys.len == 32
  }
  trim review.decisions
  print "review: took one whole file from Ben\n"
}

-- Nothing is ready until this very candidate was compared.
fn unasked state ref sys.gateway.State = {
  use sys.review
  let good = text "const SCALE int = 4\n\nconst POLL int = 30\n\n" SHOWN "\nfn trend -> int = 1\n"
  trim review.decisions
  for n in 0..2 {
    revisions ()
    weather review.CANDIDATE (if n == 0 then good else "fn (")
    assert !review.ready ()
    if n == 0 then {
      assert ask state (none ()) == 0
      review.decide (item review.Conflict "weather.SCALE") review.Accepted
      assert review.ready ()
      weather review.CANDIDATE "fn ("
      assert !review.ready ()
    }
  }
  trim review.decisions
  print "review: an answer lapses when the files change\n"
}

-- Install a library in three versions, so bindings name real source.
fn library state ref sys.gateway.State, version int -> buffer byte = {
  use sys.review std.gateway
  var body = buffer byte
  review.put (ref body) "fn run n int = exit "
  digits (ref body) version
  push body 10
  var set = buffer byte
  review.add (ref set) "bindings" "G1\n"
  review.add (ref set) "lib.g" body
  var q = gateway.AskSource { kind = gateway.MsgSource, op = gateway.SourceDerive, text = u32 set.len, base = sha256 set }
  assert gateway.address (ref q) "" "" "lib.run" ""
  var payload = buffer byte
  review.put (ref payload) (encode q)[8..1384]
  review.put (ref payload) set
  var out = sys.gateway.Output { }
  let r = sys.gateway.service.source.call state out payload
  let answer = state.service.answers.ready
  var reply = try answer
  if r.status != 0 then print reply.bytes[8..int r.bytes]
  assert r.status == 0
  var line = buffer byte
  review.put (ref line) "G1\nlib.run "
  review.put (ref line) reply.bytes[8..72]
  push line 10
  state.service.answers.ready = Some reply
  line
}

fn bound side int, bindings str = {
  var set = buffer byte
  sys.review.add (ref set) "a" "One letter, which is a file like any other"
  sys.review.add (ref set) "app.g" "fn main = lib.run 1\n"
  sys.review.add (ref set) "bindings" bindings
  sys.review.give side set
}

-- Each side moved the project to its own version of a library.
fn libraries state ref sys.gateway.State = {
  use sys.review
  var lines = buffer byte
  for v in 1..4 { review.put (ref lines) (library state v) }
  let n = lines.len / 3
  var picked = arr 32 byte
  for turn in 0..3 {
    review.reset ()
    for side in 0..3 {
      bound side (if turn == 2 && side == 2 then "G1\nlib.run 0000000000000000000000000000000000000000000000000000000000000000\n" else lines[n * side..n * side + n])
    }
    let status = ask state (if turn == 1 then one picked else none ())
    if turn == 2 then {
      assert status == 2 && review.outcome == review.Unavailable && review.items.len == 0
      continue
    }
    assert status == 0
    let asked = item review.Conflict "lib.run"
    has asked review.BASE lines[11..75]
    has asked review.SOURCE lines[2 * n + 11..2 * n + 75]
    file "bindings" (if turn == 0 then lines[n..2 * n] else lines[2 * n..3 * n])
    picked = asked.key
  }
  print "review: asked which library, and stopped without one\n"
}

-- One side deletes an icon that the other starts to use.
fn icons side int = {
  var set = buffer byte
  sys.review.add (ref set) "app.g" (if side == 2 then "const ICON str = blob \"./icon.png\"\n\nfn main = exit ICON.len\n" else "fn main = exit 1\n")
  sys.review.add (ref set) "bindings" "G1\n"
  if side != 1 && side != 3 then sys.review.add (ref set) "icon.png" (sha256 "icon")
  sys.review.give side set
}

fn deleted state ref sys.gateway.State = {
  use sys.review
  review.reset ()
  for side in 0..3 { icons side }
  assert ask state (none ()) == 0 && review.outcome == review.Planned && !review.ready ()
  var plan = buffer byte
  review.put (ref plan) review.planned
  review.give review.CANDIDATE plan
  assert ask state (none ()) == review.UNLIKE && review.outcome == review.Files && !review.ready ()
  print "review: a plan without its icon is not ready\n"
}

-- Notes alone are nothing that Source reads. Nobody may lose them, or the G
-- that a candidate no longer has, without a question.
fn notes state ref sys.gateway.State = {
  use sys.review
  for bare in 0..5 {
    review.reset ()
    trim review.decisions
    for side in 0..4 {
      var set = buffer byte
      if bare != 4 && bare != side then {
        review.add (ref set) "app.g" (if side == 2 then "fn main = exit 2\n" else "fn main = exit 1\n")
        review.add (ref set) "bindings" "G1\n"
      }
      review.add (ref set) "note.txt" (if side == 0 then "old" else if side == 1 then "Anna" else "Ben")
      review.give side set
    }
    let _ = ask state (none ())
    assert review.outcome == review.Files && !review.ready ()
    review.decide (item review.Whole "note.txt") review.Source
    assert review.ready () == (bare == 4)
    if bare == 3 then { let _ = item review.FromSource "app.g" }
  }
  trim review.decisions
  print "review: files without G are compared as files\n"
}

fn destination side int, path str, body str = {
  var set = buffer byte
  sys.review.add (ref set) "bindings" "G1\n"
  sys.review.add (ref set) "w.g" (if path.len == 0 then "fn read -> int = 1\n\nfn on -> int = 1\n" else "fn on -> int = 1\n")
  if path.len > 0 then sys.review.add (ref set) path body
  sys.review.give side set
}

-- Both sides dropped a name that nothing calls and each has its own new
-- one. No text conflicts, and only a person knows what was meant.
fn destinations state ref sys.gateway.State = {
  use sys.review
  review.reset ()
  destination review.BASE "" ""
  destination review.TARGET "w/sensor.g" "fn read -> int = 1\n"
  destination review.SOURCE "w/device.g" "fn read -> int = 2\n"
  assert ask state (none ()) == 0 && review.open () == 1
  let asked = item review.Competing "w.read"
  has asked review.TARGET "w.sensor.read\n"
  has asked review.SOURCE "w.device.read\n"
  print "review: asked about two destinations with no caller\n"
}

-- One project that shows a reviewer every kind of item. Home can draw it
-- from sys.review.items. Ben's card says unit and meant weather.unit.
-- Anna added a nearer one. Neither edited the other's file.
-- One question lists every dropped name beside each side's new ones.
fn every state ref sys.gateway.State = {
  use sys.review
  revisions ()
  for side in 0..3 { crowd side }
  assert ask state (none ()) == 0 && review.open () == 4
  item review.Conflict "weather.SCALE"
  let wind = item review.Competing "weather.read"
  has wind review.BASE "weather.read\nweather.wind\n"
  has wind review.TARGET "weather.trend\nweather.north.wind\nweather.panel.unit\n"
  has wind review.SOURCE "weather.panel.card.label\nweather.south.wind\n"
  let card = item review.Rebound "weather.panel.card.label"
  has card review.SOURCE "fn label -> int = unit ()"
  let icon = item review.Whole "weather/icon.svg"
  has icon review.TARGET "Anna's"
  has icon review.CANDIDATE "Anna's"
  let trend = item review.FromTarget "weather.trend"
  assert !trend.pieces[review.BASE].present && !trend.pieces[review.SOURCE].present
  item review.FromSource "weather.POLL"
  item review.OnBoth "weather.display"
  item review.Move "weather.read"
  print "review: showed every kind of item\n"
}

-- One file of a project whose G is in src. Only that is compared by
-- definition, and every name is the file's own in the project.
fn nested side int, out ref buffer byte, path str = {
  use sys.review
  let ours = side == review.TARGET
  let theirs = side == review.SOURCE
  if review.same path "src/app.g" then review.add out path (if theirs then "-- Ben's\n\nconst ICON str = blob \"./app/icon.png\"\n\nfn main = exit (ICON.len + w.read ())\n" else "-- Shared\n\nconst ICON str = blob \"./app/icon.png\"\n\nfn main = exit (ICON.len + w.read ())\n")
  if review.same path "src/w.g" then review.add out path (if ours then "fn read -> int = 2\n" else if theirs then "fn read -> int = 3\n" else "fn read -> int = 1\n")
  if review.same path "src/bindings" then review.add out path "G1\n"
  if review.same path "src/app/icon.png" then review.add out path (if theirs then "Ben's icon" else "icon")
  if review.same path "docs/notes.md" then review.add out path (if ours then "Anna's notes" else "notes")
  if review.same path "bindings" || review.same path "lang/broken.g" then review.add out path (if ours then "fn (" else "fn ((")
}

-- A tree that is laid out as Garden's is. The G beside src is not compiled.
fn folders state ref sys.gateway.State = {
  use sys.review
  review.reset ()
  trim review.decisions
  for c in "src/" { push review.top c }
  for side in 0..3 {
    var set = buffer byte
    nested side (ref set) "bindings"
    nested side (ref set) "docs/notes.md"
    nested side (ref set) "lang/broken.g"
    nested side (ref set) "src/app.g"
    nested side (ref set) "src/app/icon.png"
    nested side (ref set) "src/bindings"
    nested side (ref set) "src/w.g"
    review.give side set
  }
  assert ask state (none ()) == 0 && review.outcome == review.Planned && review.open () == 1
  has (item review.Conflict "w.read") review.SOURCE "fn read -> int = 3"
  item review.FromSource "src/app/icon.png"
  item review.FromTarget "docs/notes.md"
  item review.FromTarget "lang/broken.g"
  item review.FromTarget "bindings"
  assert (item review.FromSource "src/app.g").header
  file "src/app.g" "-- Ben's\n\nconst ICON str = blob \"./app/icon.png\"\n\nfn main = exit (ICON.len + w.read ())\n"
  file "src/app/icon.png" "Ben's icon"
  file "docs/notes.md" "Anna's notes"
  file "lang/broken.g" "fn ("
  file "src/w.g" "fn read -> int = 2\n"
  var plan = buffer byte
  review.put (ref plan) review.planned
  review.give review.CANDIDATE plan
  assert ask state (none ()) == 0 && review.outcome == review.Compared
  review.decide (item review.Conflict "w.read") review.Target
  assert review.ready ()
  trim review.decisions
  print "review: compared a tree whose G is in a folder\n"
  moved state
}

-- A result whose G left that folder. What Source says is then about its own
-- plan, whose unresolved name is no reason for comparing whole files.
fn moved state ref sys.gateway.State = {
  use sys.review
  review.reset ()
  for c in "src/" { push review.top c }
  for side in 0..4 {
    let out = side == review.CANDIDATE
    var set = buffer byte
    review.add (ref set) (if out then "app.g" else "src/app.g") (if side == review.SOURCE then "fn main = exit platform.B\n" else "fn main = exit platform.A\n")
    review.add (ref set) (if out then "bindings" else "src/bindings") "G1\n"
    review.give side set
  }
  assert ask state (none ()) == 1 && review.outcome == review.Files && review.said.len == 0
  let _ = item review.Unread ""
  print "review: gave no reason of Source's for a result whose G moved\n"
}

-- A file can go without its bytes only if the base has one by its path.
fn shared state ref sys.gateway.State = {
  use sys.review
  revisions ()
  weather review.SOURCE (text "fn read -> int = 10\n\n" "const SCALE int = 1\n\nconst POLL int = 60\n\n" "fn display  -> int = read () * SCALE -- shown\n")
  var body = buffer byte
  review.put (ref body) (review.request (none ()))
  assert send state body == 0
  var changed = 0
  for i in 24..body.len - 17 {
    if load u32 body (i + 4) != review.ABSENT || !review.same body[i + 8..i + 17] "weather.g" then continue
    body[i + 8] = 120
    changed = changed + 1
  }
  assert changed == 1 && send state body < 0
  print "review: refused a file that the base does not have\n"
}

-- Add the rest of that project to one of the three revisions.
fn crowd side int = {
  use sys.review
  let old = review.entries[review.seek side "weather.g"].bytes
  var body = buffer byte
  review.put (ref body) review.revisions[old.start..old.end]
  review.put (ref body) "\nfn unit -> int = 1\n"
  if side == review.BASE then review.put (ref body) "\nfn wind -> int = 4\n"
  var set = buffer byte
  review.add (ref set) "bindings" "G1\n"
  review.add (ref set) "weather.g" body
  review.add (ref set) "weather/icon.svg" (if side == review.BASE then "old" else if side == review.TARGET then "Anna's" else "Ben's")
  if side == review.TARGET then {
    review.add (ref set) "weather/north.g" "fn wind -> int = 4\n"
    review.add (ref set) "weather/panel.g" "fn unit -> int = 2\n"
  }
  if side == review.SOURCE then review.add (ref set) "weather/panel/card.g" "fn label -> int = unit ()\n"
  if side != review.BASE then review.add (ref set) "weather/sensor.g" SENSOR
  if side == review.SOURCE then review.add (ref set) "weather/south.g" "fn wind -> int = 5\n"
  review.give side set
}

const NOTE str = "-- What this definition is for, in enough words to fill a project. What this definition is for, in enough words to fill a project. What this definition is for, in enough words to fill a project. What this definition is for, in enough words to fill a project.\n"

-- A project past one request, so its text goes to Source in pieces. Each
-- side changes one definition in a file of its own.
fn large state ref sys.gateway.State = {
  use sys.review
  review.reset ()
  for side in 0..3 {
    var set = buffer byte
    review.add (ref set) "bindings" "G1\n"
    for f in 0..40 {
      var body = buffer byte
      for d in 0..40 {
        review.put (ref body) NOTE
        review.put (ref body) "fn value"
        digits (ref body) (1000 + d)
        review.put (ref body) " -> int = "
        digits (ref body) (if side == 1 && f == 3 && d == 7 || side == 2 && f == 30 && d == 9 then 5000 else 1000 + f)
        review.put (ref body) "\n\n"
      }
      var path = buffer byte
      push path 109
      digits (ref path) (1000 + f)
      for b in ".g" { push path b }
      review.add (ref set) path body
    }
    review.give side set
  }
  let kept = review.revisions.len
  for _ in 0..3 {
    assert ask state (none ()) == 0 && review.items.len == 2 && review.changes.len == 1 && review.open () == 0 && review.revisions.len == kept
  }
  print "review: compared a project in pieces\n"
}

-- 14 functions that each may call the one before it twice and suspend:
-- 16,384 places to wait if every call were written out in its caller. Anna
-- edits the first and Ben the last. What they make together is checked
-- without writing it out, and a program that cannot start is still refused.
fn chain side int, entry str = {
  use sys.review
  var body = buffer byte
  review.put (ref body) (if side == review.TARGET then "fn s1000 x int -> int = { yield (); x + 2 }\n\n" else "fn s1000 x int -> int = { yield (); x + 1 }\n\n")
  for i in 1..15 {
    review.put (ref body) "fn s"
    digits (ref body) (1000 + i)
    review.put (ref body) " x int -> int = if x < 3 then s"
    digits (ref body) (999 + i)
    review.put (ref body) " (x + 1) else s"
    digits (ref body) (999 + i)
    review.put (ref body) (if side == review.SOURCE && i == 14 then " (x - 2)\n\n" else " (x - 1)\n\n")
  }
  review.put (ref body) entry
  var set = buffer byte
  review.add (ref set) "bindings" "G1\n"
  review.add (ref set) "chain.g" body
  review.give side set
}

fn chains state ref sys.gateway.State = {
  for n in 0..2 {
    sys.review.reset ()
    trim sys.review.decisions
    for side in 0..3 {
      chain side (if n == 0 then "fn main = exit (s1014 5)\n" else "type Work = rec work task int\n\nfn main w Work = drop w\n")
    }
    assert ask state (none ()) == n && sys.review.items.len == 2 + n && sys.review.open () == n
  }
  print "review: checked a merge of 14 branching functions\n"
}

fn digits out ref buffer byte, n int = {
  var by = 1000
  while by > 0 {
    push out (byte (48 + n / by % 10))
    by = by / 10
  }
}

fn main boots rchan sys.gateway.Boot = {
  var state = sys.gateway.State { boots = clone boots }
  for message in boots {
    var b = message
    let portgrant = b.port
    if b.kind == 7 then state.inspect.instance = b.instance else if b.kind == u32 sys.BootSource then {
      sys.gateway.sourceport (ref state) (try portgrant)
    } else if b.kind == u32 sys.BootAgent then {
      check (ref state)
      consequences (ref state)
      beside (ref state)
      late ()
      whole (ref state)
      meanings (ref state)
      destinations (ref state)
      every (ref state)
      folders (ref state)
      shared (ref state)
      large (ref state)
      chains (ref state)
      unasked (ref state)
      libraries (ref state)
      deleted (ref state)
      notes (ref state)
      print "review: passed\n"
      let tx, rx = std.mailbox.split arr byte (try portgrant)
      var port = sys.gateway.Output { channel = Some tx }
      sys.gateway.run state port (Some rx)
      return
    }
  }
}
