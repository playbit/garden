-- The Garden access point client. It authenticates with a Playbit account
-- and relays encrypted source transfers between peers over a QUIC stream.
-- The source cell owns the graph and the QUIC cell owns the connection.
-- The vault owns the account key: this cell asks it for proofs.

-- Init grants up to seven handles first, then the two vault handles and
-- optionally the two selected-store handles, a vault-open notification and
-- Home's requests for the hosting service.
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
  vault opt rchan arr byte,
  hosting opt rchan std.service.Open

type Profile = rec
  ip arr 4 byte,
  port u16,
  uploadidport u16,
  readbase buffer 1024 byte,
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

-- Zero in a PUT request selects the current account. Every granted stream
-- has a positive epoch that a range export can require on its next PUT.
global epoch int = 1

-- Sharing and retained uploads wait for the profile. Before then, enrollment
-- can replace the account read from the vault without advancing the epoch.
global serving bool = false

fn accountchanged live bool = {
  link.incompatible = false
  active.generation = active.generation + 1
  if live then {
    epoch = epoch + 1
    instances.reset ()
    link.keep active.slot active.account
  }
  store.identitychanged ()
}

-- The bootstrap endpoint and its public TLS root ship with the AP client.
-- Init grants the DER bytes from the image's public blob catalog.
-- Amazon Root CA 4 (P-384) anchors the AP and the blob.garden read origin.
const AMAZON_ROOT_CA_4 str = blob "2ETuiwvua3swKgv5od7jTL1q4nsZQdNhk7CgfwhY9vZ5"

fn publicprofile -> Profile = {
  let name = "ap.playbit.garden"
  var p = Profile { port = 443, uploadidport = 4434, namesize = name.len, casize = AMAZON_ROOT_CA_4.len }
  for b in "https://blob.garden" { push p.readbase b }
  std.blit p.name[0..name.len] name
  std.blit p.ca[0..p.casize] AMAZON_ROOT_CA_4
  p
}

-- A headless enrollment: the key slot the host deposited the account key
-- under, the account it expects and the sign-in email.
type Enrollment = rec slot byte, account arr 16 byte, email buffer 254 byte

-- Byte offsets in a provision record. The optional enrollment lies between
-- prefix and suffix. The gateway pins the bytes on either side, including
-- both trust roots, without needing the AP client's built-in public CA.
type ProfileParts = rec
  prefix int,
  suffix int,
  readcaend int,
  baseend int

fn wireport record str, offset int -> u16 = u16 record[offset] << 8 | u16 record[offset + 1]

fn profileparts record str -> opt ProfileParts = {
  if record.len == 0 then return None
  var parts = ProfileParts { prefix = 1, suffix = record.len }
  if record[0] != 0 then {
    if record[0] != 6 || record.len < 16 || record.len > 3978 then return None
    let n = int record[7]
    let ca = int (wireport record 8)
    let end = 10 + n + ca
    if ca == 0 || end > record.len - 6 || wireport record 5 == 0 || wireport record (record.len - 2) == 0 then return None
    if !std.quic.x509.dnsname record[10..10 + n] then return None
    let baseend = record.len - 4
    let baselen = int (wireport record baseend)
    if baselen > 1024 || baselen > baseend - end - 2 then return None
    let basepos = baseend - baselen
    if baselen > 0 then {
      if let _ = std.http3.base record[basepos..baseend] then { } else return None
    }
    let readcaend = basepos - 2
    let readca = int (wireport record readcaend)
    if readca > readcaend - end || readca != 0 && baselen == 0 then return None
    parts = ProfileParts { prefix = end, suffix = readcaend - readca, readcaend = readcaend, baseend = baseend }
  }
  let tail = parts.suffix - parts.prefix
  if tail == 0 then return Some parts
  if tail < 18 || tail > 271 || record[parts.prefix] != 1 && record[parts.prefix] != 2 then return None
  var addressed = false
  for b in record[parts.prefix + 17..parts.suffix] {
    if b <= 32 || b == 127 then return None
    if b == 64 then addressed = true
  }
  if addressed then Some parts else None
}

