-- Home's side of the agent protocol (cell/agent.h). The event loop admits
-- one Home request at a time and sends its reply in order. A full Home
-- Channel leaves this queue with its writer while the port keeps running.
const PIECE int = 3992

const OUT_SIZE int = 2097152

-- Header, a START, source_request and the largest text Home sends.
const LONG_MAX int = 8 + 272 + 1376 + std.gateway.NAMESPACE_MAX

const STASH int = 16
const ANSWER_MAX u32 = 4096

global active bool
global management bool
global proposal arr 32 byte
global generation int = 1
global output arr OUT_SIZE byte
global head int
global tail int
global overflow bool
global assembly arr LONG_MAX byte
global want int
global have int

-- Count whole requests against the relay limit. Home sends one
-- namespace at a time, in full messages up to the last. Bound the
-- number of fragments too, even for an invalid stream of tiny pieces.
const SLOTS int = STASH + LONG_MAX / 4000

type Message = rec size int, last bool, bytes arr 4000 byte

global saved arr SLOTS Message
global requests int
global remaining int
global first int
global count int
global relaykind u32
global relaysize u32
global left u32
global owed int
global changed bool
global shared bool
global wrote bool
global where arr 72 byte

-- Only init can name a Home with management access.
fn attach trusted bool = {
  assert !active
  management = trusted
  active = true
}

fn relaying -> bool = relaykind != 0
fn ready -> bool = active && head == tail

fn append kind u32, bytes str = {
  assert 8 + bytes.len <= OUT_SIZE - tail
  store output tail kind
  store output (tail + 4) (u32 bytes.len)
  std.blit output[tail + 8..tail + 8 + bytes.len] bytes
  tail = tail + 8 + bytes.len
}

-- A response always has room for its DONE. If a piece was refused, its
-- result says SYS_E_FULL. Only the record kinds Home can reassemble split.
fn put kind u32, bytes str = {
  if !active then return
  let done = kind == u32 std.gateway.MsgDone
  let keep = if done then 0 else 24
  if bytes.len > PIECE && kind != u32 std.gateway.MsgLogData && kind != u32 std.gateway.MsgSourceOut && kind != u32 std.gateway.MsgSourceErr then {
    overflow = true
    return
  }
  var pos = 0
  loop {
    let size = if bytes.len - pos < PIECE then bytes.len - pos else PIECE
    if 8 + size + keep > OUT_SIZE - tail then {
      overflow = true
      return
    }
    append kind bytes[pos..pos + size]
    if done && size == 16 && overflow then store output (tail - 8) (-5)
    pos = pos + size
    if pos == bytes.len then break
  }
}

fn next -> opt arr byte = {
  if head == tail then return None
  let end = head + 8 + int (load u32 output (head + 4))
  let message = copy output[head..end]
  head = end
  if head == tail then {
    head = 0
    tail = 0
  }
  Some message
}

fn cells = { changed = active }
fn share = { shared = active }

-- The empty name means reread the current graph, as do two different
-- names that changed before Home could receive its notification.
fn source name str = {
  if !active then return
  assert name.len == 72 || name.len == 0
  var same = true
  for i in 0..72 {
    let b = if i < name.len then name[i] else byte 0
    if wrote then { if where[i] != b then same = false } else where[i] = b
  }
  if !same then where = arr 72 byte
  wrote = true
}

fn tell = {
  if !ready () then return
  if changed then append (u32 std.gateway.MsgCellsChanged) ""
  if shared then append (u32 std.gateway.MsgShareChanged) ""
  if wrote then append (u32 std.gateway.MsgSourceChanged) where
  changed = false
  shared = false
  wrote = false
}

fn cancel = {
  if relaying () then owed = owed + 1
  relaykind = 0
}

fn close port ref Output = {
  if relaying () then bad port relaykind relaysize std.gateway.ErrorNoHome
  relaykind = 0
  active = false
  proposal = arr 32 byte
  generation = generation + 1
  head = 0
  tail = 0
  have = 0
  want = 0
  first = 0
  count = 0
  requests = 0
  remaining = 0
  owed = 0
  changed = false
  shared = false
  wrote = false
}

