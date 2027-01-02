-- Questions for Source from a cell that Home started. Only Home has the
-- gateway. The cell writes a whole gateway message into its memory. Home
-- copies it, checks the copy and sends that, so the cell cannot change what
-- was checked. Home writes the answer into memory of its own as records of
-- a kind, a length and the bytes.
type Asked = rec memory opt cap Memory, size int

-- What the cell gets to ask with. A status answers each question.
type Line = rec asks wchan Asked, answers rchan int, answer cap Memory

const REVIEW int = 0
const RUN int = 1
const TEST int = 2

-- The longest message that the gateway takes from Home. It would read the
-- rest of a longer one as further requests.
const ASKED int = 8 + 272 + 1376 + std.gateway.NAMESPACE_MAX

const ANSWERED int = 4194304

-- No answer came. The gateway's own refusals are nearer to zero.
const FAILED int = -1000

-- ---- In the cell ----

type Port = rec out cap Memory, line Line

fn open l ref Line -> opt Port = {
  let out = try memcreate (pages ASKED)
  Some Port { out, Line { clone l.asks, clone l.answers, clone l.answer } }
}

-- Send one message and give its answer to sys.review.
fn ask p ref Port, message str -> int = {
  if !write p message || !send p.line.asks Asked { Some (clone p.out), message.len } then return FAILED
  let status = if let n = recv p.line.answers then n else return FAILED
  if collect p then status else FAILED
}

type Replied = rec digest sys.review.Hash, status int

global replied opt Replied

