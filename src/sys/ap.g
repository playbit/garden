-- The Garden access point client. It authenticates with a Playbit account
-- and relays encrypted source transfers between peers over a QUIC stream.
-- The source cell owns the graph and the QUIC cell owns the connection.

type Boot = rec
  service opt wchan std.quic.Request,
  tosource opt wchan arr byte,
  source opt rchan arr byte,
  profile opt rchan arr byte

type Profile = rec
  ip arr 4 byte,
  port u16,
  name arr 253 byte,
  ca arr 3972 byte,
  namesize int,
  casize int,
  account arr 16 byte,
  seed arr 16 byte

-- A variable-sized persistent root lives in a profile-local space. Its
-- blocks hold only the encrypted credential. The unlock key stays in RAM.
persist credential buffer byte

fn profile input rchan arr byte, closed ref bool -> opt Profile = {
  var record = buffer 3980 byte
  var length = 0
  while record.len < 2 || record.len < length + 2 {
    if let chunk = recv input then {
      if chunk.len == 0 || chunk.len > 3980 - record.len then return None
      for b in chunk { push record b }
      if record.len >= 2 then {
        length = int record[0] * 256 + int record[1]
        if length < 42 || length > 3978 then return None
      }
    } else {
      closed = true
      return None
    }
  }
  if record.len != length + 2 || record[2] != 1 then return None
  var p = Profile { }
  for i in 0..4 { p.ip[i] = record[3 + i] }
  p.port = u16 record[7] << 8 | u16 record[8]
  let n = int record[9]
  let end = 12 + n + int record[10] * 256 + int record[11]
  if n == 0 || n > 253 || end <= 12 + n || end + 32 > record.len || p.port == 0 then return None
  p.namesize = n
  p.casize = end - 12 - n
  for i in 0..n { p.name[i] = record[12 + i] }
  for i in 0..p.casize { p.ca[i] = record[12 + n + i] }
  let tail = record.len - end - 32
  if tail != 0 && tail != 80 then return None
  if credential.len != 0 && credential.len != 80 then return None
  let unlock = record[end..end + 32]
  var existing = arr 32 byte
  if credential.len != 0 then { if !decryptcredential credential unlock existing then return None }
  if tail == 80 then {
    var provided = arr 32 byte
    if !decryptcredential record[end + 32..record.len] unlock provided then return None
    if credential.len != 0 && !std.ap.equal existing provided then return None
    if credential.len == 0 then {
      for b in record[end + 32..record.len] { push credential b }
      commit credential
    }
    existing = provided
  } else if credential.len == 0 then return None
  for i in 0..16 {
    p.account[i] = existing[i]
    p.seed[i] = existing[16 + i]
  }
  Some p
}

fn decryptcredential record str, unlock str, result view byte -> bool = {
  if record.len != 80 || unlock.len != 32 || result.len != 32 then return false
  let secret = std.quic.crypto.hmac unlock record[0..32]
  var keys = std.ap.crypto.Keys { std.ap.crypto.schedule secret }
  var body = arr 48 byte
  for i in 0..48 { body[i] = record[32 + i] }
  if !std.ap.crypto.open keys 1 "garden.ap.profile.v1" body then return false
  for i in 0..32 { result[i] = body[i] }
  true
}

-- Local source-owner operations, and its public source-pack v1 types.
const PUBLISH byte = 1

const FETCH byte = 2
const RECORD byte = 3
const READY byte = 4
const GAP byte = 5
const DROP byte = 6
const FAILED byte = 7
const IDLE byte = 8
const GET byte = 1
const OFFER byte = 2
const WANT byte = 3
const PACK byte = 4
const END byte = 5
const REFUSED byte = 6

type Source = rec
  out wchan arr byte,
  inbox rchan arr byte,
  pending arr 4097 byte,
  used int,
  need int,
  closed bool

type Transfer = rec
  mode byte,
  root arr 32 byte,
  attempt arr 8 byte,
  peer arr 16 byte,
  request arr 8 byte

-- Forward a terminal sentinel as well as messages. A select receive alone
-- does not wake on closure, so an idle remote subscription also ends.
fn forward input rchan arr byte, out wchan arr byte = {
  for packet in input { if !send out packet then return }
  let ended = send out (copy "")
}

fn incoming source ref Source, wait bool -> arr byte = {
  var chunk = copy ""
  if wait then {
    if let data = recv source.inbox then chunk = data
  } else {
    select {
      recv source.inbox data => chunk = data
      default => return copy ""
    }
  }
  fragment source chunk
}

