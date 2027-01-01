-- Playbit's hosting service as its trusted client sees it, playbit.host/1.
-- The service has the account from the access point's admission, so no
-- request here names one. A record is a type, a length and that many
-- bytes, little endian. The client sends one request and reads its answer
-- up to a Done before the next. ACQUIRE, LAUNCH and RELEASE tell each
-- state until the last, which can take as long as the program runs. The
-- end of a conversation ends nothing else. Times are milliseconds since
-- 1970. [The contract](../../docs/hosting.md)

const SERVICE str = "playbit.host/1"

type Id = arr 16 byte
type Text = arr 16 byte

fn none id ref Id -> bool = std.ap.equal id (arr 16 byte)

const ACQUIRE u32 = 1
const LIST u32 = 2
const INSPECT u32 = 3
const RELEASE u32 = 4
const LAUNCH u32 = 5
const OUTCOME u32 = 6
const CONNECT u32 = 7
const ALLOCATION u32 = 101
const LAUNCHED u32 = 102
const OUTPUT u32 = 103
const DONE u32 = 104

-- A Done's result. All but OK mean that this request had no effect.
const OK int = 0

const E_MALFORMED int = 1
const E_NONE int = 2
const E_CHANGED int = 3
const E_BUSY int = 4
const E_LIMIT int = 5
const E_REFUSED int = 6
const E_STALE int = 7
const E_ENDED int = 8
const E_SPENT int = 9
const E_BOOTING int = 10

type Acquire = rec
  kind u32,
  length u32,
  request Id,
  size Text,
  system Text,
  seconds u32,
  zero u32

type Bare = rec kind u32, length u32
type Named = rec kind u32, length u32, allocation Id

type Launch = rec
  kind u32,
  length u32,
  allocation Id,
  boot Id,
  request Id,
  hash arr 32 byte,
  flags u32,
  rammib u32,
  label arr 232 byte

type Connect = rec
  kind u32,
  length u32,
  allocation Id,
  boot Id,
  port u32,
  zero u32

type Collect = rec
  kind u32,
  length u32,
  allocation Id,
  request Id

-- Absent is no state of a worker. The service never sends it.
type State = enum#u32 Absent#0 | Booting#1 | Ready#2 | Stopping#3 | Ended#4

-- Why a worker ended. The service can have reasons that are not here, and
-- they change nothing about the end.
const RELEASED u32 = 1

const EXPIRED u32 = 2
const FAILED u32 = 3
const LOST u32 = 5

-- One worker. boot is zero until it was ready and changes when the guest
-- starts again. The use counts from readiness to the end.
type Allocation = rec
  id Id,
  boot Id,
  request Id,
  size Text,
  system Text,
  state State,
  reason u32,
  cpus u32,
  zero u32,
  memory int,
  created int,
  ready int,
  deadline int,
  ended int,
  cpums int,
  byteseconds int

-- The worker was not asked in Waiting and Never. Unknown may have run.
type Progress = enum#u32 Waiting#1 | Pending#2 | Completed#3 | Refused#4 | Unknown#5 | Never#6

type Launched = rec
  allocation Id,
  boot Id,
  request Id,
  state Progress,
  evidence u32,
  cell u32,
  zero u32,
  incarnation u64,
  code int,
  flags u64,
  accepted int,
  ended int

type Done = rec kind u32, result i32

fn text words str -> Text = {
  var out = arr 16 byte
  std.blit out[0..words.len] words
  out
}

fn acquire request Id, size str, system str, seconds int -> arr byte = encode Acquire { ACQUIRE, 56, request, text size, text system, u32 seconds, 0 }
fn list -> arr byte = encode Bare { LIST, 0 }
fn release allocation Id -> arr byte = encode Named { RELEASE, 16, allocation }
fn inspect allocation Id -> arr byte = encode Named { INSPECT, 16, allocation }
fn collect allocation Id, request Id -> arr byte = encode Collect { OUTCOME, 32, allocation, request }

-- The worker's own agent stream (cell/agent.h). After a Done of OK the
-- conversation is the guest's.
fn connect allocation Id, boot Id -> arr byte = encode Connect { CONNECT, 40, allocation, boot, 1, 0 }

-- hash names a binary that was put into the worker before.
fn launch allocation Id, boot Id, request Id, hash arr 32 byte, program str -> arr byte = {
  var q = Launch { kind = LAUNCH, length = 320, allocation = allocation, boot = boot, request = request, hash = hash }
  std.blit q.label[0..program.len] program
  encode q
}

-- ---- A binary for the guest ----

const PUSH u32 = 10
const AGENT_DONE u32 = 107
const AGENT_BINARY u32 = 110

-- The Done of a piece that is not the last.
const MORE int = 2

type Push = rec
  kind u32,
  length u32,
  total int,
  offset int

type Pushed = enum#u32 Coming#0 | Taken#1 | Stored#2 | Unwelcome#3

fn piece total int, offset int, size int -> arr byte = encode Push { PUSH, u32 (16 + size), total, offset }

