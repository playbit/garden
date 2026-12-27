-- One review in a cell of its own, which sys.review nearly fills with its
-- comparison. It holds the project's root and asks Source through Home,
-- which shows what comes back and sends what a person decides.
--
-- Open brings a review to where a person can judge it, also one that was
-- interrupted or whose target changed. Accept keeps what the result has for
-- one question, and Mine and Theirs give the question to a side.
type Step = enum#u32 Open#0 | Accept#1 | Mine#2 | Theirs#3 | Publish#4

type Order = rec step Step, key arr 32 byte, holds arr 32 byte

-- source is the revision under review, which branch had when Home looked.
-- They and target are for a review that may be new, and a review that is
-- known needs none of them.
type Start = rec
  root std.fs.Root,
  id buffer 64 byte,
  target std.fs.FileRef,
  branch int,
  source std.fs.Digest,
  line relay.Line,
  orders rchan Order,
  reports wchan Report

-- The three digests name the revisions the report is about. rows says how
-- many rows are in the memory, their texts after them. stopped names what
-- stopped the review, file is its ID when it is a file with several versions,
-- and there the version that has it.
type Report = rec
  status std.fs.Status,
  stopped buffer 128 byte,
  file int,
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

-- The questions without an answer, also those with no room in the report.
global unanswered buffer arr 32 byte

-- Main has the result, as it was at had.
global over bool

global had arr 32 byte

fn main start Start = {
  use std.fs
  var s = start
  var root = fs.Root { clone s.root.tx }
  var line = relay.Line { clone s.line.asks, clone s.line.answers, clone s.line.answer }
  var port = if let p = relay.open (ref line) then p else {
    let _ = send s.reports Report { status = fs.Full }
    return
  }
  let status, grant = fs.session (ref root)
  if let session = grant then {
    var c = session
    let ready = begin (ref c) (ref root) (ref s)
    for order in s.orders {
      trim sys.review.project.stopped
      let judged = order.step == Publish && unchanged (ref root)
      let done = if ready != fs.Ok then ready else if judged then publish (ref c) (ref root) else run (ref c) (ref root) order (ref port)
      if !send s.reports (report (ref root) done) then return
    }
  } else {
    let _ = send s.reports Report { status = status }
  }
}

-- Saves made apart show together as one revision, which only the branch
-- can give. A single save can also be found by itself after a later one.
-- Conflict says that since Home looked more were made apart than one
-- revision can join.
fn begin c ref std.fs.Session, root ref std.fs.Root, start ref Start -> std.fs.Status = {
  use std.fs sys.review.branch
  if start.target.file == 0 then return branch.resume c start.id
  var bytes = buffer 80 byte
  let known, now = fs.selected c start.branch
  if known == fs.Full || known == fs.Invalid then return fs.Conflict
  if known == fs.Ok && std.ap.equal (sha256 now) start.source then bytes = now else {
    let status, grant = fs.exact root start.source
    if status != fs.Ok then return status
    var s = try grant
    let read, one = fs.revision (ref s)
    if read != fs.Ok then return read
    bytes = one
  }
  let made = branch.start c start.id start.target bytes
  if made == fs.Occupied then fs.Ok else made
}

-- Whether the result still is what was judged. After a later save it is
-- judged again first, and the person sees that before they finish.
fn unchanged root ref std.fs.Root -> bool = {
  let checked = sys.review.branch.checked
  checked.len > 0 && std.ap.equal (result root) (sha256 checked)
}

fn result root ref std.fs.Root -> arr 32 byte = {
  let file = sys.review.record.current.candidate.file
  if file == 0 then return arr 32 byte
  let status, bytes = sys.review.branch.showing root file
  if status == std.fs.Ok then sha256 bytes else arr 32 byte
}

