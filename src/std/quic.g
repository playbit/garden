-- Client bindings for the QUIC system cell. Both providers speak this Channel protocol.
-- The std.quic subnamespaces implement Garden’s experimental QUIC transport in G,
-- served by sys.quic. The C provider in apps/quic.c uses ngtcp2 and
-- wolfSSL, the third-party implementation configured in deps/quic.

-- Authenticated QUIC connections and ordered streams. A
-- connection and each stream allow one outstanding operation. A caller
-- can use separate streams in separate coroutines.
type Op = enum#u32 Connect#1 | Open#2 | Accept#3 | Write#4 | Read#5 | Fin#6 | Reset#7 | WaitRead#8 | ConnectOpen#9 | Close#10 | WaitRetry#11 | OpenUni#12 | AcceptUni#13 | WriteMemory#14

type Status = enum#u32 Ok#0 | Again#1 | Eof#2 | StreamReset#3 | Lost#4 | Verify#5 | Invalid#6
type Header = rec op Op, status Status

-- These records have the Channel wire layout in cell/quic.h. Distinct
-- SEND and RECV capabilities let G statically check the direction and
-- message type of every operation.
type StreamOffer = rec head Header, out opt wchan arr byte, inbox opt rchan arr byte

type ConnOffer = rec head Header, out opt wchan arr byte, inbox opt rchan StreamOffer

type Request = rec
  head Header,
  ip arr 4 byte,
  port u16,
  namesize u16,
  alpnsize u16,
  casize u16,
  body arr 3972 byte,
  reply wchan ConnOffer

const PREFIX_MAX int = 256

type Service = rec out wchan Request
type Connection = rec out wchan arr byte, inbox rchan StreamOffer
type Stream = rec out wchan arr byte, inbox rchan arr byte

-- Obtain the service selected by init's quic_client= role.
fn service -> Service = {
  let out, _ = endpoint Request
  Service { out }
}

-- The sole boot client can reserve its retry clock before sharing the
-- connection service. Timer arms then use a private single-flight Channel.
type RetryClock = rec out wchan arr byte, inbox rchan StreamOffer

fn retryclock q ref Service -> opt RetryClock = {
  let reply, result = channel ConnOffer 1
  if !send q.out Request { head = Header { op = WaitRetry }, reply = reply } then return None
  if let value = recv result then {
    var r = value
    if r.head.op == WaitRetry && r.head.status == Ok then {
      if let out = r.out then if let inbox = r.inbox then return Some RetryClock { out, inbox }
    }
  }
  None
}

fn retryafter clock ref RetryClock, ms u32 -> bool = ms != 0 && ms <= 3200 && send clock.out (encode ms)

-- Authenticate name and negotiate the exact ALPN. Supply a DER certificate
-- for ca, or, with the G provider, "GRDNPIN1" followed by the 64-byte
-- SHA-512 digest of the leaf's DER ML-DSA-65 SubjectPublicKeyInfo.
-- A zero IPv4 address resolves the name with the guest's
-- DHCP resolver. An explicit address uses those four network-order octets.
fn connect q ref Service, ip arr 4 byte, port u16, name str, alpn str, ca str -> Status, opt Connection = dial q ip port name alpn ca Connect "" ""

fn dial q ref Service, ip arr 4 byte, port u16, name str, alpn str, ca str, op Op, scope str, prefix str -> Status, opt Connection = {
  if op != Connect && op != ConnectOpen then return Invalid, None
  if op == ConnectOpen && (scope.len != 32 || prefix.len == 0 || prefix.len > PREFIX_MAX) then return Invalid, None
  let extra = if op == ConnectOpen then 34 + prefix.len else 0
  if port == 0 || name.len == 0 || name.len > 253 || alpn.len == 0 || alpn.len > 63 || ca.len == 0 || ca.len > 3972 - name.len - alpn.len - extra then return Invalid, None
  let reply, result = channel ConnOffer 1
  var request = Request { head = Header { op = op }, ip = ip, port = port, namesize = u16 name.len, alpnsize = u16 alpn.len, casize = u16 ca.len, reply = reply }
  for i in 0..name.len { request.body[i] = name[i] }
  for i in 0..alpn.len { request.body[name.len + i] = alpn[i] }
  for i in 0..ca.len { request.body[name.len + alpn.len + i] = ca[i] }
  if op == ConnectOpen then {
    let end = name.len + alpn.len + ca.len
    request.body[end] = byte (prefix.len % 256)
    request.body[end + 1] = byte (prefix.len / 256)
    for i in 0..32 { request.body[end + 2 + i] = scope[i] }
    for i in 0..prefix.len { request.body[end + 34 + i] = prefix[i] }
  }
  if !send q.out request then return Lost, None
  if let response = recv result then {
    var r = response
    if r.head.op != op then return Invalid, None
    if r.head.status != Ok then return r.head.status, None
    if let tx = r.out then if let rx = r.inbox then return Ok, Some Connection { tx, rx }
    return Invalid, None
  }
  Lost, None
}