-- Only the piece before the last of a selection that is linked. Its end comes
-- with a START. The layout of a file and a program's bytes install nothing.
fn derives flags u32 -> bool = {
  use std.gateway
  if flags == gateway.SOURCE_LINK | gateway.SOURCE_CHUNK then return true
  let asked = flags & (gateway.SOURCE_FORMAT | gateway.SOURCE_BINARY)
  (asked == gateway.SOURCE_FORMAT || asked == gateway.SOURCE_BINARY) && (flags == asked || flags == asked | gateway.SOURCE_CHUNK)
}

-- Source operations that change the graph from files, transfer blobs or
-- executable bytes or export a published closure belong to the operator
-- port. A review reads the files its request carries and stores nothing.
-- Home may build a runtime by hash. It may also read the bytes of a program
-- built at a root it names, or from files that it sends, to put them into a
-- hosted worker. It can read that program's source and start it already, and
-- the bytes give it no other way to run them here. Linking is part of a checked START.
-- A draft and a selection of files are the only STARTs without
-- management, and the test that such a START began is all that Home may
-- stop then. source.link checks the options and supplies the label
-- before it calls Source. Home can send the earlier pieces of a selection,
-- which source.serve keeps from being one that Source derives.
fn allowed kind u32, p str -> bool = {
  use std.gateway service.source
  let op = if let k = decode gateway.MessageKind (encode kind) then k else return false
  match op {
    gateway.MsgPing | gateway.MsgCells | gateway.MsgCaps | gateway.MsgTree | gateway.MsgSpaces | gateway.MsgLog => true
    gateway.MsgStart => management || p.len == 272 + source.HEADER && load u32 p 272 == source.BUILD && load u32 p 276 == source.DRAFT || source.selection p
    gateway.MsgStop => management || service.bounded.names p
    gateway.MsgBinaries | gateway.MsgPause | gateway.MsgResume => management
    gateway.MsgPropose => !management
    gateway.MsgSource => {
      if p.len < 4 then return true
      match load u32 p 0 {
        20 | 31 | 32 | 34 => false
        35 => p.len >= 8 && derives (load u32 p 4)
        30 => p.len >= 8 && (load u32 p 4 == gateway.SOURCE_RUNTIME | gateway.SOURCE_IF_ROOT || load u32 p 4 == gateway.SOURCE_IF_ROOT)
        22 => p.len < 8 || load u32 p 4 & 0x100 == 0
        _ => true
      }
    }
    _ => false
  }
}

fn port out ref Output, kind u32, payload str -> bool = {
  use std.gateway
  let n = u32 payload.len
  if (kind < 23 || kind > 26) && kind != 40 && kind != 41 then return false
  let valid = match kind {
    23 => payload.len == 0
    24 => payload.len == 16
    40 => payload.len >= 88 && payload.len <= 88 + gateway.THREAD_PATH_MAX + gateway.THREAD_PIECE_MAX
    41 => payload.len >= 48 && payload.len <= 48 + gateway.TEST_NAME_MAX + gateway.TEST_MESSAGE_MAX
    25 => payload.len > 40 && payload.len <= 40 + gateway.THREAD_TEXT_MAX
    _ => payload.len >= 8 && payload.len <= 8 + gateway.THREAD_TEXT_MAX
  }
  if !valid then bad out kind n gateway.ErrorSize else if !active || requests == STASH || count == SLOTS then bad out kind n gateway.ErrorNoHome else if 8 + payload.len > OUT_SIZE - tail then done out kind (-5) else {
    append kind payload
    relaykind = kind
    relaysize = n
    left = ANSWER_MAX
    if kind == 24 && load u32 payload 8 < left then left = load u32 payload 8
  }
  true
}