-- What the guest has said of a piece so far. bytes is all since the piece.
fn pushed bytes str, hash arr 32 byte -> Pushed = {
  var pos = 0
  var named = false
  while bytes.len - pos >= 8 {
    let kind = load u32 bytes pos
    let size = int (load u32 bytes (pos + 4))
    if size > 1024 then return Unwelcome
    if bytes.len - pos - 8 < size then return Coming
    let body = bytes[pos + 8..pos + 8 + size]
    if kind == AGENT_BINARY && size == 48 then named = std.ap.equal body[0..32] hash else if kind == AGENT_DONE && size == 16 && load u32 body 0 == PUSH then {
      let result = load int body 8
      return if result == MORE then Taken else if named && (result == 0 || result == 1) then Stored else Unwelcome
    } else return Unwelcome
    pos = pos + 8 + size
  }
  Coming
}

-- ---- An answer ----

const ROWS int = 64

-- The largest record that is kept whole.
const BODY int = 152

-- An Output is a head and then lines of a log, each of one size.
const HEAD int = 16

const CHUNK int = 272
const LINE int = 256

-- No record is longer, whatever its length says.
const LONGEST int = 1048576

type Reply = rec
  asked u32,
  head buffer 8 byte,
  body buffer BODY byte,
  left int,
  rows buffer ROWS Allocation,
  launched opt Launched,
  chunk buffer CHUNK byte,
  past int,
  chunks int,
  output buffer std.compute.OUTPUT byte,
  own buffer std.compute.OUTPUT byte,
  cut bool,
  over bool,
  result int

fn expect r ref Reply, kind u32 = {
  trim r.head
  trim r.body
  trim r.rows
  trim r.output
  trim r.own
  trim r.chunk
  r.past = 0
  r.chunks = -1
  r.asked = kind
  r.left = 0
  r.launched = None
  r.cut = false
  r.over = false
  r.result = OK
}

-- A program that wrote nothing still has a log. A completed launch without
-- one says that the service could not keep it.
fn unlogged r ref Reply -> bool = r.chunks < 0

-- Take some bytes of the answer. False when they are not one.
fn take r ref Reply, bytes str -> bool = {
  var pos = 0
  while pos < bytes.len {
    if r.over then return false
    if r.head.len < 8 then {
      push r.head bytes[pos]
      pos = pos + 1
      if r.head.len < 8 then continue
      r.left = int (load u32 r.head 4)
      if r.left > LONGEST || !expected (load u32 r.head 0) r.left then return false
    } else {
      let end = pos + smaller r.left (bytes.len - pos)
      if load u32 r.head 0 == OUTPUT then {
        for b in bytes[pos..end] {
          push r.chunk b
          if r.chunk.len == (if r.chunks < 0 then HEAD else CHUNK) then {
            if !line r then return false
          }
        }
      } else for b in bytes[pos..end] {
        push r.body b
      }
      r.left = r.left - (end - pos)
      pos = end
    }
    if r.left == 0 then {
      if !record r (load u32 r.head 0) then return false
      trim r.head
      trim r.body
    }
  }
  true
}

-- The end of a log says how a program ended, so the oldest lines go first.
-- own is what the program itself wrote, without Bedrock's lines about it.
-- It is all of that unless the log is cut.
fn line r ref Reply -> bool = {
  if r.chunks < 0 then r.past = load int r.chunk 0 else {
    use std.compute
    let size = int (load u32 r.chunk 8)
    if size > LINE then return false
    let over = r.output.len + size - compute.OUTPUT
    if over > 0 then {
      r.cut = true
      let kept = copy r.output[over..r.output.len]
      trim r.output
      for b in kept { push r.output b }
    }
    for b in r.chunk[12..12 + size] { push r.output b }
    if load u32 r.chunk 268 == 0 then {
      for b in r.chunk[12..12 + size] { if b != 13 && r.own.len < compute.OUTPUT then push r.own b }
    }
  }
  r.chunks = r.chunks + 1
  trim r.chunk
  true
}

fn smaller a int, b int -> int = if a < b then a else b

fn expected kind u32, length int -> bool = match kind {
  ALLOCATION => length == 152
  LAUNCHED => length == 104
  DONE => length == 8
  OUTPUT => length >= HEAD && (length - HEAD) % CHUNK == 0 && length <= HEAD + 32 * CHUNK
  _ => false
}

fn record r ref Reply, kind u32 -> bool = {
  if kind == ALLOCATION then {
    var row = if let a = decode Allocation r.body then a else return false
    if r.rows.len == ROWS || none (ref row.id) || !sane (ref row) then return false
    push r.rows row
  } else if kind == LAUNCHED then {
    if let l = decode Launched r.body then r.launched = Some l else return false
  } else if kind == OUTPUT then {
    if r.past > r.chunks then r.cut = true
  } else if kind == DONE then {
    let done = if let d = decode Done r.body then d else return false
    if done.kind != r.asked then return false
    r.result = int done.result
    r.over = true
  }
  true
}

fn sane row ref Allocation -> bool = row.state != Absent && row.memory >= 0 && row.created >= 0 && row.ready >= 0 && row.deadline >= 0 && row.ended >= 0 && row.cpums >= 0 && row.byteseconds >= 0
