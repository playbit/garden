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

fn offer p ref webread.Port, keeper ref std.vault.Link, target arr 16 byte -> bool = {
  use membership.journal membership.consent std.vault
  var self = journal.Subject { }
  if journal.grant keeper self 1 true != std.fs.Ok then return false
  let key = journal.keyname journal.current.fs self.account.id vault.OwnerKey
  var request = consent.Outstanding { }
  var packet = buffer byte
  if consent.issue journal.current keeper key target request packet != vault.Ok then return false
  let head = request.head
  if !send p.out (copy packet[0..packet.len]) then return false
  var receipt = arr 168 byte
  var bytes = arr membership.ENTRY byte
  if !read p receipt || !read p bytes then return false
  if let decoded = decode membership.Enrollment bytes then {
    var entry = decoded
    if entry.role != membership.Reader || entry.scope != 1 || entry.first != 0 || entry.last != 0 || entry.reserved != 0 then return false
    var pending = membership.Pending { }
    var wrapped = arr 1169 byte
    if !consent.beginchallenge journal.current request packet receipt entry pending wrapped then return false
    if !send p.out (copy wrapped[0..1169]) then return false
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
  if !send p.out (encode entry) then return false
  var wrapped = arr 1169 byte
  if !read p wrapped then return false
  var answer = membership.Answer { }
  if membership.answerchallenge journal.current keeper writer recipient entry wrapped answer != vault.Ok then return false
  send p.out (encode answer)
}

fn run b ref Boot -> bool = {
  let m = ref b.mount
  if mount m != std.fs.Ok then return false
  let notices = m.notices
  let rx = b.rx
  let tx = b.tx
  if let changes = notices then if let incoming = recv changes then {
    var grant = incoming
    if let outgoing = grant.out then if let inbox = grant.inbox then {
      var keeper = std.vault.link outgoing inbox
      var p = webread.Port { out = try tx, inbox = try rx }
      var id = arr 16 byte
      if !read p id then return false
      var n = 0
      while n < b.instruction.len && b.instruction[n] != 0 { n = n + 1 }
      let text = std.base58.encode id
      if n == 6 + text.len && blobs.same b.instruction[0..6] "offer." && blobs.same b.instruction[6..n] text then {
        if !offer p keeper id then return false
        return send p.out (copy "GRDNPRF1")
      }
      let sep = 5 + text.len
      if n > sep + 1 && blobs.same b.instruction[0..5] "join." && blobs.same b.instruction[5..sep] text && b.instruction[sep] == 46 then return join p keeper id b.instruction[sep + 1..n]
    }
  }
  false
}

-- Terminate the port and retain the exclusive mount until explicit shutdown.
fn main = {
  let _, boot = endpoint Boot
  var b = try recv boot
  let ok = run b
  if ok then print "fs: invitation device proof complete\n" else print "fs: invitation refused\n"
  let _, idle = channel std.fs.Attach
  var source = idle
  if let root = b.mount.source then source = root
  loop {
    let request = select {
      recv b.mount.root incoming => incoming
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
