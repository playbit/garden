-- A root grants the ability to attach private sessions. A payload session
-- accepts only MAP and always names the one revision selected at attach.
const READ int = 1

const WRITE int = 2
const EXCLUSIVE int = 4
const SYNC int = 1
const DISCARD int = 2
const OPEN int = 1
const GET int = 2
const PUT int = 3
const INFO int = 4
const CLOSE int = 5
const MAP int = 6
const RECOVER int = 7
const CHUNK int = 256

type Status = enum u32 Ok#0 | Missing#1 | Invalid#2 | Conflict#3 | Full#4 | Stale#5 | Denied#6 | Damaged#7 | Offline#8 | Occupied#9 | Unavailable#10 | Busy#11
type RequestId = rec client u64, number u64
type Epoch = arr 2 u64
type Token = rec epoch Epoch, serial u64

fn any -> Token = Token { }
fn same a Token, b Token -> bool = a.serial == b.serial && a.epoch[0] == b.epoch[0] && a.epoch[1] == b.epoch[1]

type FileInfo = rec
  filesystem arr 16 byte,
  file int,
  revision Token,
  blob Digest,
  descriptor BlobInfo

type Request = rec
  op int,
  file Token,
  mode int,
  offset int,
  count int,
  expected Token,
  request RequestId,
  data arr CHUNK byte

type Reply = rec
  status Status,
  file Token,
  info FileInfo,
  count int,
  data arr CHUNK byte,
  memory opt cap Memory

-- A call takes both endpoints until it has the matching reply.
type Session = rec tx opt wchan Request, rx opt rchan Reply, busy bool

type Attach = rec
  rx rchan Request,
  tx wchan Reply,
  payload bool,
  blob Digest,
  acknowledge bool

type Root = rec tx wchan Attach

fn connect root ref Root, payload bool, blob Digest -> Status, opt Session = {
  let sendreq, requests = channel Request 1
  let answer, replies = channel Reply 1
  if send root.tx Attach { requests, answer, payload, blob, true } then if let ready = recv replies then {
    if ready.status != Ok then return ready.status, None
    return Ok, Some Session { Some sendreq, Some replies, false }
  }
  return Offline, None
}

fn session root ref Root -> Status, opt Session = connect root false (arr 32 byte)
fn pin root ref Root, blob Digest -> Status, opt Session = connect root true blob

-- Only one caller takes the endpoints. An ambiguous send or receive drops
-- them and retires all handles, including any open whose reply was lost.
fn call s ref Session, q Request -> Reply = {
  if let tx = s.tx then if let rx = s.rx then {
    s.busy = true
    if send tx q then if let reply = recv rx then {
      s.tx = Some tx
      s.rx = Some rx
      s.busy = false
      return reply
    }
    s.busy = false
  }
  Reply { status = (if s.busy then Busy else Offline) }
}

type Result = rec status Status, file Token, info FileInfo

fn result r Reply -> Result = Result { r.status, r.file, r.info }

fn open s ref Session, name str, mode int, expected Token -> Result = {
  if name.len > 255 then return Result { status = Invalid }
  var q = Request { op = OPEN, mode = mode, expected = expected, count = name.len }
  for i in 0..name.len { q.data[i] = name[i] }
  result (call s q)
}

fn read s ref Session, file Token, offset int, dest view byte -> Status, int = {
  let n = if dest.len < CHUNK then dest.len else CHUNK
  var r = call s Request { op = GET, file = file, offset = offset, count = n }
  if r.count < 0 || r.count > n then return Damaged, 0
  for i in 0..r.count { dest[i] = r.data[i] }
  return r.status, r.count
}

fn write s ref Session, file Token, offset int, bytes str -> Status, int = {
  let n = if bytes.len < CHUNK then bytes.len else CHUNK
  var q = Request { op = PUT, file = file, offset = offset, count = n }
  for i in 0..n { q.data[i] = bytes[i] }
  var r = call s q
  return r.status, r.count
}

fn info s ref Session, file Token -> Result = result (call s Request { op = INFO, file = file })
fn close s ref Session, file Token, flags int, request RequestId -> Result = result (call s Request { op = CLOSE, file = file, mode = flags, request = request })
fn recover s ref Session, request RequestId -> Result = result (call s Request { op = RECOVER, request = request })
fn mapping s ref Session, file Token -> Reply = call s Request { op = MAP, file = file }
fn mappayload s ref Session -> Reply = mapping s Token { }

-- Canonical unencrypted blob descriptor, independent of its local placement.
type Digest = arr 32 byte

type BlobInfo = arr 64 byte

fn blobinfo length int, created int, modified int, payload Digest -> BlobInfo = {
  assert length >= 0
  var d = arr 64 byte
  for i in 0..8 { d[i] = "GRDNBLB1"[i] }
  store d 8 length
  store d 16 created
  store d 24 modified
  store d 32 payload
  d
}
