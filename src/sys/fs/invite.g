-- Exclusive operator boot. The account named at boot bounds every byte read
-- from the peer. Ordinary filesystem sessions receive no invitation controls.
type Boot = rec
  mount Mount,
  instruction arr 80 byte,
  rx opt rchan arr byte,
  tx opt wchan arr byte

type Port = rec wire webread.Port, tag arr 16 byte

fn read p ref Port, out view byte -> bool = {
  var pos = 0
  while pos < out.len {
    if !webread.fill (ref p.wire) then return false
    let n = if out.len - pos < p.wire.end - p.wire.pos then out.len - pos else p.wire.end - p.wire.pos
    for i in 0..n { out[pos + i] = p.wire.bytes[p.wire.pos + i] }
    p.wire.pos = p.wire.pos + n
    pos = pos + n
  }
  true
}

-- An explicit status lets the operator finish even though init keeps the port
-- for a replacement cell. Every successful frame fits one peer message.
fn start p ref Port -> bool = {
  p.tag = arr 16 byte
  let magic = "GRDNCMD1"
  var matched = 0
  for _ in 0..history.LIMIT + 65536 {
    let b = webread.one (ref p.wire)
    if b < 0 then return false
    if b == int magic[matched] then matched = matched + 1 else matched = if b == int magic[0] then 1 else 0
    if matched == magic.len then {
      var token = arr 16 byte
      if !read p token then return false
      p.tag = token
      return true
    }
  }
  false
}

fn reply p ref Port, status byte, payload str -> bool = {
  var frame = buffer 3390 byte
  assert payload.len <= 3373
  for b in p.tag { push frame b }
  push frame status
  for b in payload { push frame b }
  send p.wire.out (copy frame[0..frame.len])
}

fn offer p ref Port, keeper ref std.vault.Link, target arr 16 byte, share bool, first int, last int -> bool = {
  use membership.journal membership.consent std.vault std.fs
  var self = journal.Subject { }
  if journal.grant keeper self 1 true != fs.Ok then return false
  if share then {
    if !reader.eligible self first last then return false
    var close = buffer byte
    if !reader.closebytes journal.current.history[0].head close then return false
  }
  let key = journal.keyname journal.current.fs self.account.id vault.OwnerKey
  var request = consent.Outstanding { }
  var packet = buffer byte
  if consent.issue keeper key target request packet != vault.Ok then return false
  let head = request.head
  if !reply p 0 packet then return false
  var receipt = arr 168 byte
  var bytes = arr membership.ENTRY byte
  if !start p || !read p receipt || !read p bytes then return false
  if let decoded = decode membership.Enrollment bytes then {
    var entry = decoded
    if entry.role != membership.Reader || entry.scope != 1 || entry.first != 0 || entry.last != 0 || entry.reserved != 0 then return false
    var pending = membership.Pending { }
    var wrapped = arr 1169 byte
    if !consent.beginchallenge journal.current request packet receipt entry pending wrapped then return false
    if !reply p 0 wrapped then return false
    var response = arr 3373 byte
    var action = arr 1 byte
    if !start p || !read p action || !read p response then return false
    if action[0] != (if share then 1 else 0) then return false
    var answer = try decode membership.Answer response
    let ready, stamp = vault.fsstamp keeper self.account.id self.writer self.recipient
    if ready != vault.Ok || !blobs.same stamp.revision self.stamp.revision || !blobs.same stamp.selection self.stamp.selection then return false
    if journal.current.forked || !blobs.same head journal.current.history[journal.current.count - 1].head then return false
    let accepted = pending.account
    if !membership.consume pending entry answer then return false
    if !share then return reply p 0 "GRDNPRF1"
    var published = arr 32 byte
    if reader.publish keeper self accepted entry first last published != fs.Ok then return false
    return reply p 0 published
  }
  false
}

fn join p ref Port, keeper ref std.vault.Link, owner arr 16 byte, expected str -> bool = {
  use membership.journal std.vault
  var packet = arr 2256 byte
  var receipt = arr 168 byte
  if !read p packet || !blobs.same expected (std.base58.encode (sha256 packet)) then return false
  if !read p receipt || membership.consent.join keeper owner packet receipt != std.fs.Ok then return false
  let ready, account = vault.fsaccount keeper
  if ready != vault.Ok || !blobs.same account.id packet[2112..2128] || !blobs.same account.verifier receipt[72..104] then return false
  let writer = journal.keyname journal.current.fs account.id vault.WriterKey
  let recipient = journal.keyname journal.current.fs account.id vault.RecipientKey
  let made = vault.fsgenerate keeper writer vault.WriterKey
  if made != vault.Ok && made != vault.Exists then return false
  let added = vault.fsgenerate keeper recipient vault.RecipientKey
  if added != vault.Ok && added != vault.Exists then return false
  var entry = membership.Enrollment { role = membership.Reader, scope = 1 }
  if membership.enrolllocal journal.current.fs keeper writer recipient entry != vault.Ok || !blobs.same account.id entry.account then return false
  if !reply p 0 (encode entry) then return false
  var wrapped = arr 1169 byte
  if !start p || !read p wrapped then return false
  var answer = membership.Answer { }
  var pinned = membership.State { pinned = journal.current.pinned, fs = journal.current.fs, owner = journal.current.owner }
  if membership.answerchallenge pinned keeper writer recipient entry wrapped answer != vault.Ok then return false
  reply p 0 (encode answer)
}