fn fragment source ref Source, chunk str -> arr byte = {
  if chunk.len == 0 then {
    source.closed = true
    return copy ""
  }
  if chunk[0] == 255 then {
    if source.need == 0 || chunk.len != source.need - source.used + 1 then panic "source fragment"
    for i in 1..chunk.len { source.pending[source.used + i - 1] = chunk[i] }
    let n = source.need
    source.need = 0
    return copy source.pending[0..n]
  }
  source.need = 0
  if chunk.len < 3 then panic "source header"
  let n = int chunk[0] * 256 + int chunk[1]
  if n < 1 || n > 4097 || chunk.len > 2 + n then panic "source length"
  if chunk.len == n + 2 then return copy chunk[2..chunk.len]
  if chunk.len != 4000 then panic "source fragment length"
  source.used = chunk.len - 2
  source.need = n
  for i in 0..source.used { source.pending[i] = chunk[2 + i] }
  copy ""
}

fn notify source ref Source, op byte, data str -> bool = {
  if data.len > 4096 then return false
  var bytes = arr 4099 byte
  let n = 1 + data.len
  bytes[0] = byte (n / 256)
  bytes[1] = byte (n % 256)
  bytes[2] = op
  for i in 0..data.len { bytes[3 + i] = data[i] }
  let end = if 2 + n < 4000 then 2 + n else 4000
  if !send source.out (copy bytes[0..end]) then return false
  if n + 2 > end then {
    bytes[end - 1] = 255
    return send source.out (copy bytes[end - 1..n + 2])
  }
  true
}

fn choose t ref Transfer, data str -> bool = {
  if data.len == 1 && data[0] == IDLE || data.len == 33 && data[0] == DROP && std.ap.equal data[1..33] t.root then {
    t = Transfer { }
    return true
  }
  if data.len == 0 then return false
  if !(data[0] == PUBLISH && data.len == 33 || data[0] == FETCH && data.len == 41) then return false
  t = Transfer { mode = data[0] }
  for i in 0..32 { t.root[i] = data[i + 1] }
  if t.mode == FETCH then for i in 0..8 { t.attempt[i] = data[33 + i] }
  true
}

fn outbound t ref Transfer, state ref std.ap.Session, s ref std.quic.Stream, data str -> bool = {
  let zero = arr 16 byte
  if data.len == 33 && data[0] == DROP then return true
  if data.len < 11 || data[0] != RECORD || data[1] != 1 then return false
  if std.ap.equal t.peer zero then return true
  let id = data[3..11]
  let op = data[2]
  if t.mode == FETCH && op == GET then {
    if data.len != 43 || !std.ap.equal t.root data[11..43] then return true
    for i in 0..8 { t.request[i] = id[i] }
  } else if !std.ap.equal id t.request then return true
  if !std.ap.transmit state s t.peer data[1..data.len] then return false
  if t.mode == PUBLISH && (op == END || op == REFUSED) then {
    t.peer = zero
    t.request = arr 8 byte
  }
  true
}

-- One published root offers itself to seekers with a single encrypted
-- byte. Every source-pack frame, including GET, is directed.
fn delivered t ref Transfer, state ref std.ap.Session, s ref std.quic.Stream, source ref Source, event ref std.ap.Delivery -> bool = {
  let empty = arr 16 byte
  if event.data.len == 1 then {
    if t.mode == PUBLISH && std.ap.equal event.data "?" && !event.direct then return std.ap.transmit state s event.sender "H"
    if t.mode == FETCH && std.ap.equal event.data "H" && event.direct && std.ap.equal t.peer empty then {
      t.peer = event.sender
      return notify source READY t.attempt
    }
    return true
  }
  if !event.direct || event.data.len < 10 || event.data.len > 4096 || event.data[0] != 1 then return true
  let op = event.data[1]
  if t.mode == PUBLISH && op == GET then {
    let zeroid = arr 8 byte
    if event.data.len != 42 || std.ap.equal event.data[2..10] zeroid || !std.ap.equal event.data[10..42] t.root then return true
    if !std.ap.equal t.peer empty && (!std.ap.equal t.peer event.sender || !std.ap.equal t.request event.data[2..10]) then {
      var refused = arr 10 byte
      for i in 0..10 { refused[i] = event.data[i] }
      refused[1] = REFUSED
      return std.ap.transmit state s event.sender refused
    }
    t.peer = event.sender
    for i in 0..8 { t.request[i] = event.data[2 + i] }
  }
  if !std.ap.equal event.sender t.peer || !std.ap.equal event.data[2..10] t.request then return true
  if t.mode == PUBLISH && op != GET && op != WANT then return true
  if t.mode == FETCH && op != OFFER && op != PACK && op != END && op != REFUSED then return true
  notify source RECORD event.data
}

