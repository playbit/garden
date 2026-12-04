-- The Garden access point client. It authenticates with a Playbit account
-- and relays encrypted source transfers between peers over a QUIC stream.
-- The source cell owns the graph and the QUIC cell owns the connection.
-- The vault owns the account key: this cell asks it for proofs.

-- Init grants up to seven handles first, then the two vault handles and
-- optionally the two selected-store handles and a vault-open notification.
-- A later message rebinds Home.
type Boot = rec
  service opt wchan std.quic.Request,
  out opt wchan arr byte,
  inbox opt rchan arr byte,
  profile opt rchan arr byte,
  tohome opt wchan arr byte,
  home opt rchan arr byte,
  blobs opt rchan fs.transfer.Open,
  tovault opt wchan arr byte,
  vault opt rchan arr byte

type Profile = rec
  ip arr 4 byte,
  port u16,
  blobport u16,
  name arr 253 byte,
  ca arr 3972 byte,
  namesize int,
  casize int,
  readcasize int,
  account arr 16 byte,
  slot byte,
  display buffer 254 byte,
  email buffer 254 byte,
  token arr 32 byte,
  scope arr 32 byte,
  generation u64,
  enrolled bool

global active Profile = Profile { }
global epoch int = 0

-- True once main has the profile. Until then no session runs and no
-- upload signs in: the account read from the vault may yet be replaced by
-- a record's enrollment, and that change advances no epoch.
global serving bool = false

-- Account changes close the parent of the stream on loan to the filesystem.
global uploadconnection opt std.quic.Connection = None

fn accountchanged live bool = {
  active.generation = active.generation + 1
  store.identitychanged ()
  if live then {
    epoch = epoch + 1
    uploadconnection = None
  }
}

-- The bootstrap endpoint and its public TLS root ship with the AP client.
-- Init grants the bound DER bytes from the initramfs system asset catalog.
resource AMAZON_ROOT_CA_3 "sys/ap/amazon-root-ca-3.der" = v1 "18ce6cfe7bf14e60b2e347b8dfe868cb31d02ebb3ada271569f50343b46db3a4" 442

fn publicprofile -> Profile = {
  let name = "ap.playbit.garden"
  var p = Profile { port = 443, blobport = 4434, namesize = name.len, casize = AMAZON_ROOT_CA_3.len }
  for i in 0..name.len { p.name[i] = name[i] }
  for i in 0..p.casize { p.ca[i] = AMAZON_ROOT_CA_3[i] }
  p
}

-- A headless enrollment: the key slot the host deposited the account key
-- under, the account it expects and the sign-in email.
type Enrollment = rec slot byte, account arr 16 byte, email buffer 254 byte

