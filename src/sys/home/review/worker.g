-- One review in a cell of its own, which sys.review nearly fills with its
-- comparison. It holds the project's root and asks Source through Home,
-- which shows what comes back and sends what a person decides.
--
-- Open brings a review to where a person can judge it, also one that was
-- interrupted or whose target changed. Accept keeps what the result has for
-- one question, and Mine and Theirs give the question to a side.
type Step = enum#u32 Open#0 | Accept#1 | Mine#2 | Theirs#3 | Publish#4

type Order = rec step Step, key arr 32 byte, holds arr 32 byte

-- source is the revision under review. It and target are for a review
-- that may be new, and a review that is known needs neither.
type Start = rec
  root std.fs.Root,
  id buffer 64 byte,
  target std.fs.FileRef,
  source std.fs.Digest,
  line relay.Line,
  orders rchan Order,
  reports wchan Report

-- The three digests name the revisions the report is about. rows says how
-- many rows are in the memory, their texts after them. stopped names what
-- stopped the review, and there the version that has it.
type Report = rec
  status std.fs.Status,
  stopped buffer 128 byte,
  there Version,
  memory opt cap Memory,
  size int,
  candidate std.fs.FileRef,
  main arr 32 byte,
  source arr 32 byte,
  result arr 32 byte,
  rows int,
  more int,
  open int,
  ready bool,
  finished bool

type Version = enum#u32 Unknown#0 | Main#1 | Source#2 | Result#3

-- The beginning of a text in the report. Bytes that are no text only say
-- that the version has them.
type Piece = rec
  present bool,
  readable bool,
  cut bool,
  start int,
  end int

-- One item. mine and theirs say whose text its two sides are. In the first
-- comparison they are what the target and the reviewed branch have, and
-- either can be taken. Another one asks about what the result took in
-- before.
type Row = rec
  first bool,
  mine Version,
  theirs Version,
  header bool,
  kind u32,
  asks bool,
  settled bool,
  key arr 32 byte,
  holds arr 32 byte,
  name Piece,
  pieces arr 4 Piece

const ROWS int = 48
const TEXTS int = 49152
const PIECE int = 1200

global rows buffer ROWS Row
global texts buffer TEXTS byte
global more int

-- Main has the result.
global over bool

fn main start Start = {
  use std.fs
  var root = fs.Root { clone start.root.tx }
  var line = relay.Line { clone start.line.asks, clone start.line.answers, clone start.line.answer }
  var port = if let p = relay.open (ref line) then p else {
    let _ = send start.reports Report { status = fs.Full }
    return
  }
  let status, grant = fs.session (ref root)
  if let session = grant then {
    var c = session
    let ready = begin (ref c) (ref root) start.id start.target start.source
    for order in start.orders {
      trim sys.review.project.stopped
      let done = if ready != fs.Ok then ready else if order.step == Publish then publish (ref c) (ref root) else run (ref c) (ref root) order (ref port)
      if !send start.reports (report (ref root) done) then return
    }
  } else {
    let _ = send start.reports Report { status = status }
  }
}

fn begin c ref std.fs.Session, root ref std.fs.Root, id str, target std.fs.FileRef, source std.fs.Digest -> std.fs.Status = {
  use std.fs sys.review.branch
  if target.file == 0 then return branch.resume c id
  let status, grant = fs.exact root source
  if status != fs.Ok then return status
  var s = try grant
  let read, bytes = fs.revision (ref s)
  if read != fs.Ok then return read
  let made = branch.start c id target bytes
  if made == fs.Occupied then fs.Ok else made
}

-- A target that moved is no failure. Home sees its new revision and offers
-- to compare again.
fn publish c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  let done = sys.review.branch.publish c root
  if done == std.fs.Ok then over = true
  if done == std.fs.Conflict then std.fs.Ok else done
}

-- What to do before the next question for Source, and what it is for.
type Stage = enum#byte Looking#0 | Planning#1 | Judging#2 | Giving#3

-- Every wait on Source is in this one loop, since G copies a function that
-- waits into each place that calls it. An answer counts only for what the
-- person saw. An edit since then asks again.
fn run c ref std.fs.Session, root ref std.fs.Root, order Order, port ref relay.Port -> std.fs.Status = {
  use sys.review std.fs
  var stage = Looking
  var i = 0
  var given = false
  var answered = false
  for _ in 0..review.record.JOINS * 8 {
    use sys.review.branch
    if stage == Looking then {
      let known = branch.look c root
      over = known == fs.End
      if over then {
        clear ()
        return fs.Ok
      }
      if known != fs.Ok && known != fs.Busy then return known
      if known == fs.Busy then {
        let made = branch.prepare c root
        if made == fs.End && review.record.current.candidate.file != 0 then continue
        if made != fs.Ok then return made
        stage = Planning
      } else {
        clear ()
        stage = Judging
        i = 0
      }
    }
    if stage == Judging then {
      let read = branch.load c root i
      if read != fs.Ok then return read
    }
    if stage == Giving then {
      let next = branch.retake c root
      if next == fs.End then {
        let made = branch.settle c root
        if made != fs.Ok then return made
        stage = Looking
        continue
      }
      if next != fs.Ok then return next
    }
    var picks = review.Picks { }
    if stage != Judging then picks = branch.wanted
    if !relay.compare port picks then return fs.Unavailable
    if stage == Giving then continue
    if stage == Planning then {
      let made = branch.settle c root
      if made != fs.Ok then return made
      stage = Looking
      continue
    }
    if order.step != Open && !given then for item in review.items {
      if !std.ap.equal item.key order.key || !std.ap.equal item.holds order.holds then continue
      if order.step == Accept then {
        review.decide item review.Accepted
        answered = true
        continue
      }
      let taken = branch.take item (if order.step == Mine then review.Target else review.Source)
      if taken != fs.Ok then return taken
      given = true
      break
    }
    if given && branch.planning != branch.Nothing then {
      stage = Giving
      continue
    }
    gather root i
    let _ = branch.judged ()
    i = i + 1
    if i < branch.count () then continue
    return if answered || given then branch.keep c else fs.Ok
  }
  fs.Busy
}

