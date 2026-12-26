-- One review in a cell of its own, which sys.review nearly fills with its
-- comparison. It holds the project's root. Home sends its questions on to
-- Source, shows what comes back and sends what a person decides.
--
-- Open brings a review to where a person can judge it, also one that was
-- interrupted. Compare takes in what Main became. Accept keeps what the
-- result has for one question.
type Step = enum#u32 Open#0 | Compare#1 | Accept#2 | Publish#3

type Order = rec step Step, round int, key arr 32 byte, holds arr 32 byte

-- source is the revision under review, for a review that is new.
type Start = rec
  root std.fs.Root,
  id buffer 64 byte,
  target std.fs.FileRef,
  source std.fs.Digest,
  orders rchan Order,
  answers rchan arr byte,
  events wchan Event

-- memory has a request for Source, or the rows of a report and then their
-- texts. A report's digests name the revisions it is about.
type Event = rec
  asks bool,
  memory opt cap Memory,
  size int,
  digest arr 32 byte,
  flags u32,
  status std.fs.Status,
  stopped buffer 128 byte,
  candidate std.fs.FileRef,
  main arr 32 byte,
  source arr 32 byte,
  result arr 32 byte,
  rows int,
  open int,
  more int,
  ready bool,
  finished bool

global rows buffer ROWS Row
global texts buffer TEXTS byte
global more int
global offered buffer 80 byte

-- The comparison to judge next.
global judging int

fn main start Start = {
  use std.fs
  var root = fs.Root { clone start.root.tx }
  let status, grant = fs.session (ref root)
  if let session = grant then {
    var c = session
    let ready = begin (ref c) (ref root) start.id start.target start.source
    for order in start.orders {
      trim sys.review.project.stopped
      let done = if ready != fs.Ok then ready else if order.step == Publish then sys.review.branch.publish (ref c) (ref root) else run (ref c) (ref root) order start.answers start.events
      if !report (ref c) (ref root) done start.events then return
    }
  } else { let _ = send start.events Event { status = status } }
}