-- Have Source compare the sets in sys.review. False when the answer never
-- came, and otherwise its outcome says what came of it. A side without G is
-- compared by file, whatever Source said. The same question as the last time
-- has the answer that sys.review still holds. A set that Source could not read
-- is asked about again, since what it lacked may have arrived.
fn compare p ref Port, picks sys.review.Picks -> bool = {
  use sys.review
  let text = review.request picks
  let digest = sha256 text
  if let r = replied then if review.same r.digest digest then {
    review.compared digest r.status
    return true
  }
  replied = None
  var sent = 0
  loop {
    let status = ask p (std.gateway.review text digest sent)
    sent = std.gateway.next sent text.len
    if sent == text.len then {
      review.compared digest status
      if review.outcome == review.Unavailable || review.outcome == review.Failed then return false
      if status == 0 || status == 1 then replied = Some Replied { digest, status }
      return true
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

fn pages size int -> int = (size + 4095) / 4096 * 4096

-- ---- In Home ----

-- open is while the cell can ask. busy is from a question until its answer.
-- part says that more pieces of one set of files are to come. cell and
-- incarnation are of the program that the last answer started, and since is
-- when it came.
type Slot = rec
  asks opt rchan Asked,
  answers opt wchan int,
  question opt cap Memory,
  answer opt cap Memory,
  size int,
  written int,
  full bool,
  owed bool,
  busy bool,
  part bool,
  open bool,
  cell int,
  incarnation u64,
  since MonoTime

global slots arr 3 Slot

-- A new cell in slot i. While the last cell's question is out there can be
-- none, or it would get that answer.
fn connect i int -> opt Line = {
  if slots[i].busy then return None
  let answer = try memcreate ANSWERED
  let asks, asked = channel Asked 1
  let answers, answered = channel int 1
  let line = Line { asks, answered, clone answer }
  slots[i] = Slot { asks = Some asked, answers = Some answers, answer = Some answer, cell = -1, open = true }
  Some line
}

-- One whole message of a kind that this cell is for. Both compare, which
-- also names the programs that a set of files has. Run hands over the files
-- that it read, in pieces, and starts one of them as any program with a
-- window. A test's cell does the same without a window, and asks for no
-- comparison. Home looks at the grant again before it starts one. It can also
-- ask for one of the files in the standard layout. While Home prepares a test
-- for another machine (sending), Run's cell gets the bytes of a program and
-- starts none. On a Garden whose Home manages applications the gateway would
-- take every other START too.
fn allowed i int, message str -> bool = {
  use std.gateway
  if message.len < 8 + 272 + 8 || message.len > ASKED || 8 + int (load u32 message 4) != message.len then return false
  let kind = load u32 message 0
  let p = message[8..message.len]
  if i != TEST && kind == u32 gateway.MsgSource && source p gateway.SourceReview 0 then return true
  if i == REVIEW then return false
  if i == RUN && sending.busy then return kind == u32 gateway.MsgSource && source p gateway.SourceDerive gateway.SOURCE_BINARY
  if kind == u32 gateway.MsgSource then return source p gateway.SourceDerive gateway.SOURCE_LINK || i == TEST && source p gateway.SourceDerive gateway.SOURCE_FORMAT
  let start = encode (gateway.previewed (i == TEST))
  (i != TEST || tests.admits ()) && kind == u32 gateway.MsgStart && std.ap.equal p[0..272] start[8..280] && source p[272..p.len] gateway.SourceDerive gateway.SOURCE_LINK
}

fn source p str, op std.gateway.SourceOp, flags u32 -> bool = {
  let f = load u32 p 4
  load u32 p 0 == u32 op && (f == flags || f == flags | std.gateway.SOURCE_CHUNK)
}

fn take i int, event opt Asked = {
  let asked = if let e = event then e else {
    slots[i].asks = None
    slots[i].open = false
    slots[i].part = false
    return
  }
  if slots[i].busy then return
  slots[i].busy = true
  slots[i].written = 0
  slots[i].size = asked.size
  slots[i].question = copied asked
  slots[i].owed = allowable i
  if slots[i].owed then std.ui.again () else answered i FAILED 0
}

fn copied asked Asked -> opt cap Memory = {
  var q = asked
  let held = q.memory
  let theirs = try held
  let bytes = map slice byte theirs
  if q.size < 1 || q.size > ASKED || q.size > bytes.len then return None
  let own = try memcreate (pages q.size)
  var pos = 0
  while pos < q.size {
    let end = look.min q.size (pos + 65536)
    if !memwrite own pos bytes[pos..end] then return None
    pos = end
  }
  Some own
}

fn allowable i int -> bool = {
  let m = if let own = question i then own else return false
  let bytes = map slice byte m
  allowed i bytes[0..slots[i].size]
}

-- Source gathers one set of files at a time, and the first piece of another
-- drops it. So a cell whose set is under way goes before the others, for
-- as long as it lives.
fn next i int -> bool = {
  for j in 0..slots.len { if j != i && slots[j].part then return false }
  slots[i].owed
}

-- Whether more of the same files follow this message. The last piece for a
-- program is in its START.
fn unfinished message str -> bool = {
  let p = message[8..message.len]
  if load u32 message 0 != u32 std.gateway.MsgSource || load u32 p 4 & std.gateway.SOURCE_CHUNK == 0 then return false
  let head = p.len - int (load u32 p 8)
  if head < 0 || head + std.gateway.PIECE > p.len then return false
  int (load u32 p head) + p.len - head - std.gateway.PIECE < int (load u32 p (head + 4))
}

-- A cell that ended after it asked sends no more pieces, so the others do
-- not wait for them.
fn begun i int, bytes str = { slots[i].part = slots[i].open && unfinished bytes }

fn sendone g ref std.gateway.Gateway, i int -> bool = {
  slots[i].written = 0
  slots[i].full = false
  slots[i].cell = -1
  if let m = question i then {
    let bytes = map slice byte m
    begun i bytes[0..slots[i].size]
    return std.gateway.forward g bytes[0..slots[i].size]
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
  s.since = monotime ()
  s.question = None
  s.busy = false
  s.part = s.part && result == std.gateway.SOURCE_CONTINUE
  select {
    send s.answers status _ => { }
    default => { }
  }
}
