-- Questions for Source from a cell that Home started. Only Home has the
-- gateway. The cell writes a whole gateway message into its memory, Home
-- sends it, and writes the answer into memory of its own as records of a
-- kind, a length and the bytes. Only the cell that made a memory can write
-- in it.
type Asked = rec memory opt cap Memory, size int

-- What the cell gets to ask with. A status answers each question.
type Line = rec asks wchan Asked, answers rchan int, answer cap Memory

const REVIEW int = 0
const RUN int = 1
const ASKED int = 2097152
const ANSWERED int = 4194304
const FAILED int = -1

-- ---- In the cell ----

type Port = rec out cap Memory, line Line

fn open l ref Line -> opt Port = {
  let out = try memcreate ASKED
  Some Port { out, Line { clone l.asks, clone l.answers, clone l.answer } }
}

-- Send one message and give its answer to sys.review.
fn ask p ref Port, message str -> int = {
  if !write p message || !send p.line.asks Asked { Some (clone p.out), message.len } then return FAILED
  let status = if let n = recv p.line.answers then n else return FAILED
  if collect p then status else FAILED
}

-- Have Source compare the sets in sys.review. False when the answer never
-- came, and otherwise its outcome says what came of it.
fn compare p ref Port, picks sys.review.Picks -> bool = {
  use sys.review
  let text = review.request picks
  let digest = sha256 text
  var sent = 0
  loop {
    let status = ask p (std.gateway.review text digest sent)
    sent = std.gateway.next sent text.len
    if sent == text.len then {
      review.compared digest status
      return status >= 0 && review.outcome != review.Unavailable && review.outcome != review.Failed
    }
    if status != std.gateway.SOURCE_CONTINUE then return false
  }
}

fn write p ref Port, bytes str -> bool = {
  if bytes.len > ASKED then return false
  var pos = 0
  while pos < bytes.len {
    let end = look.min bytes.len (pos + 65536)
    if !memwrite p.out pos bytes[pos..end] then return false
    pos = end
  }
  true
}

-- Take the answer's records up to the empty one that ends them.
fn collect p ref Port -> bool = {
  sys.review.begin ()
  var head = arr 8 byte
  var part = arr 4096 byte
  var pos = 0
  loop {
    if pos + 8 > ANSWERED || !memread p.line.answer pos head then return false
    let kind = load u32 head 0
    let n = int (load u32 head 4)
    if kind == 0 then return true
    if n > part.len || pos + 8 + n > ANSWERED || !memread p.line.answer (pos + 8) part[0..n] then return false
    sys.review.take kind part[0..n]
    pos = pos + 8 + n
  }
}

-- ---- In Home ----

-- cell and incarnation are of the program that the last answer started.
type Slot = rec
  asks opt rchan Asked,
  answers opt wchan int,
  question opt cap Memory,
  answer opt cap Memory,
  size int,
  written int,
  full bool,
  owed bool,
  cell int,
  incarnation u64

global slots arr 2 Slot

-- A new cell in slot i. Its last cell's questions go unanswered.
fn connect i int -> opt Line = {
  let answer = try memcreate ANSWERED
  let asks, asked = channel Asked 1
  let answers, answered = channel int 1
  let line = Line { asks, answered, clone answer }
  slots[i] = Slot { asks = Some asked, answers = Some answers, answer = Some answer, cell = -1 }
  Some line
}

-- A review only compares. Run hands over the files that it read and starts
-- a program from them, and the gateway refuses Home any other START.
fn allowed i int, head str -> bool = {
  use std.gateway
  let kind = load u32 head 0
  let op = load u32 head 8
  if i == REVIEW then return kind == u32 gateway.MsgSource && op == u32 gateway.SourceReview
  kind == u32 gateway.MsgStart || kind == u32 gateway.MsgSource && op == u32 gateway.SourceDerive
}

fn take i int, event opt Asked = {
  if let asked = event then {
    var q = asked
    let memory = q.memory
    if let m = memory then {
      var head = arr 12 byte
      let fits = q.size >= head.len && q.size <= ASKED && memread m 0 head
      if fits && allowed i head then {
        slots[i].size = q.size
        slots[i].question = Some m
        slots[i].owed = true
        return std.ui.again ()
      }
    }
    slots[i].written = 0
    answered i FAILED 0
  } else slots[i].asks = None
}

fn sendone g ref std.gateway.Gateway, i int -> bool = {
  let size = slots[i].size
  slots[i].written = 0
  slots[i].full = false
  slots[i].cell = -1
  if let m = question i then {
    let bytes = map slice byte m
    if size <= bytes.len then return std.gateway.forward g bytes[0..size]
  }
  false
}

fn question i int -> opt cap Memory = {
  let s = ref slots[i]
  let held = s.question
  if let m = held then {
    s.question = Some (clone m)
    return Some m
  }
  None
}

-- Keep room for the record that ends an answer.
fn receive i int, kind u32, bytes str = {
  var head = arr 8 byte
  store head 0 kind
  store head 4 (u32 bytes.len)
  if slots[i].full || slots[i].written + 16 + bytes.len > ANSWERED || !put i head || !put i bytes then slots[i].full = true
}

-- A clone could only be read, so take the memory out and put it back.
fn put i int, bytes str -> bool = {
  let s = ref slots[i]
  let held = s.answer
  if let m = held then {
    let ok = memwrite m s.written bytes
    s.answer = Some m
    if ok then s.written = s.written + bytes.len
    return ok
  }
  false
}

fn answered i int, result int, incarnation u64 = {
  let status = if put i (arr 8 byte) && !slots[i].full then result else FAILED
  let s = ref slots[i]
  s.cell = if incarnation == 0 then -1 else result
  s.incarnation = incarnation
  select {
    send s.answers status _ => { }
    default => { }
  }
}
