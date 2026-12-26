-- One review in a cell of its own, which sys.review nearly fills with its
-- comparison. It holds the project's root. Home sends its questions on to
-- Source, shows what comes back and sends what a person decides.
--
-- Open brings a review to where a person can judge it, also one that was
-- interrupted. Compare takes in what Main became. Accept keeps what the
-- result has for one question.
type Step = enum#u32 Open#0 | Compare#1 | Accept#2 | Publish#3

type Order = rec
  step Step,
  round int,
  key arr 32 byte,
  holds arr 32 byte

-- source is the revision under review. It and target are for a review
-- that may be new, and a review that is known needs neither.
type Start = rec
  root std.fs.Root,
  id buffer 64 byte,
  target std.fs.FileRef,
  source std.fs.Digest,
  answer cap Memory,
  orders rchan Order,
  answers rchan int,
  events wchan Event

-- What Home should do with the first size bytes of memory: send them to
-- Source, or show the report they hold. The memory comes along once. Only
-- the cell that made a memory can write in it, so Home answers in its own,
-- with records of a kind, a length and the bytes.
type Event = rec
  asks bool,
  memory opt cap Memory,
  size int,
  digest arr 32 byte,
  flags u32,
  report Report

-- The three digests name the revisions the report is about. rows says how
-- many rows are in the memory, their texts after them.
type Report = rec
  status std.fs.Status,
  stopped buffer 128 byte,
  candidate std.fs.FileRef,
  main arr 32 byte,
  source arr 32 byte,
  result arr 32 byte,
  rows int,
  more int,
  open int,
  ready bool,
  finished bool

-- The beginning of a text in the report. Bytes that are no text only say
-- that the version has them.
type Piece = rec
  present bool,
  readable bool,
  cut bool,
  start int,
  end int

-- One item of a comparison. In the first, the two sides are what the target
-- and the reviewed branch had. In a later one they are the result as it was
-- and what the target became.
type Row = rec
  round int,
  first bool,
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

-- An answer can be longer than the longest request.
const ASKED int = 1048576

const ANSWERED int = 4194304

-- What this cell writes and what it reads.
type Shared = rec out cap Memory, answer cap Memory

global rows buffer ROWS Row
global texts buffer TEXTS byte
global more int
global offered buffer 80 byte

-- The comparison to judge next.
global judging int

fn main start Start = {
  use std.fs
  var root = fs.Root { clone start.root.tx }
  let memory = if let made = memcreate ASKED then made else {
    let _ = send start.events Event { report = Report { status = fs.Full } }
    return
  }
  var m = Shared { memory, clone start.answer }
  if !send start.events Event { memory = Some (clone m.out) } then return
  let status, grant = fs.session (ref root)
  if let session = grant then {
    var c = session
    let ready = begin (ref c) (ref root) start.id start.target start.source
    for order in start.orders {
      trim sys.review.project.stopped
      let done = if ready != fs.Ok then ready else if order.step == Publish then sys.review.branch.publish (ref c) (ref root) else run (ref c) (ref root) order (ref m) (clone start.answers) (clone start.events)
      if !report (ref c) (ref root) done (ref m) (clone start.events) then return
    }
  } else {
    let _ = send start.events Event { report = Report { status = status } }
  }
}

fn begin c ref std.fs.Session, root ref std.fs.Root, id str, target std.fs.FileRef, source std.fs.Digest -> std.fs.Status = {
  use std.fs sys.review.branch
  let made = if target.file == 0 then branch.resume c id else branch.start c id target
  if made == fs.Occupied || made != fs.Ok || target.file == 0 then return if made == fs.Occupied then fs.Ok else made
  let status, grant = fs.exact root source
  if status != fs.Ok then return status
  var s = try grant
  let read, bytes = fs.revision (ref s)
  for b in bytes { push offered b }
  read
}

-- Every wait on Source is in this one loop, since G copies a function that
-- waits into each place that calls it.
-- Only what the person saw. An edit since then asks again.
fn run c ref std.fs.Session, root ref std.fs.Root, order Order, m ref Shared, answers rchan int, events wchan Event -> std.fs.Status = {
  use sys.review std.fs sys.review.record
  var again = order.step == Compare
  judging = -1
  for _ in 0..record.ROUNDS * 8 {
    use sys.review.branch
    if again || branch.pending () >= 0 || record.rounds.len == 0 then {
      let made = branch.prepare c root offered
      again = false
      judging = -1
      if made == fs.End && record.rounds.len > 0 then continue
      if made != fs.Ok then return made
    }
    let waiting = branch.pending ()
    if waiting < 0 && judging < 0 then {
      let known = branch.look c root
      if known == fs.Busy then {
        again = true
        continue
      }
      if known != fs.Ok then return known
      judging = 0
      trim rows
      trim texts
      more = 0
    }
    let i = if waiting >= 0 then waiting else judging
    let read = branch.load root i (waiting >= 0)
    if read != fs.Ok then return read
    if ask m (clone answers) (clone events) < 0 then return fs.Unavailable
    if waiting >= 0 then {
      if review.outcome != review.Planned then return fs.Unavailable
      let made = branch.settle c root
      if made != fs.Ok then return made
      continue
    }
    if review.outcome == review.Unavailable || review.outcome == review.Failed then return fs.Unavailable
    var answered = false
    if order.step == Accept && order.round == i then for item in review.items {
      if std.ap.equal item.key order.key && std.ap.equal item.holds order.holds then {
        review.decide item review.Accepted
        answered = true
      }
    }
    gather root i
    let _ = branch.judged ()
    judging = i + 1
    if answered then {
      let kept = branch.keep c
      if kept != fs.Ok then return kept
    }
    if judging == record.rounds.len then return fs.Ok
  }
  fs.Busy
}

