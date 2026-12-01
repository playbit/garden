-- The Garden access point client. It authenticates with a Playbit account
-- and relays encrypted source transfers between peers over a QUIC stream.
-- The source cell owns the graph and the QUIC cell owns the connection.

type Boot = rec
  service opt wchan std.quic.Request,
  tosource opt wchan arr byte,
  source opt rchan arr byte,
  profile opt rchan arr byte,
  tohome opt wchan arr byte,
  home opt rchan arr byte,
  blobs opt rchan fs.transfer.Open

type Profile = rec
  ip arr 4 byte,
  port u16,
  blobport u16,
  name arr 253 byte,
  ca arr 3972 byte,
  namesize int,
  casize int,
  account arr 16 byte,
  seed arr 16 byte,
  unlock arr 32 byte,
  display buffer 254 byte,
  email buffer 254 byte,
  token arr 32 byte,
  scope arr 32 byte,
  enrolled bool

-- A variable-sized persistent root lives in a profile-local space. Its
-- blocks hold only the encrypted credential. The unlock key stays in RAM.
persist credential buffer byte

global active Profile = Profile { }
global epoch int = 0

-- Account changes close the parent of the stream on loan to the filesystem.
global uploadconnection opt std.quic.Connection = None

fn accountchanged = {
  epoch = epoch + 1
  uploadconnection = None
}

fn portrecord input rchan arr byte, closed ref bool, carry ref buffer 8000 byte -> opt buffer 3980 byte = {
  var record = buffer 3980 byte
  var length = 0
  loop {
    if carry.len >= 2 then {
      length = int carry[0] * 256 + int carry[1]
      if length < 1 || length > 3978 then {
        trim carry
        return None
      }
      if carry.len >= length + 2 then break
    }
    if let chunk = recv input then {
      if chunk.len == 0 || chunk.len > 4000 then {
        trim carry
        return None
      }
      for b in chunk { push carry b }
    } else {
      closed = true
      return None
    }
  }
  for i in 0..length + 2 { push record carry[i] }
  var rest = buffer 4000 byte
  for i in length + 2..carry.len { push rest carry[i] }
  trim carry
  for b in rest { push carry b }
  Some record
}

-- A restored disk can receive a new host key. Only a fresh proof confirmed
-- by Home may replace the unreadable credential. Headless unlock stays strict.
fn profile record str, home bool -> opt Profile = {
  if record.len < 44 || record[2] != 1 && record[2] != 3 then return None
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
  var tail = record.len - end - 32
  if record[2] == 3 then {
    if tail < 2 then return None
    p.blobport = u16 record[record.len - 2] << 8 | u16 record[record.len - 1]
    if p.blobport == 0 then return None
    tail = tail - 2
  }
  if tail != 0 && (tail < 80 || tail > 589) then return None
  let unlock = record[end..end + 32]
  for i in 0..32 { p.unlock[i] = unlock[i] }
  if credential.len != 0 && !decryptcredential credential unlock p && (!home || tail != 0) then return None
  if tail >= 80 then {
    var provided = Profile { }
    if !decryptcredential record[end + 32..end + 32 + tail] unlock provided then return None
    if p.enrolled && (!std.ap.equal provided.account p.account || !std.ap.equal provided.seed p.seed) then return None
    if !p.enrolled then {
      trim credential
      for b in record[end + 32..end + 32 + tail] { push credential b }
      commit credential
      p.account = provided.account
      p.display = provided.display
      p.email = provided.email
      p.seed = provided.seed
      p.enrolled = true
    } else if provided.email.len > 0 && !std.ap.equal provided.email p.email then {
      p.email = provided.email
      account.save p record[end + 32..end + 48]
    }
  }
  Some p
}

-- Ordinary v1 Home records displayed the confirmed email. The canonical
-- ID is checked again when using that selector on a cold relay sign-in.
fn decryptcredential record str, unlock str, p ref Profile -> bool = {
  use std.ap.crypto
  if record.len < 80 || record.len > 589 || unlock.len != 32 then return false
  let secret = std.quic.crypto.hmac unlock record[0..32]
  var keys = crypto.Keys { crypto.schedule secret }
  var body = copy record[32..record.len]
  if !crypto.open keys 1 "garden.ap.profile.v1" body then return false
  var split = 32
  let end = body.len - 16
  while split < end && body[split] != 0 { split = split + 1 }
  if split - 32 > 254 || end - split - 1 > 254 then return false
  for i in 0..16 {
    p.account[i] = body[i]
    p.seed[i] = body[16 + i]
  }
  for i in 32..split { push p.display body[i] }
  if split == end then {
    for b in p.display {
      if b == 64 then {
        for c in p.display { push p.email c }
        break
      }
    }
  }
  if split < end then { for i in split + 1..end { push p.email body[i] } }
  p.enrolled = true
  true
}

