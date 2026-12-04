-- Exclusive operator boot. The account named at boot bounds every byte read
-- from the peer. Ordinary filesystem sessions receive no invitation controls.
type Boot = rec
  mount Mount,
  instruction arr 80 byte,
  rx opt rchan arr byte,
  tx opt wchan arr byte

fn read p ref webread.Port, out view byte -> bool = {
  var pos = 0
  while pos < out.len {
    if !webread.fill p then return false
    let n = if out.len - pos < p.end - p.pos then out.len - pos else p.end - p.pos
    for i in 0..n { out[pos + i] = p.bytes[p.pos + i] }
    p.pos = p.pos + n
    pos = pos + n
  }
  true
}

-- An explicit status lets the operator finish even though init keeps the port
-- for a replacement cell. Every successful frame fits one peer message.
fn reply p ref webread.Port, payload str -> bool = {
  var frame = buffer 3374 byte
  assert payload.len <= 3373
  push frame 0
  for b in payload { push frame b }
  send p.out (copy frame[0..frame.len])
}

fn offer p ref webread.Port, keeper ref std.vault.Link, target arr 16 byte -> bool = {
  use membership.journal membership.consent std.vault
  var self = journal.Subject { }
  if journal.grant keeper self 1 true != std.fs.Ok then return false
  let key = journal.keyname journal.current.fs self.account.id vault.OwnerKey
  var request = consent.Outstanding { }
  var packet = buffer byte
  if consent.issue keeper key target request packet != vault.Ok then return false
  let head = request.head
  if !reply p packet then return false
  var receipt = arr 168 byte
  var bytes = arr membership.ENTRY byte
  if !read p receipt || !read p bytes then return false
  if let decoded = decode membership.Enrollment bytes then {
    var entry = decoded
    if entry.role != membership.Reader || entry.scope != 1 || entry.first != 0 || entry.last != 0 || entry.reserved != 0 then return false
    var pending = membership.Pending { }
    var wrapped = arr 1169 byte
    if !consent.beginchallenge journal.current request packet receipt entry pending wrapped then return false
    if !reply p wrapped then return false
    var response = arr 3373 byte
    if !read p response then return false
    var answer = try decode membership.Answer response
    let ready, stamp = vault.fsstamp keeper self.account.id self.writer self.recipient
    if ready != vault.Ok || !blobs.same stamp.revision self.stamp.revision || !blobs.same stamp.selection self.stamp.selection then return false
    if journal.current.forked || !blobs.same head journal.current.history[journal.current.count - 1].head then return false
    return membership.consume pending entry answer
  }
  false
}

fn join p ref webread.Port, keeper ref std.vault.Link, owner arr 16 byte, expected str -> bool = {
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
  if !reply p (encode entry) then return false
  var wrapped = arr 1169 byte
  if !read p wrapped then return false
  var answer = membership.Answer { }
  var pinned = membership.State { pinned = journal.current.pinned, fs = journal.current.fs, owner = journal.current.owner }
  if membership.answerchallenge pinned keeper writer recipient entry wrapped answer != vault.Ok then return false
  reply p (encode answer)
}

fn run m ref Mount, instruction str, endpointin rchan arr byte, endpointout wchan arr byte -> bool = {
  if mount m != std.fs.Ok then return false
  let notices = m.notices
  if let changes = notices then if let incoming = recv changes then {
    var grant = incoming
    if let outgoing = grant.out then if let inbox = grant.inbox then {
      var keeper = std.vault.link outgoing inbox
      var p = webread.Port { out = endpointout, inbox = endpointin }
      var id = arr 16 byte
      if !read p id then return false
      var n = 0
      while n < instruction.len && instruction[n] != 0 { n = n + 1 }
      let text = std.base58.encode id
      if n == 6 + text.len && blobs.same instruction[0..6] "offer." && blobs.same instruction[6..n] text then {
        if !offer p keeper id then return false
        return reply p "GRDNPRF1"
      }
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
  if run (ref b.mount) b.instruction inbox (clone out) then print "fs: invitation device proof complete\n" else {
    let _ = send out (encode (byte 1))
    print "fs: invitation refused\n"
  }
  let _ = await sessions
}