-- Send one request through Home. A long one goes in parts.
fn ask m ref Shared, answers rchan int, events wchan Event -> int = {
  use sys.review
  let body = review.request { }
  let digest = sha256 body
  let whole = body.len <= review.TEXT
  var sent = 0
  loop {
    let end = if whole then body.len else review.next sent body.len
    let piece = if whole then body else review.part body digest sent
    if !lend m piece || !send events Event { asks = true, size = piece.len, digest = digest, flags = (if whole then 0 else review.CHUNK) } then return -1
    sent = end
    let status = if let n = recv answers then n else return -1
    if !collect m then return -1
    if sent == body.len then {
      review.compared digest status
      return status
    }
    if status != review.CONTINUE then return -1
  }
}

fn lend m ref Shared, bytes str -> bool = {
  if bytes.len > ASKED then return false
  var pos = 0
  while pos < bytes.len {
    let end = look.min bytes.len (pos + 65536)
    if !memwrite m.out pos bytes[pos..end] then return false
    pos = end
  }
  true
}

-- Take the answer's records up to the empty one that ends them.
fn collect m ref Shared -> bool = {
  sys.review.begin ()
  var head = arr 8 byte
  var part = arr 4096 byte
  var pos = 0
  loop {
    if !memread m.answer pos head then return false
    let kind = load u32 head 0
    let n = int (load u32 head 4)
    if kind == 0 then return true
    if n > part.len || !memread m.answer (pos + 8) part[0..n] then return false
    sys.review.take kind part[0..n]
    pos = pos + 8 + n
  }
}

-- Keep one comparison's items for the report. A question has the first
-- claim on its room, and one that finds none still counts as open.
-- Source compares other files by their identity. Show their text.
fn gather root ref std.fs.Root, round int = {
  for pass in 0..2 {
    use sys.review
    for item in review.items {
      let asks = review.asks item.kind
      if asks != (pass == 0) then continue
      let path = review.texts[item.name.start..item.name.end]
      if rows.len >= (if asks then ROWS else ROWS / 2) || texts.len + 5 * PIECE > TEXTS then {
        more = more + 1
        continue
      }
      var row = Row { round = round, first = review.record.rounds[round].first, kind = u32 item.kind, asks = asks, settled = review.settled item, key = item.key, holds = item.holds }
      row.name = keep path true
      let bytes = item.kind == review.Whole && !review.text path
      for side in 0..4 {
        let p = item.pieces[side]
        if !p.present then continue
        if !bytes then {
          row.pieces[side] = keep review.texts[p.start..p.end] true
          continue
        }
        if side == review.BASE then continue
        let digest = if side == review.CANDIDATE then sha256 review.branch.checked else sha256 review.record.rounds[round].sides[side].bytes[0..review.record.rounds[round].sides[side].size]
        let status, grant = std.fs.exact root digest
        if status != std.fs.Ok then continue
        var s = try grant
        var set = buffer byte
        if review.project.alone (ref s) path (ref set) != std.fs.Ok then continue
        let f = try review.file set 0
        row.pieces[side] = keep set[f.bytes.start..f.bytes.end] (plain set[f.bytes.start..f.bytes.end])
      }
      if item.kind == review.Unread then row.pieces[review.CANDIDATE] = keep review.said true
      push rows row
    }
  }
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

fn report c ref std.fs.Session, root ref std.fs.Root, status std.fs.Status, m ref Shared, events wchan Event -> bool = {
  use sys.review sys.review.branch sys.review.record std.fs
  var e = Report { status = status, candidate = record.current.candidate, rows = rows.len, more = more }
  let stopped = review.project.stopped[0..review.project.stopped.len]
  for b in stopped[0..look.fit stopped 128] { push e.stopped b }
  if record.rounds.len > 0 then {
    let first = ref record.rounds[0]
    e.source = sha256 first.sides[review.SOURCE].bytes[0..first.sides[review.SOURCE].size]
    let last = ref record.rounds[record.rounds.len - 1]
    let side = if last.first then review.TARGET else review.SOURCE
    e.main = sha256 last.sides[side].bytes[0..last.sides[side].size]
  }
  for row in rows { if row.asks && !row.settled then e.open = e.open + 1 }
  e.ready = branch.passed.len > 0
  for p in branch.passed { if !p then e.ready = false }
  if branch.checked.len > 0 then {
    e.result = sha256 branch.checked
    let there, now = branch.showing root record.current.target.file
    if there == fs.Ok then {
      let known, both = fs.common c now branch.checked
      e.finished = known == fs.Ok && review.same both branch.checked
    }
  }
  var bytes = buffer byte
  for row in rows { review.put (ref bytes) (encode row) }
  review.put (ref bytes) texts
  if !lend m bytes then e.status = fs.Full
  send events Event { size = bytes.len, report = e }
}
