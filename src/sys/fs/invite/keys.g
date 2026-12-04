-- The owner exports the two policies, encrypted rosters and recipient-addressed
-- wraps for a founded filesystem's first reader. The outer encryption hides the
-- signed history in transit. The signed policy remains the admission authority.
const MAX int = 32768

const PREFIX int = 8 + 1169 + 4

fn context fsid arr 16 byte, floor std.fs.Digest, id std.fs.Digest -> std.fswrap.Context = {
  var domain = buffer byte
  membership.append domain "garden.fs.reader.delivery.v1"
  membership.append domain floor
  std.fswrap.Context { fsid, sha256 domain, id, std.fswrap.ENROLL_NONCE }
}

fn loadrecord key std.fs.Digest, limit int, out ref buffer byte -> bool = {
  var probe = arr 1 byte
  let size = recordread key 0 probe[0..0]
  if size < 1 || size > limit then return false
  for _ in 0..size { push out 0 }
  archive.readexact key 0 out size == std.fs.Ok
}

fn recipient target arr 16 byte, entry ref membership.Device -> bool = {
  use membership.journal
  if journal.current.history[0].devices.len != 1 || journal.current.history[1].devices.len != 2 then return false
  let roster = journal.current.history[1].devices
  let reader = if blobs.same roster[0].entry.account target then roster[0] else roster[1]
  if !blobs.same reader.entry.account target || reader.entry.role != membership.Reader || reader.entry.scope != 1 then return false
  entry = reader
  true
}

fn emit keeper ref std.vault.Link, target arr 16 byte, self ref membership.journal.Subject, output ref buffer byte -> bool = {
  use membership.journal membership.box std.fswrap std.vault std.fs
  if journal.grant keeper self 1 true != fs.Ok || !blobs.same journal.current.origin self.account.id || journal.current.count != 2 then return false
  let fsid = journal.current.fs
  let floor = journal.current.history[0].head
  let head = journal.current.history[1].head
  var reader = membership.Device { entry = membership.Enrollment { role = membership.Reader } }
  if !recipient target reader then return false
  var plain = buffer byte
  membership.append plain "GRDNKEY1"
  for i in 0..2 {
    let epoch = journal.current.history[i].head
    var policy = buffer byte
    if !loadrecord (journal.policykey (u64 (i + 1)) false) journal.POLICY_MAX policy then return false
    var cache = buffer byte
    if !loadrecord (journal.rosterkey fsid epoch self.id) (112 + journal.WRAP + journal.CIPHER_MAX) cache then return false
    if cache.len < 16 || !blobs.same cache[0..8] "GRDNRST1" || load u32 cache 8 != u32 (i + 1) then return false
    let offset = 16 + 48 * (i + 1) + journal.WRAP
    let length = int (load u32 cache 12)
    if length < box.HEADER + 17 || length > journal.CIPHER_MAX || cache.len != offset + length then return false
    var ctx = fswrap.Context { fsid, epoch, reader.id, fswrap.EPOCH_SECRET }
    let status, wrap = vault.fsenvelope keeper epoch reader.entry.recipient ctx
    if status != vault.Ok || wrap.len != journal.WRAP then return false
    membership.append plain (encode (u32 policy.len))
    membership.append plain (encode (u32 length))
    membership.append plain policy
    membership.append plain wrap
    membership.append plain cache[offset..cache.len]
  }
  if plain.len > MAX - PREFIX - box.HEADER - 16 then return false
  var ctx = context fsid floor reader.id
  var nonce = arr 32 byte
  var coins = arr 64 byte
  var wrap = arr 1169 byte
  var cipher = buffer byte
  let ok = randombytes nonce && randombytes coins && fswrap.sealchallenge reader.entry.recipient ctx coins nonce wrap && box.sealkey nonce fsid floor box.Transition plain cipher == vault.Ok
  erasebytes coins
  erasebytes nonce
  if !ok || journal.writerstamp (copy self) head 1 keeper != fs.Ok then return false
  membership.append output "GRDNKPK1"
  membership.append output wrap
  membership.append output (encode (u32 cipher.len))
  membership.append output cipher
  true
}