-- Resolve the verified wire profile into the AP endpoint and the optional
-- account enrollment. Only this client resolves the built-in public CA.
fn profile record str, enrolling ref Enrollment -> opt Profile = {
  var parts = ProfileParts { }
  if let parsed = profileparts record then parts = parsed else return None
  enrolling = Enrollment { }
  if parts.prefix != parts.suffix then {
    enrolling.slot = record[parts.prefix]
    std.blit enrolling.account record[parts.prefix + 1..parts.prefix + 17]
    for b in record[parts.prefix + 17..parts.suffix] { push enrolling.email b }
  }
  if record[0] == 0 then return Some (publicprofile ())
  var p = Profile { port = wireport record 5, uploadidport = wireport record (record.len - 2), namesize = int record[7] }
  std.blit p.ip record[1..5]
  std.blit p.name[0..p.namesize] record[10..10 + p.namesize]
  p.casize = parts.prefix - 10 - p.namesize
  std.blit p.ca[0..p.casize] record[10 + p.namesize..parts.prefix]
  p.readcasize = parts.readcaend - parts.suffix
  std.blit p.ca[p.casize..p.casize + p.readcasize] record[parts.suffix..parts.readcaend]
  for b in record[parts.readcaend + 2..parts.baseend] { push p.readbase b }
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
  wake opt rchan arr byte,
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
  request arr 8 byte,
  wantby MonoTime

-- Source records and local changes have independent lifetimes. An empty
-- fragment carries no command. Only EOF ends the subscription.
fn incoming source ref Source, wait bool -> arr byte = {
  let chunk = if wait then select {
    recv source.wake event => if event then event else {
      source.wake = None
      return copy ""
    }
    recv source.inbox data => data
  } else select {
    recv source.wake event => if event then event else {
      source.wake = None
      return copy ""
    }
    recv source.inbox data => data
    default => return copy ""
  }
  if let data = chunk then return fragment source data
  source.closed = true
  copy ""
}

fn fragment source ref Source, chunk str -> arr byte = {
  if chunk.len == 0 then return copy ""
  if chunk.len == 1 && chunk[0] == 0 then return copy "\0"
  if chunk[0] == 255 then {
    if source.need == 0 || chunk.len != source.need - source.used + 1 then panic "source fragment"
    std.blit source.pending[source.used..source.need] chunk[1..chunk.len]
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
  std.blit source.pending[0..source.used] chunk[2..chunk.len]
  copy ""
}

-- Source synchronously commits each PACK. A large closure can fill the
-- inter-cell pending queue while the next verified frame is already here.
-- Check the deadline before each attempt, including after a wake.
fn sendpart source ref Source, bytes str, deadline MonoTime -> bool = {
  select {
    until deadline => false
    send source.out (copy bytes) ok => ok
  }
}

fn notify source ref Source, op byte, data str -> bool = {
  if data.len > 4096 then return false
  var bytes = arr 4099 byte
  let n = 1 + data.len
  bytes[0] = byte (n / 256)
  bytes[1] = byte (n % 256)
  bytes[2] = op
  std.blit bytes[3..3 + data.len] data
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
  std.blit t.root data[1..33]
  std.blit t.attempt data[33..41]
  true
}

-- A full recipient queue refuses a directed Send after consuming it. Keep
-- one source record until Accepted so a retry stays ahead of later records.
type PendingRecord = rec
  peer arr 16 byte,
  seq u64,
  deadline MonoTime,
  data buffer 4096 byte

-- An older peer can reject the inventory and stay on this topic without
-- sending WANT. Start its response budget only on the last OFFER batch.
fn outbound t ref Transfer, state ref std.ap.Session, s ref std.quic.Stream, version int, data str, pending ref PendingRecord -> bool = {
  let zero = arr 16 byte
  if data.len == 33 && data[0] == DROP then return true
  if data.len < 11 || data[0] != RECORD || data[1] != 2 then return false
  if std.ap.equal t.peer zero then return true
  let id = data[3..11]
  let op = data[2]
  if t.mode == FETCH && op == GET then {
    if data.len != 43 || !std.ap.equal t.root data[11..43] then return true
    std.blit t.request id
  } else if !std.ap.equal id t.request then return true
  if !transmit state s version t.peer data[1..data.len] then return false
  pending = PendingRecord { peer = t.peer, seq = state.seq, deadline = monotime () + 5sec }
  for b in data[1..data.len] { push pending.data b }
  if t.mode == PUBLISH && op == OFFER && data.len >= 19 then {
    let total = int (load u32 data 11)
    let first = int (load u32 data 15)
    if first + (data.len - 19) / 36 == total then t.wantby = monotime () + 30sec
  }
  if t.mode == PUBLISH && (op == END || op == REFUSED) then {
    t.peer = zero
    t.request = arr 8 byte
    t.wantby = 0
  }
  true
}

-- The discovery query and offer name the source-pack version.
-- Every source-pack frame, including GET, is directed.
-- Check before admission, including the first GET after an idle stream.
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
  if t.wantby != 0 && monotime () >= t.wantby then {
    t.peer = empty
    t.request = arr 8 byte
    t.wantby = 0
  }
  if t.mode == PUBLISH && op == GET then {
    let zeroid = arr 8 byte
    if event.data.len != 42 || ap.equal event.data[2..10] zeroid || !ap.equal event.data[10..42] t.root then return true
    if !ap.equal t.peer empty && (!ap.equal t.peer event.sender || !ap.equal t.request event.data[2..10]) then {
      var refused = arr 10 byte
      std.blit refused event.data[0..10]
      refused[1] = REFUSED
      return transmit state s version event.sender refused
    }
    t.peer = event.sender
    std.blit t.request event.data[2..10]
  }
  if !ap.equal event.sender t.peer || !ap.equal event.data[2..10] t.request then return true
  if t.mode == PUBLISH && op != GET && op != WANT then return true
  if t.mode == PUBLISH then t.wantby = 0
  if t.mode == FETCH && op != OFFER && op != ASSETS && op != PACK && op != END && op != REFUSED then return true
  notify source RECORD event.data
}

fn network t ref Transfer, state ref std.ap.Session, s ref std.quic.Stream, version int, pending ref PendingRecord, r ref std.ap.Reader, frame view byte -> bool = {
  use std.ap
  let op = frame[0]
  let empty = arr 16 byte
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
} == std.quic.Ok

fn transmit state ref std.ap.Session, s ref std.quic.Stream, version int, dest str, data str -> bool = std.ap.sendstream state dest data.len { bytes =>
  writecurrent s bytes version (monotime () + 10sec)
} { pos chunk =>
  std.blit chunk data[pos..pos + chunk.len]
  true
}

fn openrelay p ref Profile, q ref std.quic.Service -> opt std.quic.Connection, opt std.quic.Stream = {
  use std.ap std.quic
  let name = p.name[0..p.namesize]
  let version = epoch
  let ca = p.ca[0..p.casize]
  var prefix = buffer 41 byte
  if !ap.equal p.token (arr 32 byte) then {
    for b in ap.header ap.RESUME 36 { push prefix b }
    for b in ap.offered () { push prefix b }
    for b in p.token { push prefix b }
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
fn session t ref Transfer, source ref Source, admitted ref bool, joined ref bool = {
  use std.ap
  let version = epoch
  var state = ap.Session { root = t.root, room = ap.topic t.root, account = active.account }
  if let opened = link.openstream () then {
    var s = opened
    var r = ap.Reader { deadline = monotime () + 10sec }
    admitted = true
    if version != epoch then return
    if !ap.writeframe s ap.JOIN state.room || !ap.snapshot r s state || version != epoch then return
    conversation t s r state source version joined
  }
}

fn conversation t ref Transfer, s ref std.quic.Stream, r ref std.ap.Reader, state ref std.ap.Session, source ref Source, version int, joined ref bool = {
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
      let status, size = std.quic.readinto s (local.len == 0) r.pending
      if status == std.quic.Ok then {
        r.begin = 0
        r.end = size
      } else if status != std.quic.Again then return
    }
    if r.begin != r.end && epoch == version then {
      r.deadline = monotime () + 10sec
      let n, op = std.ap.prefix r s
      if n == 0 || epoch != version then return
      if op == std.ap.MESSAGE then {
        var body = arr 4096 byte
        let message = std.ap.readmessage state r s n "" { pos bytes =>
          if epoch != version || pending.seq != 0 && monotime () >= pending.deadline then return false
          if n <= 89 + 4096 then std.blit body[pos..pos + bytes.len] bytes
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
        var frame = std.ap.control r s n op
        if epoch != version || frame.len == 0 || !network t state s version pending r frame then return
      }
    }
  }
}

-- A headless enrollment takes the path a sign-in from Home takes. The
-- proof must name the account the host expects, and the host's word is
-- the confirmation. Confirmation admits operations
-- on the connection that proved this identity.
fn enroll v ref std.vault.Link, e ref Enrollment, live bool -> bool = {
  var candidate = account.attempt v active e.slot e.email 0
  if candidate.status != std.account.OFFER || !std.ap.equal candidate.profile.account e.account then return false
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

fn provision keeper std.vault.Link, enrolling Enrollment, live bool -> Provision = {
  var v = keeper
  var e = enrolling
  var done = Provision { }
  let before = epoch
  let mine = account.claim e.slot
  if !active.enrolled then done.status = account.reload v live done.changed
  if e.slot != 0 && (done.status == std.vault.Ok || done.status == std.vault.Absent || done.status == std.vault.Damaged) then {
    if mine && e.slot != active.slot && enroll v e live then {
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
  use std.ap
  let a = ref active
  if a.port != b.port || a.uploadidport != b.uploadidport || !ap.equal a.readbase b.readbase || a.casize != b.casize || a.readcasize != b.readcasize then return false
  if !ap.equal a.ip b.ip || !ap.equal a.name[0..a.namesize] b.name[0..b.namesize] then return false
  ap.equal a.ca[0..a.casize + a.readcasize] b.ca[0..b.casize + b.readcasize]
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
-- The word that the profile is ready goes to Home's side from here and not
-- from main. Main sends to no coroutine of this cell and awaits none: it
-- only receives. So none that waits on main to read its inbox, as a Home's
-- worker does with its wake, can close a ring of waits through it.
fn unlock setup opt rchan arr byte, opened opt rchan arr byte, keeper std.vault.Link, out wchan opt Profile, wake wchan arr byte, home bool = {
  var v = keeper
  var builtin = false
  var retry = HomeWork { }
  let records = if let supplied = setup then supplied else {
    builtin = true
    let tx, rx = channel arr byte 1
    try send tx (copy "\0")
    if let input = opened then retry.worker = Some (spawn coro retryunlock input tx)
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
    let work = spawn coro provision (std.vault.share v) enrolling ready
    var done = Provision { status = std.vault.Closed }
    if let ended = await work then done = ended
    let open = done.status == std.vault.Ok || done.status == std.vault.Absent
    if ready && done.changed then {
      let _ = send wake (copy "\0")
      link.notifyhome link.queue
    }
    if !open then print "Garden AP profile locked\n" else if !unlocked then {
      unlocked = true
      print "Garden AP profile unlocked\n"
    }
    let first = !ready
    if first && (open || home) then {
      ready = send out (Some active)
      serving = ready
      if ready then { link.notifyhome link.queue }
    }
    if builtin && open then break
  }
  if !ready then { let _ = send out None }
}

-- The original upload authority identifies stored jobs even after its AP moves.
fn providerid p ref Profile -> std.fs.Digest = {
  var identity = buffer 288 byte
  for b in sha256 p.ca[0..p.casize] { push identity b }
  push identity (byte (p.uploadidport >> 8))
  push identity (byte (p.uploadidport & 255))
  for b in p.name[0..p.namesize] { push identity b }
  sha256 identity
}

-- Public GETs are serialized by the filesystem. Keep one connection
-- for this boot's read origin and trust anchor (see sameendpoint).
type ReadSession = rec owner std.http3.peer.Completion, worker task bool

type Reads = rec session opt ReadSession

-- A stale connection can fail between GETs. Retry once on a fresh
-- connection only before offering a body to the filesystem.
fn readobject q ref std.quic.Service, p ref Profile, open ref fs.transfer.Open, reads ref Reads -> bool = {
  use std.http3 std.quic
  let url = p.readbase
  if open.size < 0 || url.len == 0 || open.base.len != 0 && !std.ap.equal open.base url then return false
  var origin = if let value = http3.base url then value else return false
  if let cached = reads.session then {
    var session = cached
    if let opened = http3.peer.next session.owner then {
      var s = opened
      if http3.get s origin open.digest && sendbody open s url session reads then return true
    }
  }
  var ip = arr 4 byte
  if quic.x509.matches p.name[0..p.namesize] origin.host then ip = p.ip
  let ca = if p.readcasize > 0 then p.ca[p.casize..p.casize + p.readcasize] else p.ca[0..p.casize]
  let _, connection = quic.connect q ip origin.port origin.host "h3" ca
  var conn = if let value = connection then value else return false
  let control = if let value = http3.control conn then value else return false
  let _, stream = quic.firststream conn
  var s = if let value = stream then value else return false
  if !http3.get s origin open.digest then return false
  let owner, worker = http3.peer.start conn control
  sendbody open s url ReadSession { owner, worker } reads
}

-- One channel message fits the cross-cell inline limit. A dropped reader
-- terminates the request and releases its QUIC connection on scope exit.
-- Check the response before handing this origin to the filesystem. A
-- retired HTTP endpoint may still serve a non-success status.
-- A non-success HTTP status is a response, not a stale connection.
fn sendbody open ref fs.transfer.Open, s ref std.quic.Stream, url buffer 1024 byte, current ReadSession, reads ref Reads -> bool = {
  use fs.transfer std.http3.peer
  var body = std.http3.Body { reader = std.ap.Reader { deadline = monotime () + transfer.TIMEOUT, idle = transfer.TIMEOUT }, expected = open.size }
  var bytes = arr 3844 byte
  let out, input = channel arr byte
  var pending = transfer.Offer { body = Some input }
  var terminal = -1
  var offered = false
  var served = true
  loop {
    let n = std.http3.read body s bytes[4..bytes.len]
    if let reader = pending.body then {
      if n == -3 then {
        let _ = send open.reply transfer.Offer { status = fs.blobs.Unavailable }
        break
      }
      if n == -1 then {
        served = false
        break
      }
      if !send open.reply transfer.Offer { base = url, body = Some reader } then break
      offered = true
    }
    if n <= 0 then {
      terminal = n
      break
    }
    if !send out (transfer.chunk n bytes) then break
  }
  var session = current
  if terminal == 0 && peer.check session.owner then {
    reads.session = Some session
  } else {
    peer.finish session.owner (if body.wireerror == 0 then u64 0x100 else body.wireerror)
    let healthy = if let result = await session.worker then result else false
    if terminal == 0 && !healthy then terminal = -1
  }
  if offered then { let _ = send out (transfer.chunk terminal bytes) }
  served
}

-- Commit the operation before granting the writer. Its next 96 bytes
-- can only supply the Blob ID and descriptor of a PUT. The temporary
-- write buffers are released before the filesystem receives the stream.
fn openput version int -> opt std.quic.Stream = {
  if let opened = link.openstream () then {
    var stream = opened
    if writecurrent stream (std.ap.header fs.transfer.PUT 96) version (monotime () + 10sec) && epoch == version then return Some stream
  }
  None
}

-- The filesystem holds only this stream. Account changes close the parent
-- in the AP cell, including while the remote filesystem worker owns it.
fn uploadstream p ref Profile, open ref fs.transfer.Open -> bool = {
  let version = epoch
  if !p.enrolled || !serving || store.changing != 0 then return false
  if open.epoch != 0 && open.epoch != version then return false
  if !std.ap.equal open.account (arr 16 byte) && !std.ap.equal open.account p.account then return false
  let opening = spawn coro openput version
  if let result = await opening then if let opened = result then {
    if epoch != version then return false
    var stream = opened
    if send open.reply fs.transfer.Offer { tx = Some (clone stream.out), rx = Some (clone stream.inbox), epoch = version } then {
      let _ = recv open.done
    }
    return true
  }
  false
}

-- HTTP/3 decoding owns its data stacks only while there is a read.
-- The filesystem serializes transfer requests on this endpoint.
fn fetchobject service std.quic.Service, profile Profile, request fs.transfer.Open, previous Reads -> Reads = {
  var reads = previous
  var q = service
  var p = profile
  var open = request
  if !readobject q p open reads then {
    let _ = send open.reply fs.transfer.Offer { status = fs.blobs.Unavailable }
  }
  reads
}

fn blobstreams q std.quic.Service, requests rchan fs.transfer.Open -> int = {
  var reads = Reads { }
  for request in requests {
    var open = request
    if open.upload then {
      var p = active
      if !uploadstream p open then {
        let _ = send open.reply fs.transfer.Offer { status = fs.blobs.Unavailable }
      }
    } else {
      var prior = Reads { }
      if let session = reads.session then prior.session = Some session
      let read = spawn coro fetchobject std.quic.Service { clone q.out } active open prior
      if let retained = await read then reads = retained else return 0
    }
  }
  0
}

fn main input rchan Boot = {
  var boot = try recv input
  var compartment = try recv input
  run boot compartment input
}

-- The first message's byte channels connect the source owner. In the
-- second they optionally carry AP-to-KVR control and owner-to-AP selection.
-- AP-only roots leave those two slots empty.
-- Init gives this cell the only service writer. Reserve the store clock
-- before any of the account, source or blob workers get their clones.
-- JOIN is stream-local. A dead path can still accept local OPENs
-- until QUIC's 30-second idle timeout; give it one full idle interval
-- before treating repeated unanswered 10-second JOINs as terminal.
fn run boot ref Boot, compartment ref Boot, channelin rchan Boot = {
  use std.vault std.quic
  let service = boot.service
  let tx = boot.out
  let rx = boot.inbox
  let setup = if let provided = boot.profile then Some provided else {
    active = publicprofile ()
    None
  }
  var q = quic.Service { try service }
  let tovault = compartment.tovault
  let fromvault = compartment.vault
  var v = vault.link (try tovault) (try fromvault)
  let clock = if let control = compartment.out then {
    compartment.out = Some control
    quic.retryclock q
  } else None
  assert randombytes instances.nonce
  let _ = link.start q v
  var blobwork = HomeWork { }
  if let requests = boot.blobs then {
    blobwork.worker = Some (spawn coro blobstreams quic.Service { clone q.out } requests)
  }
  let queue, inbox = channel arr byte
  var source = Source { out = try tx, inbox = try rx, wake = Some inbox, epoch = epoch }
  let offer, result = channel opt Profile
  var h = HomeWork { }
  var recover = false
  if let out = boot.tohome then if let commands = boot.home then {
    recover = true
    let notifyhome, records = channel bool 1
    link.queue.home = Some notifyhome
    h.worker = Some (spawn coro homes channelin records (vault.share v) commands out (clone queue))
  }
  let _ = spawn coro unlock setup compartment.profile (vault.share v) offer queue recover
  var t = Transfer { }
  var ready = false
  while !ready {
    select {
      recv result value => { if let _ = try value then { ready = true } else return }
      recv source.inbox chunk => if let data = chunk then {
        let command = fragment source data
        let _ = choose t source command
      } else return
    }
  }
  let _ = spawn coro instances.serve (vault.share v)
  var storework = HomeWork { }
  if let control = compartment.out then if let selections = compartment.inbox then {
    if let timer = clock then storework.worker = Some (spawn coro store.serve timer (vault.share v) selections control) else print "Garden AP store retry clock unavailable.\n"
  }
  var hostwork = HomeWork { }
  if let requests = compartment.hosting then hostwork.worker = Some (spawn coro ap.service.serve "playbit.host/1" requests)
  var failures = 0
  var missedjoins = 0
  while true {
    while t.mode == 0 || failures >= 3 || source.epoch != epoch || store.changing != 0 || !active.enrolled {
      let command = incoming source true
      if source.closed then return
      if choose t source command then {
        failures = 0
        missedjoins = 0
      }
      if !active.enrolled && t.mode != 0 then {
        let _ = notify source FAILED t.attempt
        t = Transfer { }
      }
    }
    let version = epoch
    var admitted = false
    var joined = false
    let connection = link.generation
    session t source admitted joined
    if source.closed then return
    if epoch != version || joined then {
      failures = 0
      missedjoins = 0
    } else if link.incompatible then {
      failures = 3
    } else if admitted then {
      failures = 0
      if connection == link.generation then missedjoins = missedjoins + 1 else missedjoins = 0
      if missedjoins >= 4 && connection == link.generation then failures = 3
    } else {
      missedjoins = 0
      if connection == link.generation || link.refused == version then failures = failures + 1
    }
    if failures == 3 then {
      if !link.incompatible then print "Garden AP sign-in unavailable. Publish or Add to retry.\n"
      if t.mode != 0 && !notify source FAILED t.attempt then return
    }
    t.peer = arr 16 byte
    t.request = arr 8 byte
    t.wantby = 0
    if !notify source GAP "" then return
    let pending = incoming source false
    if source.closed then return
    if pending.len > 0 && choose t source pending then {
      failures = 0
      missedjoins = 0
    }
  }
}

type HomeBinding = rec input rchan arr byte, output wchan arr byte, refresh bool

-- This worker keeps its stack reservation across Home restarts. Each binding
-- gets a new proof inbox after the previous candidate and slot are released.
fn homeaccount keeper std.vault.Link, first HomeBinding, wake wchan arr byte, changes rchan HomeBinding, bound wchan bool -> int = {
  var v = keeper
  var home = first
  loop {
    let next = account.serve (std.vault.share v) (clone home.input) (clone home.output) (clone wake) (clone changes)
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
  std.account.packet (if link.incompatible then std.account.INCOMPATIBLE else std.account.STATUS) 0 label
}

-- Home may close between depositing a key and sending BEGIN. After the
-- worker has released the old candidate, reload the vault before sending
-- the replacement Home its first account status.
fn homes bindings rchan Boot, updates rchan bool, keeper std.vault.Link, input rchan arr byte, output wchan arr byte, wake wchan arr byte -> int = {
  var dest = output
  var ready = false
  let replace, changes = channel HomeBinding
  let bound, readybinding = channel bool
  let _ = spawn coro homeaccount keeper HomeBinding { input, clone dest, false } (clone wake) changes bound
  loop {
    select {
      recv bindings grant => if let binding = grant then {
        var next = binding
        if let tx = next.tohome then if let rx = next.home then {
          dest = tx
          if !send replace HomeBinding { rx, clone dest, ready } then return 0
          if let changed = recv readybinding then {
            if changed then { let _ = send wake (copy "\0") }
          } else return 0
          if ready then { let _ = send dest (status ()) }
        }
      } else return 0
      recv updates event => if event then {
        ready = true
        let _ = send dest (status ())
      } else return 0
    }
  }
  0
}

type HomeWork = rec worker opt task int