fn network t ref Transfer, state ref std.ap.Session, s ref std.quic.Stream, source ref Source, frame view byte -> bool = {
  let op = frame[0]
  let empty = arr 16 byte
  if op == std.ap.PRESENT && frame.len == 33 then {
    if !std.ap.present state frame[1..17] then return false
    if t.mode == FETCH && std.ap.equal t.peer empty then {
      return std.ap.transmit state s empty "?"
    }
    return true
  }
  if op == std.ap.GONE && frame.len == 17 then {
    let index = std.ap.locate state frame[1..17]
    if index < 0 || std.ap.equal empty frame[1..17] then return false
    state.peers[index] = std.ap.Member { }
    return !std.ap.equal t.peer frame[1..17]
  }
  if (op == std.ap.ACCEPTED || op == std.ap.UNAVAILABLE) && frame.len == 9 then {
    let seq = std.quic.crypto.paddedword frame 1
    if seq == 0 || seq > state.seq || seq != state.ack + 1 then return false
    state.ack = seq
    return op == std.ap.ACCEPTED
  }
  if op == std.ap.DELIVERY then if let event = std.ap.delivery state frame then {
    var e = event
    return delivered t state s source e
  }
  false
}

fn session t ref Transfer, p ref Profile, q ref std.quic.Service, source ref Source, joined ref bool = {
  let status, conn = std.quic.connect q p.ip p.port p.name[0..p.namesize] "garden-ap/1" p.ca[0..p.casize]
  if status != std.quic.Ok then return
  var connection = try conn
  let opened, stream = std.quic.open connection
  if opened != std.quic.Ok then return
  var s = try stream
  var r = std.ap.Reader { }
  var state = std.ap.Session { }
  if !std.ap.login r s p.name[0..p.namesize] p.account p.seed t.root state then return
  joined = true
  print "Garden AP joined\n"
  if t.mode == FETCH then {
    let empty = arr 16 byte
    if !std.ap.transmit state s empty "?" then return
  }
  while true {
    let local = incoming source false
    if source.closed then return
    if local.len > 0 then {
      if choose t local then return
      if !outbound t state s local then return
    }
    if r.begin == r.end then {
      let piece = if local.len == 0 then std.quic.waitread s else std.quic.read s
      if piece.status == std.quic.Ok then {
        for i in 0..piece.bytes.len { r.pending[i] = piece.bytes[i] }
        r.begin = 0
        r.end = piece.bytes.len
      } else if piece.status != std.quic.Again then return
    }
    if r.begin != r.end then {
      var frame = std.ap.readframe r s
      if frame.len == 0 || !network t state s source frame then return
    }
  }
}

fn unlock provision rchan arr byte, out wchan opt Profile = {
  var closed = false
  while !closed {
    if let unlocked = profile (clone provision) closed then {
      let sent = send out (Some unlocked)
      return
    }
    if !closed then print "Garden AP profile locked\n"
  }
  let sent = send out None
}

-- Pick up a new root even if account admission or the server is down.
fn main = {
  let back, channelin = endpoint Boot
  var boot = try recv channelin
  let service = boot.service
  let tx = boot.tosource
  let rx = boot.source
  let setup = boot.profile
  var q = std.quic.Service { try service }
  let queue, inbox = channel arr byte
  let input = go forward (try rx) queue
  var source = Source { out = try tx, inbox = inbox }
  let offer, result = channel opt Profile
  let unlocking = go unlock (try setup) offer
  var p = Profile { }
  var t = Transfer { }
  var ready = false
  while !ready {
    select {
      recv result value => {
        if let unlocked = value then {
          p = unlocked
          ready = true
        } else return
      }
      recv source.inbox chunk => {
        let command = fragment source chunk
        if source.closed then return
        let chosen = choose t command
      }
    }
  }
  print "Garden AP profile unlocked\n"
  var failures = 0
  while true {
    while t.mode == 0 || failures >= 3 {
      let command = incoming source true
      if source.closed then return
      if choose t command then failures = 0
    }
    var joined = false
    session t p q source joined
    if source.closed then return
    if joined then failures = 0 else failures = failures + 1
    if failures == 3 then {
      print "Garden AP sign-in unavailable. Publish or Add to retry.\n"
      if t.mode == FETCH && !notify source FAILED t.attempt then return
    }
    t.peer = arr 16 byte
    t.request = arr 8 byte
    if !notify source GAP "" then return
    let pending = incoming source false
    if source.closed then return
    if pending.len > 0 && choose t pending then failures = 0
  }
}