type Part = rec
  policy int,
  close int,
  wrap int,
  roster int,
  end int

fn part data str, pos int, result ref Part -> bool = {
  use membership.journal
  if pos < 8 || data.len - pos < 8 then return false
  let policy = int (load u32 data pos)
  let roster = int (load u32 data (pos + 4))
  if policy < journal.SIGNED || policy > journal.POLICY_MAX || roster < membership.box.HEADER + 17 || roster > journal.CIPHER_MAX then return false
  let start = pos + 8
  let wrap = start + policy
  let end = wrap + journal.WRAP + roster
  if end > data.len then return false
  result = Part { start, start + journal.SIGNED, wrap, wrap + journal.WRAP, end }
  true
}

-- Authenticate both links before installing either. Each trusted directory
-- key comes from the Playbit receipt for the locally selected invitation.
-- A verified sibling is durable evidence even when its package is refused.
fn install keeper ref std.vault.Link, pair membership.consent.Accounts, self ref membership.journal.Subject, sealed str -> std.fs.Status = {
  use membership.journal std.fs membership.box std.vault
  if sealed.len < PREFIX + box.HEADER + 17 || sealed.len > MAX || !blobs.same sealed[0..8] "GRDNKPK1" || int (load u32 sealed 1177) != sealed.len - PREFIX then return fs.Invalid
  if !journal.identify keeper self || !blobs.same (encode pair.recipient) (encode self.account) || !blobs.same pair.owner.id journal.current.origin then return fs.Denied
  let fsid = journal.current.fs
  let floor = journal.current.floor
  var ctx = context fsid floor self.id
  let opened, nonce = vault.fschallenge keeper self.recipient ctx sealed[8..1177]
  if opened != vault.Ok then return fs.Denied
  var data = buffer byte
  if !box.frame nonce fsid floor box.Transition sealed[PREFIX..PREFIX + box.HEADER] sealed[PREFIX + box.HEADER..sealed.len] true data then return fs.Damaged
  if data.len < 8 || !blobs.same data[0..8] "GRDNKEY1" then return fs.Damaged
  var parts = arr 2 Part
  if !part data 8 (ref parts[0]) || !part data parts[0].end (ref parts[1]) then return fs.Damaged
  if parts[1].end != data.len || !blobs.same (sha256 data[parts[0].policy..parts[0].policy + membership.RECORD]) floor then return fs.Damaged
  if journal.current.forked then return fs.Conflict
  var checked = journal.current
  for i in 0..2 {
    let p = parts[i]
    if load u64 data (p.policy + 24) != u64 (i + 1) then return fs.Damaged
    var next = membership.Policy { }
    var event = buffer byte
    let ok = membership.policy checked data[p.policy..p.close] data[p.close..p.wrap] next event
    if ok == fs.Conflict && checked.forked then return journal.acceptpolicy data[p.policy..p.close] data[p.close..p.wrap] false
    if ok != fs.Ok then return ok
    if membership.install checked next != fs.Ok then return fs.Damaged
  }
  if journal.current.count > 2 then return fs.Stale
  for p in parts {
    let applied = journal.acceptpolicy data[p.policy..p.close] data[p.close..p.wrap] false
    if applied != fs.Ok then return applied
  }
  var directory = buffer vault.FsAccount
  push directory pair.owner
  for i in 0..2 {
    if i == 1 then push directory pair.recipient
    let p = parts[i]
    let epoch = journal.current.history[i].head
    let retained = journal.retainroster keeper epoch data[p.wrap..p.roster] data[p.roster..p.end] directory
    if retained != fs.Ok then return retained
  }
  if let grant = membership.access journal.current self.id then {
    if grant.role != membership.Reader || grant.scope != 1 || !blobs.same grant.account self.account.id then return fs.Denied
    let ok, stamp = vault.fsstamp keeper self.account.id self.writer self.recipient
    if ok == vault.Ok && blobs.same self.stamp.revision stamp.revision && blobs.same self.stamp.selection stamp.selection then return fs.Ok
  }
  fs.Denied
}