-- Local source-owner operations, and its public source-pack v2 types.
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
const ASSETS byte = 7

type Source = rec
  out wchan arr byte,
  inbox rchan arr byte,
  pending arr 4097 byte,
  used int,
  need int,
  closed bool,
  epoch int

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
  let _ = send out (copy "")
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
  if chunk.len == 1 && chunk[0] == 0 then return copy "\0"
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

-- Source synchronously commits each PACK. A large closure can fill the
-- inter-cell pending queue while the next verified frame is already here.
fn sendpart source ref Source, bytes str, deadline MonoTime -> bool = {
  while monotime () < deadline { if send source.out (copy bytes) then return true }
  false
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
  let deadline = monotime () + 5sec
  if !sendpart source bytes[0..end] deadline then return false
  if n + 2 > end then {
    bytes[end - 1] = 255
    return sendpart source bytes[end - 1..n + 2] deadline
  }
  true
}

fn choose t ref Transfer, source ref Source, data str -> bool = {
  if data.len == 1 && data[0] == 0 then {
    source.epoch = epoch
    if t.mode != 0 then { let _ = notify source FAILED t.attempt }
    t = Transfer { }
    return true
  }
  if data.len == 1 && data[0] == IDLE || data.len == 33 && data[0] == DROP && std.ap.equal data[1..33] t.root then {
    t = Transfer { }
    return true
  }
  if data.len == 0 then return false
  if data.len != 41 || !(data[0] == PUBLISH || data[0] == FETCH) then return false
  t = Transfer { mode = data[0] }
  for i in 0..32 { t.root[i] = data[i + 1] }
  for i in 0..8 { t.attempt[i] = data[33 + i] }
  true
}

-- A full recipient queue refuses a directed Send after consuming it. Keep
-- one source record until Accepted so a retry stays ahead of later records.
type PendingRecord = rec
  peer arr 16 byte,
  seq u64,
  deadline MonoTime,
  data buffer 4096 byte

fn outbound t ref Transfer, state ref std.ap.Session, s ref std.quic.Stream, version int, data str, pending ref PendingRecord -> bool = {
  let zero = arr 16 byte
  if data.len == 33 && data[0] == DROP then return true
  if data.len < 11 || data[0] != RECORD || data[1] != 2 then return false
  if std.ap.equal t.peer zero then return true
  let id = data[3..11]
  let op = data[2]
  if t.mode == FETCH && op == GET then {
    if data.len != 43 || !std.ap.equal t.root data[11..43] then return true
    for i in 0..8 { t.request[i] = id[i] }
  } else if !std.ap.equal id t.request then return true
  if !transmit state s version t.peer data[1..data.len] then return false
  pending = PendingRecord { peer = t.peer, seq = state.seq, deadline = monotime () + 5sec }
  for b in data[1..data.len] { push pending.data b }
  if t.mode == PUBLISH && (op == END || op == REFUSED) then {
    t.peer = zero
    t.request = arr 8 byte
  }
  true
}

-- The discovery query and offer name the source-pack version.
-- Every source-pack frame, including GET, is directed.
fn delivered t ref Transfer, state ref std.ap.Session, s ref std.quic.Stream, version int, source ref Source, event ref std.ap.Delivery -> bool = {
  use std.ap
  let empty = arr 16 byte
  if event.data.len == 2 then {
    if t.mode == PUBLISH && ap.equal event.data "?2" && !event.direct then return transmit state s version event.sender "H2"
    if t.mode == FETCH && ap.equal event.data "H2" && event.direct && ap.equal t.peer empty then {
      t.peer = event.sender
      return notify source READY t.attempt
    }
    return true
  }
  if !event.direct || event.data.len < 10 || event.data.len > 4096 || event.data[0] != 2 then return true
  let op = event.data[1]
  if t.mode == PUBLISH && op == GET then {
    let zeroid = arr 8 byte
    if event.data.len != 42 || ap.equal event.data[2..10] zeroid || !ap.equal event.data[10..42] t.root then return true
    if !ap.equal t.peer empty && (!ap.equal t.peer event.sender || !ap.equal t.request event.data[2..10]) then {
      var refused = arr 10 byte
      for i in 0..10 { refused[i] = event.data[i] }
      refused[1] = REFUSED
      return transmit state s version event.sender refused
    }
    t.peer = event.sender
    for i in 0..8 { t.request[i] = event.data[2 + i] }
  }
  if !ap.equal event.sender t.peer || !ap.equal event.data[2..10] t.request then return true
  if t.mode == PUBLISH && op != GET && op != WANT then return true
  if t.mode == FETCH && op != OFFER && op != ASSETS && op != PACK && op != END && op != REFUSED then return true
  notify source RECORD event.data
}