-- Only these six types can answer a thread request. Rewrite the request
-- identity on terminal records so a Home cannot choose what it completes.
fn answer out ref Output, msg str -> bool = {
  use std.gateway
  if msg.len < 8 then return false
  let k = load u32 msg 0
  if k != u32 gateway.MsgDone && k != u32 gateway.MsgError && k != u32 gateway.MsgThread && k != u32 gateway.MsgThreadMessage && k != u32 gateway.MsgThreadFile && k != u32 gateway.MsgThreadTest then return false
  let size = load u32 msg 4
  let whole = int size == msg.len - 8
  let end = whole && size == 16 && (k == u32 gateway.MsgDone || k == u32 gateway.MsgError)
  if owed > 0 then {
    if end then owed = owed - 1
    return true
  }
  if !relaying () then {
    print "gateway: the home sent an answer when no thread request waited for one, dropped\n"
    return true
  }
  if end then {
    if k == u32 gateway.MsgDone then done out relaykind (load int msg 16) else {
      var error = arr 16 byte
      store error 0 relaykind
      store error 4 relaysize
      store error 8 (load u32 msg 16)
      emit out k error
    }
    relaykind = 0
    return true
  }
  if left == 0 then {
    bad out relaykind relaysize gateway.ErrorNoHome
    cancel ()
    return true
  }
  left = left - 1
  if whole && (k == u32 gateway.MsgThread && relaykind == u32 gateway.MsgThreads && size == 528 || k == u32 gateway.MsgThreadMessage && relaykind == u32 gateway.MsgThreadRead && size > 48 && size <= 48 + u32 gateway.THREAD_TEXT_MAX || k == u32 gateway.MsgThreadFile && relaykind == u32 gateway.MsgThreadFiles && size >= 40 && size <= 40 + u32 gateway.THREAD_PIECE_MAX || k == u32 gateway.MsgThreadTest && relaykind == u32 gateway.MsgThreadTests && size >= 128 && size <= 128 + u32 gateway.TEST_TEXTS) then emit out k msg[8..msg.len] else print "gateway: the home sent a thread answer of the wrong kind or size, dropped\n"
  true
}

fn stashed -> opt arr byte = {
  if relaying () || count == 0 then return None
  let idx = first
  first = (first + 1) % SLOTS
  if saved[idx].last then requests = requests - 1
  count = count - 1
  Some (copy saved[idx].bytes[0..saved[idx].size])
}

fn record homeout ref Output, msg str -> opt arr byte = {
  let kind = load u32 msg 0
  let p = msg[8..msg.len]
  if !allowed kind p then {
    let reason = if kind == 0 || kind > u32 std.gateway.MsgLog then std.gateway.ErrorType else std.gateway.ErrorHome
    bad homeout kind (u32 p.len) reason
    return None
  }
  Some (copy msg)
}

fn long kind u32, op u32 -> bool = {
  use std.gateway
  kind == u32 gateway.MsgStart || kind == u32 gateway.MsgSource && (op == u32 gateway.SourceReplaceAll || op == u32 gateway.SourceReview || op == u32 gateway.SourceDerive)
}

fn request msg str, port ref Output, homeout ref Output -> opt arr byte = {
  use std.gateway
  assert msg.len <= 4000
  if relaying () then {
    if count == 0 then remaining = if want == 0 then 0 else want - have
    if remaining == 0 then {
      if answer port msg then return None
      if msg.len >= 8 then remaining = 8 + int (load u32 msg 4)
    }
    remaining = if remaining > msg.len then remaining - msg.len else 0
    let slot = (first + count) % SLOTS
    saved[slot].last = remaining == 0
    if remaining == 0 then requests = requests + 1
    std.blit saved[slot].bytes[0..msg.len] msg
    saved[slot].size = msg.len
    count = count + 1
    if requests == STASH || count == SLOTS then {
      bad port relaykind relaysize gateway.ErrorNoHome
      cancel ()
    }
    return None
  }
  if want == 0 && answer port msg then return None
  overflow = false
  if want == 0 then {
    if msg.len < 8 then {
      bad homeout 0 0 gateway.ErrorSize
      return None
    }
    let n = int (load u32 msg 4) + 8
    if n == msg.len then return record homeout msg
    let limit = if msg.len >= 12 && long (load u32 msg 0) (load u32 msg 8) then LONG_MAX else 8 + 1376 + gateway.LONG_TEXT_MAX
    if n < msg.len || n > limit then {
      bad homeout (load u32 msg 0) (load u32 msg 4) gateway.ErrorSize
      return None
    }
    want = n
    have = 0
  }
  if msg.len > want - have then {
    bad homeout (load u32 assembly 0) (load u32 assembly 4) gateway.ErrorSize
    want = 0
    return None
  }
  std.blit assembly[have..have + msg.len] msg
  have = have + msg.len
  if have < want then return None
  want = 0
  record homeout assembly[0..have]
}