fn clear = {
  trim rows
  trim texts
  more = 0
}

-- Keep one comparison's items for the report. A question has the first
-- claim on its room, and one that finds none still counts as open. Several
-- comparisons can have the same question.
fn gather root ref std.fs.Root, i int = {
  use sys.review sys.review.record
  let j = joined i
  let mine = if j.first then Main else Result
  let theirs = if std.ap.equal (record.bytes j.took) (record.bytes record.current.source) then Source else Main
  for pass in 0..2 {
    for item in review.items {
      let asks = review.asks item
      if asks != (pass == 0) || !asks && i > 0 || asks && known item.key then continue
      let path = review.texts[item.name.start..item.name.end]
      if rows.len >= (if asks then ROWS else ROWS / 2) || texts.len + 5 * PIECE > TEXTS then {
        more = more + 1
        continue
      }
      var row = Row { first = i == 0, mine = mine, theirs = theirs, header = item.header, kind = u32 item.kind, asks = asks, settled = !asks || review.settled item, key = item.key, holds = item.holds }
      row.name = keep path true
      let bytes = item.kind == review.Whole && !review.text path
      for side in 0..4 {
        let p = item.pieces[side]
        if !p.present then continue
        if !bytes then row.pieces[side] = keep review.texts[p.start..p.end] true else if side != review.BASE then file root i side path (ref row.pieces[side])
      }
      if item.kind == review.Unread then row.pieces[review.CANDIDATE] = keep review.said true
      push rows row
    }
  }
}

fn known key arr 32 byte -> bool = {
  for row in rows { if row.asks && std.ap.equal row.key key then return true }
  false
}

-- Source compares other files by their identity. Show their text.
fn file root ref std.fs.Root, i int, side int, path str, out ref Piece = {
  let status, grant = std.fs.exact root (sha256 (selected i side))
  if status != std.fs.Ok then return
  var s = try grant
  var set = buffer byte
  if sys.review.project.alone (ref s) path (ref set) != std.fs.Ok then return
  let f = try sys.review.file set 0
  let bytes = set[f.bytes.start..f.bytes.end]
  out.present = true
  let kept = keep bytes (plain bytes)
  out.readable = kept.readable
  out.cut = kept.cut
  out.start = kept.start
  out.end = kept.end
}

-- What comparison i is of. The first has the inputs as they are now, and
-- after it come the joins, newest first.
fn joined i int -> sys.review.record.Join = {
  use sys.review.record
  if i > 0 then record.joins[record.joins.len - i] else record.Join { true, record.named sys.review.branch.main, record.current.source }
}

-- The revision that comparison i has on a side.
fn selected i int, side int -> buffer 80 byte = {
  use sys.review.record sys.review
  if side == review.CANDIDATE then return record.bytes (record.named review.branch.checked)
  let j = joined i
  record.bytes (if side == review.TARGET then j.had else j.took)
}

fn plain bytes str -> bool = {
  for b in bytes { if b == 0 then return false }
  true
}

-- The beginning of one text. The whole of it is in the version's file.
fn keep text str, readable bool -> Piece = {
  var p = Piece { present = true, readable = readable, start = texts.len }
  if readable then {
    let n = look.fit text PIECE
    p.cut = n < text.len
    for b in text[0..n] { push texts b }
  }
  p.end = texts.len
  p
}

fn report root ref std.fs.Root, status std.fs.Status -> Report = {
  use sys.review.branch sys.review std.fs
  let current = review.record.current
  var e = Report { status = status, candidate = current.candidate, rows = rows.len, more = more, finished = over }
  let stopped = review.project.stopped[0..review.project.stopped.len]
  for b in stopped[0..look.fit stopped 128] { push e.stopped b }
  if status == fs.Conflict then e.there = holder ()
  if current.source.size > 0 then e.source = sha256 (review.record.bytes current.source)
  if over then {
    let one, main = branch.showing root current.target.file
    let two, result = branch.showing root current.candidate.file
    if one == fs.Ok then e.main = sha256 main
    if two == fs.Ok then e.result = sha256 result
  } else {
    if branch.main.len > 0 then e.main = sha256 branch.main
    if branch.checked.len > 0 then e.result = sha256 branch.checked
  }
  for row in rows { if row.asks && !row.settled then e.open = e.open + 1 }
  e.ready = !over && branch.passed.len > 0
  for p in branch.passed { if !p then e.ready = false }
  var bytes = buffer byte
  for row in rows { review.put (ref bytes) (encode row) }
  review.put (ref bytes) texts
  if bytes.len > 0 then e.memory = lent bytes
  e.size = bytes.len
  let kept = if e.memory then true else bytes.len == 0
  if !kept then {
    e.status = fs.Full
    e.rows = 0
  }
  e
}

fn lent bytes str -> opt cap Memory = {
  let made = memcreate ((bytes.len + 4095) / 4096 * 4096)
  let memory = if let m = made then m else return None
  if memwrite memory 0 bytes then Some memory else None
}

-- The version that has the file which stopped the review.
fn holder -> Version = match sys.review.branch.stopped_in {
  sys.review.TARGET => Main
  sys.review.SOURCE => Source
  sys.review.CANDIDATE => Result
  _ => Unknown
}