fn network t ref Transfer, state ref std.ap.Session, s ref std.quic.Stream, version int, pending ref PendingRecord, r ref std.ap.Reader, frame view byte -> bool = {
  use std.ap
  let op = frame[0]
  let empty = arr 16 byte
  if op == ap.TOKEN then {
    for i in 0..32 { active.token[i] = frame[i + 1] }
    return true
  }
  if op == ap.PRESENCE && ap.equal state.room frame[1..33] then {
    let id = frame[33..49]
    if frame[65] == 1 then {
      if !ap.present state frame[33..65] then {
        r.malformed = true
        return false
      }
      if t.mode == FETCH && ap.equal t.peer empty then return transmit state s version empty "?2"
      return true
    }
    let index = ap.locate state id
    if frame[65] != 0 || index < 0 || ap.equal empty id || !ap.equal state.peers[index].account frame[49..65] then {
      r.malformed = true
      return false
    }
    state.peers[index] = ap.Member { }
    return !ap.equal t.peer id
  }
  if (op == ap.ACCEPTED || op == ap.UNAVAILABLE) && frame.len == 9 then {
    let seq = std.quic.crypto.paddedword frame 1
    if seq == 0 || seq > state.seq || seq != state.ack + 1 then {
      r.malformed = true
      return false
    }
    state.ack = seq
    if seq != pending.seq then return op == ap.ACCEPTED
    if op == ap.ACCEPTED then {
      pending = PendingRecord { }
      return true
    }
    if monotime () >= pending.deadline || ap.locate state pending.peer < 0 then return false
    if !transmit state s version pending.peer pending.data then return false
    pending.seq = state.seq
    return true
  }
  r.malformed = true
  false
}

-- Home advances the account epoch on sign-out and account change. Recheck
-- it before every submitted write, including retries under backpressure.
fn writecurrent s ref std.quic.Stream, bytes str, version int, deadline MonoTime -> bool = {
  while epoch == version && monotime () < deadline {
    let written = std.quic.write s bytes
    if written == std.quic.Ok then return true
    if written != std.quic.Again then return false
  }
  false
}

fn transmit state ref std.ap.Session, s ref std.quic.Stream, version int, dest str, data str -> bool = std.ap.sendstream state dest data.len { bytes =>
  writecurrent s bytes version (monotime () + 10sec)
} { pos chunk =>
  for i in 0..chunk.len { chunk[i] = data[pos + i] }
  true
}

fn openrelay p ref Profile, q ref std.quic.Service, room str, earlyjoin bool -> opt std.quic.Connection, opt std.quic.Stream = {
  use std.ap std.quic
  let name = p.name[0..p.namesize]
  if ap.equal p.token (arr 32 byte) then {
    let _, connection = quic.connect q p.ip p.port name ap.ALPN p.ca[0..p.casize]
    if let opened = connection then {
      var c = opened
      let _, stream = quic.firststream c
      return Some c, stream
    }
    return None, None
  }
  var prefix = buffer 74 byte
  for b in ap.header ap.RESUME 32 { push prefix b }
  for b in p.token { push prefix b }
  if earlyjoin then {
    for b in ap.header ap.JOIN 32 { push prefix b }
    for b in room { push prefix b }
  }
  let _, c, stream = quic.connectopen q p.ip p.port name ap.ALPN p.ca[0..p.casize] p.scope prefix
  c, stream
}

-- Source records top out at 4096 bytes. Authenticate and skip larger
-- application messages without growing the source owner's buffer.
fn session t ref Transfer, profile Profile, q ref std.quic.Service, source ref Source, earlyjoin bool, joined ref bool, retrycold ref bool = {
  let version = epoch
  var p = profile
  var state = std.ap.Session { root = t.root, room = std.ap.topic t.root, token = p.token }
  let conn, stream = openrelay p q state.room earlyjoin
  if let connected = conn then {
    var c = connected
    if let opened = stream then {
      var s = opened
      var r = std.ap.Reader { deadline = monotime () + 10sec }
      conversation t p s r state source version earlyjoin joined retrycold
      if r.malformed && version == epoch then std.quic.closewitherror c 1
    }
  }
}

