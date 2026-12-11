-- Exclusive operator boot. The account named at boot bounds every byte read
-- from the peer. Ordinary filesystem sessions receive no invitation controls.
type Boot = rec
  mount Mount,
  instruction arr 80 byte,
  rx opt rchan arr byte,
  tx opt wchan arr byte

type Port = rec wire web_read.Port, tag arr 16 byte

fn read p ref Port, out view byte -> bool = {
  var pos = 0
  while pos < out.len {
    if !web_read.fill (ref p.wire) then return false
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
    let b = web_read.one (ref p.wire)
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

-- Every historical certificate must be transferable to the fresh device.
fn offer p ref Port, keeper ref std.vault.Link, target arr 16 byte, share bool, retired opt std.fs.Digest, first int, last int -> bool = {
  use membership.journal std.fs
  var self = journal.Subject { }
  if journal.grant keeper self 1 true != fs.Ok then return false
  if share then {
    if let lost = retired then {
      var prior = journal.current.history[journal.current.count - 1]
      let index = membership.device prior lost
      if index < 0 || !blobs.same prior.devices[index].entry.account target || blobs.same target self.account.id then return false
    } else if !reader.eligible self first last then return false
    var close = buffer byte
    if !reader.closebytes journal.current.history[journal.current.count - 1].head close then return false
  }
  var entry = membership.Enrollment { role = membership.Reader }
  var accepted = std.vault.FsAccount { }
  if !proof p keeper self target share entry accepted then return false
  if !share then return reply p 0 "GRDNPRF1"
  var published = arr 32 byte
  if let lost = retired then {
    if !reader.replace keeper self accepted entry lost first last published then return false
  } else if reader.publish keeper self accepted entry first last published != fs.Ok then return false
  reply p 0 published
}

fn proof p ref Port, keeper ref std.vault.Link, self membership.journal.Subject, target arr 16 byte, share bool, candidate ref membership.Enrollment, signer ref std.vault.FsAccount -> bool = {
  use membership.journal membership.consent std.vault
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
    signer = pending.account
    if !membership.consume pending entry answer then return false
    candidate = entry
    if !share then return true
    return evidence.remember consent.Accounts { self.account, copy signer } packet receipt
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

type Service = rec
  boot Boot,
  command buffer 80 byte,
  port Port,
  id arr 16 byte,
  sessions task int

fn custody s ref Service -> opt std.vault.Link = {
  if !start (ref s.port) || !read (ref s.port) s.id || mount (ref s.boot.mount) != std.fs.Ok then return None
  let notices = s.boot.mount.notices
  if let changes = notices then if let incoming = recv changes then {
    var grant = incoming
    if let outgoing = grant.out then if let inbox = grant.inbox then return Some (std.vault.link outgoing inbox)
  }
  None
}

-- These receivers never touch the exclusive mount or its account state.
fn refuse client rchan std.fs.Attach, source rchan std.fs.Attach -> int = {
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
  0
}

fn bootservice -> opt Service = {
  let _, boot = endpoint Boot
  var b = try recv boot
  let _, idle = channel std.fs.Attach
  var source = idle
  if let root = b.mount.source then {
    source = clone root
    b.mount.source = Some root
  }
  let sessions = spawn coro refuse (clone b.mount.root) source
  let tx = b.tx
  let rx = b.rx
  let out = try tx
  let inbox = try rx
  var command = buffer 80 byte
  for c in b.instruction {
    if c == 0 then break
    push command c
  }
  Some Service { boot = b, command = command, port = Port { wire = web_read.Port { out = out, inbox = inbox } }, sessions = sessions }
}

fn finish s ref Service, ok bool = {
  if ok then print "fs: invitation device proof complete\n" else {
    let _ = reply (ref s.port) 1 ""
    print "fs: invitation refused\n"
  }
  let _ = await s.sessions
}

fn enroll m ref Mount, p ref Port, keeper ref std.vault.Link, command str, id arr 16 byte -> bool = {
  let text = std.base58.encode id
  if command.len == 6 + text.len && blobs.same command[6..command.len] text then {
    if blobs.same command[0..6] "offer." then return offer p keeper id false None 0 0
    if blobs.same command[0..6] "share." && m.first >= 2 && m.last >= m.first then return offer p keeper id true None m.first m.last
  }
  let split = 8 + text.len
  if command.len > split + 1 && blobs.same command[0..8] "replace." && blobs.same command[8..split] text && command[split] == 46 then {
    var lost = arr 32 byte
    if m.first < 2 || m.last < m.first || !read p lost || !blobs.same (std.base58.encode lost) command[split + 1..command.len] then return false
    return offer p keeper id true (Some lost) m.first m.last
  }
  let sep = 5 + text.len
  if command.len > sep + 1 && blobs.same command[0..5] "join." && blobs.same command[5..sep] text && command[sep] == 46 then return join p keeper id command[sep + 1..command.len]
  false
}

fn main = {
  var s = try bootservice ()
  var ok = false
  if let opened = custody s then {
    var keeper = opened
    ok = enroll (ref s.boot.mount) (ref s.port) keeper s.command s.id
  }
  finish s ok
}