fn deliver p ref Port, keeper ref std.vault.Link, target arr 16 byte -> bool = {
  var package = buffer byte
  var self = membership.journal.Subject { }
  if !keys.emit keeper target self package then return false
  var groups = buffer epochwire.STATEMENTS history.Item
  let size = history.plan groups
  if size < 0 || !reply p 0 (encode (u32 (package.len + size))) then return false
  history.sendbytes p package && history.sendgroups p keeper self groups
}

fn install p ref Port, keeper ref std.vault.Link, owner arr 16 byte, expected str -> bool = {
  use membership.journal membership.consent
  var packet = arr 2256 byte
  var receipt = arr 168 byte
  var length = arr 4 byte
  if !journal.current.pinned || !read p packet || !blobs.same expected (std.base58.encode (sha256 packet)) || !read p receipt || !read p length then return false
  if !blobs.same owner journal.current.origin || !blobs.same packet[8..24] journal.current.fs || !blobs.same packet[40..1992] journal.current.owner || !blobs.same packet[1992..2024] journal.current.floor then return false
  let ready, account = std.vault.fsaccount keeper
  if ready != std.vault.Ok then return false
  if let pair = consent.accounts (consent.issuer ()) owner account.id packet receipt then {
    let n = int (load u32 length 0)
    if n < keys.PREFIX || n > history.LIMIT then return false
    var header = arr keys.PREFIX byte
    if !read p header then return false
    let meta = keys.PREFIX + int (load u32 header 1177)
    if meta > keys.MAX || meta > n then return false
    var package = buffer byte
    membership.append package header
    for _ in keys.PREFIX..meta { push package 0 }
    var self = journal.Subject { }
    if !read p package[keys.PREFIX..meta] || keys.install keeper pair self package != std.fs.Ok then return false
    if !history.receive p keeper self (n - meta) then return false
    return reply p 0 "GRDNKEYS"
  }
  false
}

fn run m ref Mount, instruction str, p ref Port -> bool = {
  var id = arr 16 byte
  if !start p || !read p id || mount m != std.fs.Ok then return false
  let notices = m.notices
  if let changes = notices then if let incoming = recv changes then {
    var grant = incoming
    if let outgoing = grant.out then if let inbox = grant.inbox then {
      var keeper = std.vault.link outgoing inbox
      var n = 0
      while n < instruction.len && instruction[n] != 0 { n = n + 1 }
      let text = std.base58.encode id
      if n == 6 + text.len && blobs.same instruction[6..n] text then {
        if blobs.same instruction[0..6] "offer." then return offer p keeper id false 0 0
        if blobs.same instruction[0..6] "share." && m.first >= 2 && m.last >= m.first then return offer p keeper id true m.first m.last
      }
      if n == 8 + text.len && blobs.same instruction[0..8] "deliver." && blobs.same instruction[8..n] text then return deliver p keeper id
      let saved = 8 + text.len
      if n > saved + 1 && blobs.same instruction[0..8] "install." && blobs.same instruction[8..saved] text && instruction[saved] == 46 then return install p keeper id instruction[saved + 1..n]
      let sep = 5 + text.len
      if n > sep + 1 && blobs.same instruction[0..5] "join." && blobs.same instruction[5..sep] text && instruction[sep] == 46 then return join p keeper id instruction[sep + 1..n]
    }
  }
  false
}

-- These receivers never touch the exclusive mount or its account state.
fn refuse client rchan std.fs.Attach, source rchan std.fs.Attach = {
  loop {
    let request = select {
      recv client incoming => incoming
      recv source incoming => incoming
    }
    if request.acknowledge then {
      select {
        send request.tx std.fs.Reply { status = std.fs.Denied } => { }
        default => { }
      }
    }
  }
}

fn main = {
  let _, boot = endpoint Boot
  var b = try recv boot
  let _, idle = channel std.fs.Attach
  var source = idle
  if let root = b.mount.source then {
    source = clone root
    b.mount.source = Some root
  }
  let sessions = go refuse (clone b.mount.root) source
  let tx = b.tx
  let rx = b.rx
  let out = try tx
  let inbox = try rx
  var p = Port { wire = webread.Port { out = out, inbox = inbox } }
  if run (ref b.mount) b.instruction p then print "fs: invitation device proof complete\n" else {
    let _ = reply p 1 ""
    print "fs: invitation refused\n"
  }
  let _ = await sessions
}