fn conversation t ref Transfer, p ref Profile, s ref std.quic.Stream, r ref std.ap.Reader, state ref std.ap.Session, source ref Source, version int, earlyjoin bool, joined ref bool, retrycold ref bool = {
  use std.ap std.quic
  if epoch != version then return
  if ap.equal p.token (arr 32 byte) then {
    if p.email.len == 0 then return
    let nonce = ap.emailchallenge r s p.email
    if nonce.len != 32 || epoch != version then return
    let request = ap.proof p.name[0..p.namesize] p.email p.seed ap.EmailLogin nonce
    if !writecurrent s request version r.deadline || ap.signedin r s state != ap.Admitted || epoch != version || !ap.equal state.account p.account then return
    active.token = state.token
    if ap.equal p.scope (arr 32 byte) then active.scope = quic.crypto.hmac p.seed state.token
  } else {
    let n, op = ap.prefix r s
    if epoch != version then return
    if n == 1 && op == ap.DENIED then {
      active.token = arr 32 byte
      retrycold = true
      return
    }
    if n != 17 || op != ap.RESUMED then {
      if n != 0 then r.malformed = true
      return
    }
    if !ap.take r s state.id then return
    if ap.equal state.id (arr 16 byte) then {
      r.malformed = true
      return
    }
  }
  if ap.equal p.token (arr 32 byte) || !earlyjoin then {
    var join = buffer 37 byte
    for b in ap.header ap.JOIN 32 { push join b }
    for b in state.room { push join b }
    if !writecurrent s join version r.deadline then return
  }
  if !ap.snapshot r s state || epoch != version then return
  active.token = state.token
  if t.mode == PUBLISH && !notify source READY t.attempt then return
  joined = true
  print "Garden AP joined\n"
  if t.mode == FETCH then {
    let empty = arr 16 byte
    if !transmit state s version empty "?2" then return
  }
  var pending = PendingRecord { }
  while epoch == version {
    if pending.seq != 0 && monotime () >= pending.deadline then return
    var local = copy ""
    if pending.seq == 0 then local = incoming source false
    if source.closed then return
    if local.len > 0 then {
      if choose t source local then return
      if !outbound t state s version local pending then return
    }
    if r.begin == r.end then {
      let piece = if local.len == 0 then quic.waitread s else quic.read s
      if piece.status == quic.Ok then {
        for i in 0..piece.bytes.len { r.pending[i] = piece.bytes[i] }
        r.begin = 0
        r.end = piece.bytes.len
      } else if piece.status != quic.Again then return
    }
    if r.begin != r.end && epoch == version then {
      r.deadline = monotime () + 10sec
      let n, op = ap.prefix r s
      if n == 0 || epoch != version then return
      if op == ap.MESSAGE then {
        var body = arr 4096 byte
        let message = ap.readmessage state r s n { pos bytes =>
          if epoch != version || pending.seq != 0 && monotime () >= pending.deadline then return false
          if n <= 89 + 4096 then { for i in 0..bytes.len { body[pos + i] = bytes[i] } }
          true
        }
        if let verified = message then {
          if epoch != version then return
          if n <= 89 + 4096 then {
            var event = verified
            event.data = copy body[0..n - 89]
            if !delivered t state s version source event then return
          }
        } else return
      } else {
        var frame = ap.control r s n op
        if epoch != version || frame.len == 0 || !network t state s version pending r frame then return
      }
    }
  }
}

fn unlock provision rchan arr byte, out wchan opt Profile, recover bool = {
  var closed = false
  var carry = buffer 8000 byte
  var ready = false
  while !closed {
    if let record = portrecord (clone provision) closed carry then {
      if ready then {
        if record[2] == 2 && record.len == 7 then { for i in 0..4 { active.ip[i] = record[3 + i] } }
      } else if let unlocked = profile record recover then {
        active = unlocked
        ready = send out (Some unlocked)
      } else print "Garden AP profile locked\n"
    }
  }
  if !ready then { let _ = send out None }
}

-- Downloads are anonymous. For an upload, bind authentication and stream
-- handoff to the same active account that accepted the request.
fn blobstream q ref std.quic.Service, p ref Profile, open ref fs.transfer.Open -> bool = {
  let version = epoch
  if p.blobport == 0 || open.upload && !p.enrolled then return false
  let name = p.name[0..p.namesize]
  let _, connected = std.quic.connect q p.ip p.blobport name "garden-blob/2" p.ca[0..p.casize]
  if let c = connected then {
    var conn = c
    let _, ready = std.quic.firststream conn
    if let s = ready then {
      var stream = s
      if open.upload then {
        use std.ap
        var r = ap.Reader { deadline = monotime () + fs.transfer.TIMEOUT }
        if !writecurrent stream (ap.identify p.account) version r.deadline then return false
        let nonce = ap.challenge r stream
        if nonce.len != 32 || epoch != version then return false
        let proof = ap.proof name p.account p.seed ap.BlobLogin nonce
        if !writecurrent stream proof version r.deadline then return false
        var state = ap.Session { }
        if ap.welcome r stream state != ap.Admitted || epoch != version then return false
        uploadconnection = Some conn
      }
      if send open.reply fs.transfer.Offer { Some (clone stream.out), Some (clone stream.inbox) } then {
        let _ = recv open.done
      }
      if open.upload then { uploadconnection = None }
      return true
    }
  }
  false
}

