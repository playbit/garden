-- Client bindings for the QUIC system cell. Both providers speak this Channel protocol.
-- The std.quic subnamespaces implement Garden’s experimental QUIC transport in G,
-- served by sys.quic. The C provider in apps/quic.c uses ngtcp2 and
-- wolfSSL, the third-party implementation configured in deps/quic.

-- Authenticated QUIC connections and ordered bidirectional streams. A
-- connection and each stream allow one outstanding operation. A caller
-- can use separate streams in separate coroutines.
type Op = enum u32 Connect#1 | Open#2 | Accept#3 | Write#4 | Read#5 | Fin#6 | Reset#7 | WaitRead#8

type Status = enum u32 Ok#0 | Again#1 | Eof#2 | StreamReset#3 | Lost#4 | Verify#5 | Invalid#6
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

type Service = rec out wchan Request
type Connection = rec out wchan arr byte, inbox rchan StreamOffer
type Stream = rec out wchan arr byte, inbox rchan arr byte

-- Obtain the service selected by init's quic_client= role.
fn service -> Service = {
  let out, inbox = endpoint Request
  Service { out }
}

-- Authenticate name against the supplied DER trust anchor and negotiate
-- the exact ALPN. The IP address is four network-order octets.
fn connect q ref Service, ip arr 4 byte, port u16, name str, alpn str, ca str -> Status, opt Connection = {
  if port == 0 || name.len == 0 || name.len > 253 || alpn.len == 0 || alpn.len > 63 || ca.len == 0 || ca.len > 3972 - name.len - alpn.len then return Invalid, None
  let reply, result = channel ConnOffer 1
  var request = Request { head = Header { op = Connect }, ip = ip, port = port, namesize = u16 name.len, alpnsize = u16 alpn.len, casize = u16 ca.len, reply = reply }
  for i in 0..name.len { request.body[i] = name[i] }
  for i in 0..alpn.len { request.body[name.len + i] = alpn[i] }
  for i in 0..ca.len { request.body[name.len + alpn.len + i] = ca[i] }
  if !send q.out request then return Lost, None
  if let response = recv result then {
    var r = response
    if r.head.op != Connect then return Invalid, None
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

type Result = rec status Status, bytes arr byte

fn command s ref Stream, op Op, bytes str -> Result = {
  if bytes.len > 2048 then return Result { status = Invalid }
  var packet = arr 2056 byte
  store packet 0 Header { op = op }
  for i in 0..bytes.len { packet[8 + i] = bytes[i] }
  if !send s.out (copy packet[0..8 + bytes.len]) then return Result { status = Lost }
  if let r = recv s.inbox then {
    if r.len >= 8 && r.len <= 2056 then if let h = decode Header r[0..8] then {
      if h.op != op then return Result { status = Invalid }
      if (op == Read || op == WaitRead) && h.status == Ok then {
        if r.len > 8 then return Result { status = Ok, bytes = copy r[8..r.len] }
      } else if r.len == 8 then return Result { status = h.status }
    }
    return Result { status = Invalid }
  }
  Result { status = Lost }
}

-- Ok accepts the whole nonempty write, Again accepts zero bytes.
fn write s ref Stream, bytes str -> Status = if bytes.len == 0 then Invalid else (command s Write bytes).status

-- Eof follows the peer's final ordered bytes. Again has an empty payload.
fn read s ref Stream -> Result = command s Read ""

-- Wait up to 200 ms for bytes, EOF or reset. Again gives the caller
-- a turn to service other local channels without hot-polling the provider.
fn waitread s ref Stream -> Result = command s WaitRead ""

-- Finish the sending direction. Reads can continue to Eof.
fn finish s ref Stream -> Status = (command s Fin "").status

fn reset s ref Stream -> Status = (command s Reset "").status