-- The relay's address, name and trust anchor, and no key. A blob port and
-- an enrollment are optional.
fn profile record str, enrolling ref Enrollment -> opt Profile = {
  if record.len == 0 then return None
  var p = Profile { }
  var end = 1
  var tail = record.len - 1
  if record[0] == 0 then p = publicprofile () else {
    if record.len < 10 || record.len > 3978 || record[0] != 1 && record[0] != 3 && record[0] != 4 then return None
    for i in 0..4 { p.ip[i] = record[1 + i] }
    p.port = u16 record[5] << 8 | u16 record[6]
    let n = int record[7]
    end = 10 + n + int record[8] * 256 + int record[9]
    if n == 0 || n > 253 || end <= 10 + n || end > record.len || p.port == 0 then return None
    p.namesize = n
    p.casize = end - 10 - n
    for i in 0..n { p.name[i] = record[10 + i] }
    for i in 0..p.casize { p.ca[i] = record[10 + n + i] }
    tail = record.len - end
    if record[0] == 3 || record[0] == 4 then {
      if tail < 2 then return None
      p.blobport = u16 record[record.len - 2] << 8 | u16 record[record.len - 1]
      if p.blobport == 0 then return None
      tail = tail - 2
      if record[0] == 4 then {
        if tail < 3 then return None
        let length = int record[record.len - 4] * 256 + int record[record.len - 3]
        if length == 0 || length > tail - 2 || length > p.ca.len - p.casize then return None
        tail = tail - length - 2
        for i in 0..length { p.ca[p.casize + i] = record[end + tail + i] }
        p.readcasize = length
      }
    }
  }
  enrolling = Enrollment { }
  if tail == 0 then return Some p
  if tail < 18 || tail > 271 || record[end] != 1 && record[end] != 2 then return None
  enrolling.slot = record[end]
  for i in 0..16 { enrolling.account[i] = record[end + 1 + i] }
  var addressed = false
  for b in record[end + 17..end + tail] {
    if b <= 32 || b == 127 then return None
    if b == 64 then addressed = true
    push enrolling.email b
  }
  if !addressed then return None
  Some p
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
  if op == ap.PRESENCE then {
    if !ap.presence state frame then {
      r.malformed = true
      return false
    }
    if frame[65] == 0 then return !ap.equal t.peer frame[33..49]
    if t.mode == FETCH && ap.equal t.peer empty then return transmit state s version empty "?2"
    return true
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
fn writecurrent s ref std.quic.Stream, bytes str, version int, deadline MonoTime -> bool = std.ap.writeguarded s bytes deadline {
  epoch == version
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
  let version = epoch
  let ca = p.ca[0..p.casize]
  var prefix = buffer 74 byte
  if !ap.equal p.token (arr 32 byte) then {
    for b in ap.header ap.RESUME 32 { push prefix b }
    for b in p.token { push prefix b }
    if earlyjoin then {
      for b in ap.header ap.JOIN 32 { push prefix b }
      for b in room { push prefix b }
    }
    if quic.prefixfits name ap.ALPN ca prefix then {
      let _, c, stream = quic.connectopen q p.ip p.port name ap.ALPN ca p.scope prefix
      return c, stream
    }
  }
  let _, connection = quic.connect q p.ip p.port name ap.ALPN ca
  if let opened = connection then {
    var c = opened
    if epoch != version then return None, None
    let _, stream = quic.firststream c
    if let ready = stream then {
      var s = ready
      if epoch == version && (prefix.len == 0 || writecurrent s prefix version (monotime () + 10sec)) then return Some c, Some s
    }
  }
  None, None
}

-- Source records top out at 4096 bytes. Authenticate and skip larger
-- application messages without growing the source owner's buffer.
fn session t ref Transfer, profile Profile, q ref std.quic.Service, v ref std.vault.Link, source ref Source, earlyjoin bool, joined ref bool, retrycold ref bool = {
  let version = epoch
  var p = profile
  var state = std.ap.Session { root = t.root, room = std.ap.topic t.root, token = p.token }
  let conn, stream = openrelay p q state.room earlyjoin
  if let connected = conn then {
    var c = connected
    if let opened = stream then {
      var s = opened
      requestdiscovery discovery
      var r = std.ap.Reader { deadline = monotime () + 10sec }
      conversation t p s r v state source version earlyjoin joined retrycold
      if r.malformed && version == epoch then std.quic.closewitherror c 1
    }
  }
}

fn conversation t ref Transfer, p ref Profile, s ref std.quic.Stream, r ref std.ap.Reader, v ref std.vault.Link, state ref std.ap.Session, source ref Source, version int, earlyjoin bool, joined ref bool, retrycold ref bool = {
  use std.ap
  if epoch != version then return
  if ap.equal p.token (arr 32 byte) then {
    if p.email.len == 0 then return
    var nonce = arr 32 byte
    if !ap.emailchallenge r s p.email nonce || epoch != version then return
    var proof = ap.AccountProof { }
    let signed = std.vault.accountproof v p.slot p.name[0..p.namesize] p.email ap.EmailLogin nonce proof
    if !signed || !ap.equal proof.account (arr 16 byte) && !ap.equal proof.account p.account || epoch != version then return
    if !writecurrent s proof.frame version r.deadline || ap.signedin r s state != ap.Admitted || epoch != version || !ap.equal state.account p.account then return
    active.token = state.token
    if ap.equal p.scope (arr 32 byte) then {
      let scoped, scope = std.vault.derive v (std.account.keyname p.slot) state.token
      if !scoped || epoch != version then return
      active.scope = scope
    }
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
      let piece = if local.len == 0 then std.quic.waitread s else std.quic.read s
      if piece.status == std.quic.Ok then {
        for i in 0..piece.bytes.len { r.pending[i] = piece.bytes[i] }
        r.begin = 0
        r.end = piece.bytes.len
      } else if piece.status != std.quic.Again then return
    }
    if r.begin != r.end && epoch == version then {
      r.deadline = monotime () + 10sec
      let n, op = ap.prefix r s
      if n == 0 || epoch != version then return
      if op == ap.MESSAGE then {
        var body = arr 4096 byte
        let message = ap.readmessage state r s n "" { pos bytes =>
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

-- A headless enrollment takes the path a sign-in from Home takes. The
-- proof must name the account the host expects, and the host's word is
-- the confirmation. Nothing of the proof's connection is kept: the first
-- session signs in again, as after a boot.
fn enroll q ref std.quic.Service, v ref std.vault.Link, e ref Enrollment, live bool -> bool = {
  var candidate = account.attempt q v active e.slot e.email 0
  if candidate.status != std.account.OFFER || !std.ap.equal candidate.profile.account e.account then return false
  candidate.profile.token = arr 32 byte
  candidate.profile.scope = arr 32 byte
  account.confirm v candidate live
}

-- What a profile record asks of the vault: the identity, read until this
-- cell is enrolled, and a headless enrollment's sign-in. An identity that
-- does not read is no bar to the enrollment, whose confirmation replaces
-- it as one from Home does. live is true once the profile is ready: a
-- change before that advances no epoch, since no wake would follow it and
-- nothing holds the account yet. A coroutine of its own, so that the
-- stacks of a sign-in are held only while one runs: a cell has 64, and
-- the development provisioning worker can live for the whole boot.
type Provision = rec status std.vault.Status, changed bool

fn provision service std.quic.Service, keeper std.vault.Link, enrolling Enrollment, live bool -> Provision = {
  var q = service
  var v = keeper
  var e = enrolling
  var done = Provision { }
  let before = epoch
  let mine = account.claim e.slot
  if !active.enrolled then done.status = account.reload v live done.changed
  if e.slot != 0 && (done.status == std.vault.Ok || done.status == std.vault.Absent || done.status == std.vault.Damaged) then {
    if mine && e.slot != active.slot && enroll q v e live then {
      done.changed = true
      done.status = std.vault.Ok
      print "Garden AP enrolled\n"
    } else print "Garden AP enrollment refused\n"
  }
  if mine then account.release v e.slot
  if epoch != before then done.changed = true
  done
}

-- Account fields can change during a boot. The endpoint and its two TLS
-- anchors belong to the original profile.
fn sameendpoint b Profile -> bool = {
  let a = ref active
  if a.port != b.port || a.blobport != b.blobport || a.casize != b.casize || a.readcasize != b.readcasize then return false
  if !std.ap.equal a.ip b.ip || !std.ap.equal a.name[0..a.namesize] b.name[0..b.namesize] then return false
  std.ap.equal a.ca[0..a.casize + a.readcasize] b.ca[0..b.casize + b.readcasize]
}

-- A locked vault closes the writer when a later device secret opens it.
fn retryunlock opened rchan arr byte, records wchan arr byte -> int = {
  let _ = recv opened
  let _ = send records (copy "\0")
  0
}

-- An explicit development boot can supply a profile through the agent.
-- Both boot paths read the identity from the vault,
-- which a headless Garden cannot do without. With Home, a locked vault
-- leaves this cell signed out, and Home asks the person about a reset.
-- The first identity read is no account change to a session: none ran
-- before it.
-- Only a Home reads notify: without one, a send there would never end.
-- The word that the profile is ready goes to Home's side from here and not
-- from main. Main sends to no coroutine of this cell and awaits none: it
-- only receives. So none that waits on main to read its inbox, as a Home's
-- worker does with its wake, can close a ring of waits through it.
-- An ordinary boot selects the built-in profile and retries the identity
-- read if the vault opens after first reporting Locked. Development
-- boots receive provisioning and enrollment records from the gateway.
-- Ignore empty setup probes sent before a headless key deposit.
fn unlock setup opt rchan arr byte, opened opt rchan arr byte, service std.quic.Service, keeper std.vault.Link, out wchan opt Profile, wake wchan arr byte, notify wchan arr byte, home bool = {
  var q = service
  var v = keeper
  var builtin = false
  var retry = HomeWork { }
  let records = if let supplied = setup then supplied else {
    builtin = true
    let tx, rx = channel arr byte 1
    try send tx (copy "\0")
    if let input = opened then retry.worker = Some (go retryunlock input tx)
    rx
  }
  var ready = false
  var unlocked = false
  for record in records {
    if record.len == 0 then continue
    var enrolling = Enrollment { }
    if let named = profile record enrolling then {
      if !ready then active = named else if !sameendpoint named then {
        print "Garden AP profile refused: restart to change endpoint or TLS trust anchor\n"
        continue
      }
    } else {
      print "Garden AP profile refused\n"
      continue
    }
    let work = go provision std.quic.Service { clone q.out } (std.vault.share v) enrolling ready
    var done = Provision { status = std.vault.Closed }
    if let ended = await work then done = ended
    let open = done.status == std.vault.Ok || done.status == std.vault.Absent
    if ready && done.changed then {
      let _ = send wake (copy "\0")
      if home then { let _ = send notify (copy "") }
    }
    if !open then print "Garden AP profile locked\n" else if !unlocked then {
      unlocked = true
      print "Garden AP profile unlocked\n"
    }
    if !ready && (open || home) then {
      ready = send out (Some active)
      serving = ready
      if ready && home then { let _ = send notify (copy "") }
    }
    if builtin && open then break
  }
  if !ready then { let _ = send out None }
}

-- Capacity is per Garden profile space. Different APs, or an AP with a
-- new trust anchor, never inherit another provider's advertised base.
type ReadBase = rec provider std.fs.Digest, url buffer 1024 byte

persist readbases buffer 8 ReadBase

-- Issue an order while taking the endpoint snapshot, before starting a
-- coroutine. Only a successfully verified reply supersedes an earlier one.
global discoverysequence int = 0

global latestdiscovery int = 0

fn discoverystart -> int = {
  discoverysequence = discoverysequence + 1
  discoverysequence
}

fn providerid p ref Profile -> std.fs.Digest = {
  var identity = buffer 288 byte
  for b in sha256 p.ca[0..p.casize] { push identity b }
  push identity (byte (p.blobport >> 8))
  push identity (byte (p.blobport & 255))
  for b in p.name[0..p.namesize] { push identity b }
  sha256 identity
}

fn cachedbase p ref Profile -> buffer 1024 byte = {
  let identity = providerid p
  for entry in readbases { if std.ap.equal entry.provider identity then return entry.url }
  buffer 1024 byte
}

fn rememberbase p ref Profile, order int, url str -> bool = {
  if order <= latestdiscovery then return false
  if let _ = std.http3.base url then { } else return false
  latestdiscovery = order
  var entry = ReadBase { provider = providerid p }
  for b in url { push entry.url b }
  for i in 0..readbases.len {
    if std.ap.equal readbases[i].provider entry.provider then {
      if !std.ap.equal readbases[i].url entry.url then {
        readbases[i] = entry
        commit readbases
      }
      return true
    }
  }
  if readbases.len == 8 then {
    for i in 1..8 { readbases[i - 1] = readbases[i] }
    readbases[7] = entry
  } else push readbases entry
  commit readbases
  true
}

fn discoverbase q ref std.quic.Service, p ref Profile, order int -> bool = {
  if p.blobport == 0 then return false
  let _, connected = std.quic.connect q p.ip p.blobport p.name[0..p.namesize] "garden-info/1" p.ca[0..p.casize]
  if let c = connected then {
    var conn = c
    let _, opened = std.quic.firststream conn
    if let stream = opened then {
      var s = stream
      if !std.ap.writeframe s 1 "" then return false
      var reader = std.ap.Reader { deadline = monotime () + 10sec }
      let n, op = std.ap.prefix reader s
      if op != 2 || n < 2 || n > 1025 then return false
      var bytes = arr 1024 byte
      if !std.ap.take reader s bytes[0..n - 1] then return false
      return rememberbase p order bytes[0..n - 1]
    }
  }
  false
}

-- Profile updates and source reconnects wake one worker. The buffered
-- notice covers the latest profile even when the previous lookup is pending.
type Discovery = rec notice opt wchan bool, order int

global discovery Discovery

fn requestdiscovery d ref Discovery = {
  if active.blobport == 0 then return
  d.order = discoverystart ()
  if let signal = d.notice then {
    let _ = select {
      send signal true => true
      default => false
    }
    d.notice = Some signal
  }
}

fn refreshprofile service std.quic.Service, input rchan bool -> int = {
  var q = service
  for _ in input {
    var p = active
    let _ = discoverbase q p discovery.order
  }
  0
}

-- A failed open refreshes the origin. Only an unpinned request retries
-- at the new base. A pinned payload leaves it for the next whole fetch.
fn readobject q ref std.quic.Service, p ref Profile, open ref fs.transfer.Open -> bool = {
  if open.size < 0 || p.blobport == 0 then return false
  let cached = cachedbase p
  if open.base.len > 0 && !std.ap.equal open.base cached then return false
  var url = cached
  for attempt in 0..2 {
    if attempt == 1 then {
      url = cachedbase p
      if std.ap.equal cached url then {
        let _ = discoverbase q p (discoverystart ())
        url = cachedbase p
      }
      if open.base.len > 0 || std.ap.equal cached url then break
    }
    if url.len > 0 && readbase q p open url then return true
  }
  false
}

fn readbase q ref std.quic.Service, p ref Profile, open ref fs.transfer.Open, url buffer 1024 byte -> bool = {
  if let origin = std.http3.base url then {
    var o = origin
    var ip = arr 4 byte
    if std.quic.x509.matches p.name[0..p.namesize] o.host then ip = p.ip
    let ca = if p.readcasize > 0 then p.ca[p.casize..p.casize + p.readcasize] else p.ca[0..p.casize]
    let _, connection = std.quic.connect q ip o.port o.host "h3" ca
    if let c = connection then {
      var conn = c
      if let control = std.http3.control conn then {
        let _, stream = std.quic.firststream conn
        if let selected = stream then {
          var s = selected
          if std.http3.get s o open.digest then {
            let peer = go std.http3.peer.run conn
            let served = sendbody open s url
            drop peer
            drop control
            return served
          }
        }
      }
    }
  }
  false
}

-- One channel message fits the cross-cell inline limit. A dropped reader
-- terminates the request and releases its QUIC connection on scope exit.
-- Check the response before handing this origin to the filesystem. A
-- retired HTTP endpoint may still serve a non-success status.
fn sendbody open ref fs.transfer.Open, s ref std.quic.Stream, url buffer 1024 byte -> bool = {
  var body = std.http3.Body { reader = std.ap.Reader { deadline = monotime () + fs.transfer.TIMEOUT, idle = fs.transfer.TIMEOUT }, expected = open.size }
  var bytes = arr 3844 byte
  let out, input = channel arr byte
  var pending = fs.transfer.Offer { body = Some input }
  loop {
    let n = std.http3.read body s bytes[4..bytes.len]
    if let reader = pending.body then {
      if n < 0 && n != -2 then return false
      if !send open.reply fs.transfer.Offer { base = url, body = Some reader } then break
    }
    if !send out (fs.transfer.chunk n bytes) || n <= 0 then break
  }
  true
}

-- Bind the upload proof and stream handoff to the same active account.
fn blobstream q ref std.quic.Service, v ref std.vault.Link, p ref Profile, open ref fs.transfer.Open -> bool = {
  use std.ap
  if !open.upload then return readobject q p open
  if !ap.equal open.account (arr 16 byte) && !ap.equal open.account p.account then return false
  let version = epoch
  if p.blobport == 0 || !p.enrolled || !serving || store.changing != 0 then return false
  let name = p.name[0..p.namesize]
  let _, connected = std.quic.connect q p.ip p.blobport name "garden-blob/2" p.ca[0..p.casize]
  if let c = connected then {
    var conn = c
    let _, ready = std.quic.firststream conn
    if let s = ready then {
      var stream = s
      var r = ap.Reader { deadline = monotime () + fs.transfer.TIMEOUT }
      if !writecurrent stream (ap.identify p.account) version r.deadline then return false
      var nonce = arr 32 byte
      if !ap.challenge r stream nonce || epoch != version then return false
      var proof = ap.AccountProof { }
      let signed = std.vault.accountproof v p.slot name p.account ap.BlobLogin nonce proof
      if !signed || !ap.equal proof.account (arr 16 byte) && !ap.equal proof.account p.account || epoch != version then return false
      if !writecurrent stream proof.frame version r.deadline then return false
      var state = ap.Session { }
      if ap.welcome r stream state != ap.Admitted || epoch != version then return false
      uploadconnection = Some conn
      if send open.reply fs.transfer.Offer { tx = Some (clone stream.out), rx = Some (clone stream.inbox) } then {
        let _ = recv open.done
      }
      uploadconnection = None
      return true
    }
  }
  false
}

fn blobstreams q std.quic.Service, keeper std.vault.Link, requests rchan fs.transfer.Open -> int = {
  var v = keeper
  for request in requests {
    var open = request
    var p = active
    var service = std.quic.Service { clone q.out }
    if p.namesize == 0 || !blobstream service v p open then {
      let _ = send open.reply fs.transfer.Offer { status = fs.blobs.Unavailable }
    }
  }
  0
}

fn main = {
  let _, input = endpoint Boot
  var boot = try recv input
  var compartment = try recv input
  run boot compartment input
}

-- The first message's byte channels connect the source owner. In the
-- second they optionally carry AP-to-KVR control and owner-to-AP selection.
-- AP-only roots leave those two slots empty.
-- Init gives this cell the only service writer. Reserve the store clock
-- before any of the account, source or blob workers get their clones.
-- Reserve the long-lived store worker before short-lived handshakes can
-- split the cell's available stacks. It starts after the profile is ready.
fn run boot ref Boot, compartment ref Boot, channelin rchan Boot = {
  use std.quic std.vault
  let service = boot.service
  let tx = boot.out
  let rx = boot.inbox
  let setup = boot.profile
  var q = quic.Service { try service }
  let tovault = compartment.tovault
  let fromvault = compartment.vault
  var v = vault.link (try tovault) (try fromvault)
  let clock = if let control = compartment.out then {
    compartment.out = Some control
    quic.retryclock q
  } else None
  var blobwork = HomeWork { }
  if let requests = boot.blobs then {
    blobwork.worker = Some (go blobstreams quic.Service { clone q.out } (vault.share v) requests)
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
    h.worker = Some (go homes channelin records quic.Service { clone q.out } (vault.share v) commands out (clone queue))
  }
  let start, started = channel bool 1
  var storework = HomeWork { }
  if let control = compartment.out then if let selections = compartment.inbox then {
    if let timer = clock then storework.worker = Some (go store.serve quic.Service { clone q.out } timer (vault.share v) selections control started) else print "Garden AP store retry clock unavailable.\n"
  }
  let signal, notices = channel bool 1
  discovery.notice = Some signal
  let _ = go refreshprofile quic.Service { clone q.out } notices
  let _ = go unlock setup compartment.profile quic.Service { clone q.out } (vault.share v) offer (clone queue) notifyhome recover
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
  let _ = send start true
  requestdiscovery discovery
  var failures = 0
  while true {
    while t.mode == 0 || failures >= 3 || source.epoch != epoch || store.changing != 0 || !active.enrolled {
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
    session t active q v source (!recover) joined retrycold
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

type HomeBinding = rec input rchan arr byte, output wchan arr byte, refresh bool

-- This worker keeps its stack reservation across Home restarts. Each binding
-- gets a new proof inbox after the previous candidate and slot are released.
fn homeaccount q std.quic.Service, keeper std.vault.Link, first HomeBinding, wake wchan arr byte, changes rchan HomeBinding, bound wchan bool -> int = {
  var v = keeper
  var home = first
  loop {
    let next = account.serve std.quic.Service { clone q.out } (std.vault.share v) (clone home.input) (clone home.output) (clone wake) (clone changes)
    if let binding = next then {
      home = binding
      var changed = false
      if home.refresh then { let _ = account.reload v true changed }
      if !send bound changed then return 0
    } else return 0
  }
  0
}

fn status -> arr byte = {
  if account.uncertain then return std.account.packet std.account.UNCONFIRMED 0 ""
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

-- Home may close between depositing a key and sending BEGIN. After the
-- worker has released the old candidate, reload the vault before sending
-- the replacement Home its first account status.
fn homes bindings rchan Boot, updates rchan arr byte, q std.quic.Service, keeper std.vault.Link, input rchan arr byte, output wchan arr byte, wake wchan arr byte -> int = {
  var dest = output
  var ready = false
  let replace, changes = channel HomeBinding
  let bound, readybinding = channel bool
  let _ = go homeaccount q keeper HomeBinding { input, clone dest, false } (clone wake) changes bound
  loop {
    select {
      recv bindings grant => {
        var next = grant
        if let tx = next.tohome then if let rx = next.home then {
          dest = tx
          if !send replace HomeBinding { rx, clone dest, ready } then return 0
          if let changed = recv readybinding then {
            if changed then { let _ = send wake (copy "\0") }
          } else return 0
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