fn blobstreams q std.quic.Service, requests rchan fs.transfer.Open -> int = {
  for request in requests {
    var open = request
    var p = active
    var service = std.quic.Service { clone q.out }
    if p.namesize == 0 || !blobstream service p open then {
      let _ = send open.reply fs.transfer.Offer { }
    }
  }
  0
}

fn main = {
  let _, channelin = endpoint Boot
  var boot = try recv channelin
  let service = boot.service
  let tx = boot.tosource
  let rx = boot.source
  let setup = boot.profile
  var q = std.quic.Service { try service }
  var blobwork = HomeWork { }
  if let requests = boot.blobs then {
    blobwork.worker = Some (go blobstreams std.quic.Service { clone q.out } requests)
  }
  let queue, inbox = channel arr byte
  let _ = go forward (try rx) (clone queue)
  var source = Source { out = try tx, inbox = inbox }
  let offer, result = channel opt Profile
  var h = HomeWork { }
  var recover = false
  let notifyhome, records = channel arr byte
  if let out = boot.tohome then if let commands = boot.home then {
    recover = true
    h.worker = Some (go homes channelin records std.quic.Service { clone q.out } commands out (clone queue))
  }
  let _ = go unlock (try setup) offer recover
  var t = Transfer { }
  var ready = false
  while !ready {
    select {
      recv result value => { if let _ = value then { ready = true } else return }
      recv source.inbox chunk => {
        let command = fragment source chunk
        if source.closed then return
        let _ = choose t source command
      }
    }
  }
  print "Garden AP profile unlocked\n"
  if recover then { let _ = send notifyhome (copy "") }
  var failures = 0
  while true {
    while t.mode == 0 || failures >= 3 || source.epoch != epoch {
      let command = incoming source true
      if source.closed then return
      if choose t source command then failures = 0
      if !active.enrolled && t.mode != 0 then {
        let _ = notify source FAILED t.attempt
        t = Transfer { }
      }
    }
    let version = epoch
    var joined = false
    var retrycold = false
    session t active q source (!recover) joined retrycold
    if retrycold then continue
    if source.closed then return
    if epoch != version then {
      failures = 0
    } else if joined then failures = 0 else failures = failures + 1
    if failures == 3 then {
      print "Garden AP sign-in unavailable. Publish or Add to retry.\n"
      if t.mode != 0 && !notify source FAILED t.attempt then return
    }
    t.peer = arr 16 byte
    t.request = arr 8 byte
    if !notify source GAP "" then return
    let pending = incoming source false
    if source.closed then return
    if pending.len > 0 && choose t source pending then failures = 0
  }
}

fn homeaccount q std.quic.Service, rx rchan arr byte, tx wchan arr byte, wake wchan arr byte -> int = {
  account.serve q rx tx wake
  0
}

fn status -> arr byte = {
  var label = active.display
  if active.enrolled && label.len == 0 then {
    let digits = "0123456789abcdef"
    for b in active.account {
      push label digits[int b / 16]
      push label digits[int b % 16]
    }
  }
  std.account.packet std.account.STATUS 0 label
}

-- The profile port and sharing session outlive the desktop. Dropping the
-- old worker cancels pending account operations before accepting a new Home.
fn homes bindings rchan Boot, updates rchan arr byte, q std.quic.Service, input rchan arr byte, output wchan arr byte, wake wchan arr byte -> int = {
  var dest = output
  var job = HomeWork { }
  var ready = false
  job.worker = Some (go homeaccount std.quic.Service { clone q.out } input (clone dest) (clone wake))
  loop {
    select {
      recv bindings grant => {
        var next = grant
        if let tx = next.tohome then if let rx = next.home then {
          job.worker = None
          dest = tx
          job.worker = Some (go homeaccount std.quic.Service { clone q.out } rx (clone dest) (clone wake))
          if ready then { let _ = send dest (status ()) }
        }
      }
      recv updates message => {
        if message.len == 0 then {
          ready = true
          let _ = send dest (status ())
        } else {
          let _ = send dest message
        }
      }
    }
  }
  0
}

type HomeWork = rec worker opt task int