-- A target that moved is no failure. Home sees its new revision and offers
-- to compare again.
fn publish c ref std.fs.Session, root ref std.fs.Root -> std.fs.Status = {
  had = sha256 sys.review.branch.checked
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
      had = result root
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
    if order.step != Open && order.step != Publish && !given then for item in review.items {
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
    gather c root i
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
  trim unanswered
  more = 0
}

-- Keep one comparison's items for the report. Open questions have half of
-- its room to themselves, so that answering some shows the next. One that
-- finds no room still counts. Several comparisons can have the same question.
fn gather c ref std.fs.Session, root ref std.fs.Root, i int = {
  use sys.review sys.review.record
  let j = joined i
  let mine = if j.first then Main else Result
  let theirs = if std.ap.equal (record.bytes j.took) (record.bytes record.current.source) then Source else Main
  for pass in 0..3 {
    for item in review.items {
      let asks = review.asks item
      let open = asks && !review.settled item
      if (if open then 0 else if asks then 1 else 2) != pass || !asks && i > 0 || asks && known item.key then continue
      if open then push unanswered item.key
      let path = review.texts[item.name.start..item.name.end]
      let share = if open then 1 else 2
      if rows.len >= ROWS / share || texts.len + 5 * PIECE > TEXTS / share then {
        more = more + 1
        continue
      }
      var row = Row { first = i == 0, mine = mine, theirs = theirs, header = item.header, kind = u32 item.kind, asks = asks, settled = !asks || review.settled item, key = item.key, holds = item.holds }
      row.name = keep path true
      let other = item.kind != review.Unread && !review.text path
      for side in 0..4 {
        let p = item.pieces[side]
        if !p.present then continue
        let digest = other && p.end - p.start == 32
        if !digest || !file c root i side path (ref row.pieces[side]) then row.pieces[side] = keep review.texts[p.start..p.end] true
      }
      if item.kind == review.Unread then row.pieces[review.CANDIDATE] = keep review.said true
      push rows row
    }
  }
}

fn known key arr 32 byte -> bool = {
  for row in rows { if row.asks && std.ap.equal row.key key then return true }
  for one in unanswered { if std.ap.equal one key then return true }
  false
}

-- Files other than G are compared by their digest. Show the text of one.
-- False if there is no such file, so that path names a definition.
fn file c ref std.fs.Session, root ref std.fs.Root, i int, side int, path str, out ref Piece -> bool = {
  use std.fs
  out.present = true
  let status, grant = fs.exact root (sha256 (selected c i side))
  if status != fs.Ok then return true
  var s = try grant
  var set = buffer byte
  let read = sys.review.project.alone (ref s) path (ref set)
  if read != fs.Ok then return read != fs.Missing
  let f = try sys.review.file set 0
  let bytes = set[f.bytes.start..f.bytes.end]
  let kept = keep bytes (plain bytes)
  out.readable = kept.readable
  out.cut = kept.cut
  out.start = kept.start
  out.end = kept.end
  true
}

-- What comparison i is of. The first has the inputs as they are now, and
-- after it come the joins, newest first.
fn joined i int -> sys.review.record.Join = {
  use sys.review.record
  if i > 0 then record.joins[record.joins.len - i] else record.Join { true, record.named sys.review.branch.main, record.current.source }
}

-- The revision that comparison i has on a side.
fn selected c ref std.fs.Session, i int, side int -> buffer 80 byte = {
  use sys.review.record sys.review
  if side == review.CANDIDATE then return record.bytes (record.named review.branch.checked)
  let j = joined i
  if side == review.BASE then {
    let _, both = std.fs.common c (record.bytes j.had) (record.bytes j.took)
    return both
  }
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
  if status == fs.Conflict then {
    e.there = holder ()
    e.file = apart.stopper stopped
  }
  if current.source.size > 0 then e.source = sha256 (review.record.bytes current.source)
  if over then {
    let one, main = branch.showing root current.target.file
    if one == fs.Ok then e.main = sha256 main
    e.result = had
  } else {
    if branch.main.len > 0 then e.main = sha256 branch.main
    if branch.checked.len > 0 then e.result = sha256 branch.checked
  }
  e.open = unanswered.len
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