fn stream c ref Connection, op Op -> Status, opt Stream = {
  if !send c.out (encode Header { op = op }) then return Lost, None
  if let response = recv c.inbox then {
    var r = response
    if r.head.op != op then return Invalid, None
    if r.head.status != Ok then return r.head.status, None
    if let out = r.out then if let rx = r.inbox then return Ok, Some Stream { out, rx }
    return Invalid, None
  }
  Lost, None
}

fn open c ref Connection -> Status, opt Stream = stream c Open
fn accept c ref Connection -> Status, opt Stream = stream c Accept
fn prefixfits name str, alpn str, ca str, prefix str -> bool = name.len + alpn.len + ca.len <= 3972 - 34 - prefix.len

-- Send only an application-defined replay-safe prefix before authentication.
-- The private scope binds cached credentials to the caller's security context.
-- Only the authenticated stream is returned. Its next write follows the prefix.
-- A large trust anchor can fill the CONNECT body. Use the ordinary
-- authenticated path if the same anchor leaves no space for the prefix.
fn connectopen q ref Service, ip arr 4 byte, port u16, name str, alpn str, ca str, scope arr 32 byte, prefix str -> Status, opt Connection, opt Stream = {
  if prefix.len == 0 || prefix.len > PREFIX_MAX then return Invalid, None, None
  let fits = prefixfits name alpn ca prefix
  let op = if fits then ConnectOpen else Connect
  let status, connection = dial q ip port name alpn ca op scope prefix
  if let value = connection then {
    var c = value
    let result, ready = firststream c
    if let selected = ready then {
      var s = selected
      if !fits then {
        let written = write s prefix
        if written != Ok then return written, None, None
      }
      return Ok, Some c, Some s
    }
    return result, None, None
  }
  status, None, None
}

-- Close the connection with an application error. Endpoint closure acknowledges it.
fn closewitherror c ref Connection, code u64 = {
  assert code < 0x4000000000000000
  var message = arr 16 byte
  store message 0 Header { op = Close }
  store message 8 code
  if send c.out (copy message[0..16]) then { let _ = recv c.inbox }
}

-- First-stream credit can arrive after the handshake.
fn firststream c ref Connection -> Status, opt Stream = {
  let deadline = monotime () + 10sec
  while monotime () < deadline {
    let status, ready = open c
    if status != Again then return status, ready
  }
  Again, None
}

type Result = rec status Status, bytes arr byte

-- Ok accepts the whole nonempty write, Again accepts zero bytes.
fn write s ref Stream, bytes str -> Status = {
  if bytes.len == 0 || bytes.len > 2048 then return Invalid
  var packet = arr 2056 byte
  store packet 0 Header { op = Write }
  for i in 0..bytes.len { packet[8 + i] = bytes[i] }
  if !send s.out (copy packet[0..8 + bytes.len]) then return Lost
  writestatus s Write
}

-- Probe with an empty ordinary Write. Previously packaged providers can
-- decode and refuse it without closing the stream on an unknown opcode.
const WRITE_WINDOW int = 65536

fn haswritewindow s ref Stream -> bool = send s.out (encode Header { op = Write }) && writestatus s Write == Ok

type WriteBuffer = rec memory cap Memory, bytes view byte in memory

fn writememory s ref Stream, window ref WriteBuffer, count int -> Status = {
  if count < 1 || count > WRITE_WINDOW then return Invalid
  var request = arr 12 byte
  store request 0 Header { op = WriteMemory }
  store request 8 (u32 count)
  if !sendraw s.out request (Some (clone window.memory)) then return Lost
  writestatus s WriteMemory
}

fn writestatus s ref Stream, op Op -> Status = {
  if let r = recv s.inbox then {
    if let h = decode Header r then if h.op == op then return h.status
    return Invalid
  }
  Lost
}

-- Fill the caller's buffer directly. Concurrent HTTP/3 control and QPACK
-- streams each keep one Reader and need no independently owned payload.
fn readinto s ref Stream, wait bool, dest ref arr 2048 byte -> Status, int = {
  let op = if wait then WaitRead else Read
  if !send s.out (encode Header { op = op }) then return Lost, 0
  if let r = recv s.inbox then {
    if r.len >= 8 && r.len <= 2056 then if let h = decode Header r[0..8] then {
      if h.op == op then {
        if h.status == Ok && r.len > 8 then {
          for i in 8..r.len { dest[i - 8] = r[i] }
          return Ok, r.len - 8
        }
        if h.status != Ok && r.len == 8 then return h.status, 0
      }
    }
    return Invalid, 0
  }
  Lost, 0
}

fn readresult s ref Stream, wait bool -> Result = {
  var data = arr 2048 byte
  let status, size = readinto s wait data
  if status == Ok then return Result { status = Ok, bytes = copy data[0..size] }
  Result { status = status }
}

-- Eof follows the peer's final ordered bytes. Again has an empty payload.
fn read s ref Stream -> Result = readresult s false

-- Wait up to 200 ms for bytes, EOF or reset. Again gives the caller
-- a turn to service other local channels without hot-polling the provider.
fn waitread s ref Stream -> Result = readresult s true

fn finish s ref Stream -> Status = if send s.out (encode Header { op = Fin }) then writestatus s Fin else Lost
fn reset s ref Stream -> Status = if send s.out (encode Header { op = Reset }) then writestatus s Reset else Lost