fn begin c ref std.fs.Session, root ref std.fs.Root, id str, target std.fs.FileRef, source std.fs.Digest -> std.fs.Status = {
  use std.fs
  let made = if target.file == 0 then sys.review.branch.resume c id else sys.review.branch.start c id target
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
fn run c ref std.fs.Session, root ref std.fs.Root, order Order, answers rchan arr byte, events wchan Event -> std.fs.Status = {
  use std.fs sys.review.branch sys.review.record
  var again = order.step == Compare
  judging = -1
  for _ in 0..record.ROUNDS * 8 {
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
    if ask answers events < 0 then return fs.Unavailable
    if waiting >= 0 then {
      if sys.review.outcome != sys.review.Planned then return fs.Unavailable
      let made = branch.settle c root
      if made != fs.Ok then return made
      continue
    }
    if sys.review.outcome == sys.review.Unavailable || sys.review.outcome == sys.review.Failed then return fs.Unavailable
    if order.step == Accept && order.round == i then for item in sys.review.items {
      -- Only what the person saw. An edit since then asks again.
      if std.ap.equal item.key order.key && std.ap.equal item.holds order.holds then sys.review.decide item sys.review.Accepted
    }
    gather root i
    let _ = branch.judged ()
    judging = i + 1
    if judging == record.rounds.len then return branch.keep c
  }
  fs.Busy
}

-- Send one request through Home. Its answer comes back in records, and
-- then the status under kind 0.
fn ask answers rchan arr byte, events wchan Event -> int = {
  let body = sys.review.request { }
  let digest = sha256 body
  let whole = body.len <= sys.review.TEXT
  var sent = 0
  loop {
    let end = if whole then body.len else sys.review.next sent body.len
    var piece = buffer byte
    sys.review.put (ref piece) (if whole then body else sys.review.part body digest sent)
    let memory = if let m = lend piece then m else return -1
    if !send events Event { asks = true, memory = Some memory, size = piece.len, digest = digest, flags = (if whole then 0 else sys.review.CHUNK) } then return -1
    sent = end
    sys.review.begin ()
    var status = -1
    loop {
      let answer = if let m = recv answers then m else return -1
      let kind = load u32 answer 0
      if kind == 0 then {
        status = load int answer 4
        break
      }
      sys.review.take kind answer[4..answer.len]
    }
    if sent == body.len then {
      sys.review.compared digest status
      return status
    }
    if status != sys.review.CONTINUE then return -1
  }
}

fn lend bytes str -> opt cap Memory = {
  let memory = if let m = memcreate (look.max 4096 ((bytes.len + 4095) / 4096 * 4096)) then m else return None
  var pos = 0
  while pos < bytes.len {
    let end = look.min bytes.len (pos + 65536)
    if !memwrite memory pos bytes[pos..end] then return None
    pos = end
  }
  Some memory
}

-- Keep one comparison's items for the report. A question has the first
-- claim on its room, and one that finds none still counts as open.
fn gather root ref std.fs.Root, round int = {
  use std.fs sys.review.record
  for pass in 0..2 {
    for item in sys.review.items {
      let asks = sys.review.asks item.kind
      if asks != (pass == 0) then continue
      let path = sys.review.texts[item.name.start..item.name.end]
      if rows.len >= (if asks then ROWS else ROWS / 2) || texts.len + 5 * PIECE > TEXTS then {
        more = more + 1
        continue
      }
      var row = Row { round = round, kind = u32 item.kind, asks = asks, settled = sys.review.settled item, key = item.key, holds = item.holds, choice = -1 }
      for d in sys.review.decisions { if std.ap.equal d.key item.key then row.choice = int (byte d.choice) }
      row.name = keep path true false
      let bytes = item.kind == sys.review.Whole && !sys.review.text path
      for side in 0..4 {
        let p = item.pieces[side]
        if !p.present then continue
        if !bytes then {
          row.pieces[side] = keep sys.review.texts[p.start..p.end] true false
          continue
        }
        if side == sys.review.BASE then continue
        -- Source compares other files by their identity. Show their text.
        let digest = if side == sys.review.CANDIDATE then sha256 sys.review.branch.checked else sha256 record.rounds[round].sides[side].bytes[0..record.rounds[round].sides[side].size]
        let status, grant = fs.exact root digest
        if status != fs.Ok then continue
        var s = try grant
        var set = buffer byte
        if sys.review.project.alone (ref s) path (ref set) != fs.Ok then continue
        let f = try sys.review.file set 0
        row.pieces[side] = keep set[f.bytes.start..f.bytes.end] (std.utf8.valid set[f.bytes.start..f.bytes.end]) true
      }
      if item.kind == sys.review.Unread then row.pieces[sys.review.CANDIDATE] = keep sys.review.said true false
      push rows row
    }
  }
}

-- The beginning of one text. The whole of it is in the version's file.
fn keep text str, readable bool, _file bool -> Piece = {
  var p = Piece { present = true, readable = readable, start = texts.len }
  if readable then {
    let n = look.fit text PIECE
    p.cut = n < text.len
    for b in text[0..n] { push texts b }
  }
  p.end = texts.len
  p
}

fn report c ref std.fs.Session, root ref std.fs.Root, status std.fs.Status, events wchan Event -> bool = {
  use std.fs sys.review.branch sys.review.record
  var e = Event { status = status, candidate = record.current.candidate, rows = rows.len, more = more }
  let stopped = sys.review.project.stopped[0..sys.review.project.stopped.len]
  for b in stopped[0..look.fit stopped 128] { push e.stopped b }
  if record.rounds.len > 0 then {
    let first = ref record.rounds[0]
    e.source = sha256 first.sides[sys.review.SOURCE].bytes[0..first.sides[sys.review.SOURCE].size]
    let last = ref record.rounds[record.rounds.len - 1]
    let side = if last.first then sys.review.TARGET else sys.review.SOURCE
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
      e.finished = known == fs.Ok && sys.review.same both branch.checked
    }
  }
  var bytes = buffer byte
  for row in rows { sys.review.put (ref bytes) (encode row) }
  sys.review.put (ref bytes) texts
  e.size = bytes.len
  e.memory = lend bytes
  send events e
}
