-- A fresh device receives the complete signed chain through the successor
-- of its accepted invitation, with a separate addressed wrap for each epoch.
const PREFIX int = 8 + membership.journal.WRAP + 4

const FRAME int = membership.box.HEADER + 32 + 8 + membership.journal.POLICY_MAX + membership.journal.WRAP + membership.journal.CIPHER_MAX
const DIR_FRAME int = membership.box.HEADER + 32 + evidence.LIMIT
const INVENTORY_FRAME int = membership.box.HEADER + 16 + membership.SIG + 4 + epoch_wire.STATEMENTS * history.FRAME_BYTES
const MAX int = PREFIX + 4 + INVENTORY_FRAME + (epoch_wire.CLOSES + 1) * (8 + DIR_FRAME + FRAME)

fn context fsid arr 16 byte, floor std.fs.Digest, id std.fs.Digest -> std.fs_wrap.Context = {
  var domain = buffer byte
  membership.append domain "garden.fs.reader.delivery.v3"
  membership.append domain floor
  std.fs_wrap.Context { fsid, sha256 domain, id, std.fs_wrap.ENROLL_NONCE }
}

fn loadrecord key std.fs.Digest, limit int, out ref buffer byte -> bool = {
  var probe = arr 1 byte
  let size = recordread key 0 probe[0..0]
  if size < 1 || size > limit then return false
  for _ in 0..size { push out 0 }
  archive.readexact key 0 out size == std.fs.Ok
}

fn recipient index int, target arr 16 byte, entry ref membership.Device -> bool = {
  use membership.journal
  if index < 0 || index + 1 >= journal.current.count then return false
  let prior = journal.current.history[index]
  let current = journal.current.history[index + 1]
  var found = false
  for member in current.devices {
    if !blobs.same member.entry.account target then continue
    var introduced = true
    for older in prior.devices { if blobs.same older.id member.id then introduced = false }
    if !introduced then continue
    if found then return false
    entry = member
    found = true
  }
  found
}

fn emit keeper ref std.vault.Link, target arr 16 byte, self membership.journal.Subject, items slice history.Item, output ref buffer byte -> bool = {
  use membership.journal
  var reader = membership.Device { entry = membership.Enrollment { role = membership.Reader } }
  let count = journal.current.count
  if !recipient (count - 2) target reader then return false
  let fsid = journal.current.fs
  let floor = journal.current.history[count - 2].head
  let head = journal.current.history[count - 1].head
  var ctx = context fsid floor reader.id
  var nonce = arr 32 byte
  var coins = arr 64 byte
  var wrap = arr journal.WRAP byte
  let ok = randombytes nonce && randombytes coins && std.fs_wrap.sealchallenge reader.entry.recipient ctx coins nonce wrap
  erasebytes coins
  var frames = buffer byte
  var inventory = buffer byte
  let sealed = ok && epochsfor keeper reader self.id floor nonce frames && sealinventory keeper self ctx floor nonce wrap frames items inventory
  erasebytes nonce
  if !sealed || journal.writerstamp self head 1 keeper != std.fs.Ok then return false
  membership.append output "GRDNKPK3"
  membership.append output wrap
  membership.append output (encode (u32 (4 + inventory.len + frames.len)))
  membership.append output (encode (u32 inventory.len))
  membership.append output inventory
  membership.append output frames
  true
}

-- The owner authenticates the exact encrypted epoch chain and the ordered
-- group frames selected for this recipient. The nonce envelope alone proves
-- no sender identity: anyone with the recipient's public key can create one.
fn inventorydigest ctx ref std.fs_wrap.Context, wrap str, frames str, inventory str -> std.fs.Digest = {
  var transcript = buffer byte
  membership.append transcript "garden.fs.reader.inventory.v1"
  membership.append transcript (std.fs_wrap.binding ctx)
  membership.append transcript (sha256 wrap)
  membership.append transcript (sha256 frames)
  membership.append transcript (sha256 inventory)
  sha256 transcript
}

fn sealinventory keeper ref std.vault.Link, self membership.journal.Subject, ctx ref std.fs_wrap.Context, floor std.fs.Digest, nonce std.fs.Digest, wrap str, frames str, items slice history.Item, out ref buffer byte -> bool = {
  use membership.box std.vault
  var inventory = buffer byte
  membership.append inventory (encode (u32 items.len))
  for item in items { membership.append inventory (encode item.frame) }
  let key = membership.journal.keyname ctx.filesystem self.account.id vault.OwnerKey
  let signed, signature = vault.fssign keeper key vault.OwnerKey (inventorydigest ctx wrap frames inventory)
  if signed != vault.Ok || signature.len != membership.SIG then return false
  membership.append inventory signature
  box.sealkey nonce ctx.filesystem floor box.Transition inventory out == vault.Ok
}

fn epochsfor keeper ref std.vault.Link, reader membership.Device, owner std.fs.Digest, floor std.fs.Digest, nonce std.fs.Digest, out ref buffer byte -> bool = {
  use membership.journal
  let fsid = journal.current.fs
  for i in 0..journal.current.count {
    use membership.box membership.consent std.vault
    let epoch = journal.current.history[i].head
    var directory = buffer byte
    if i == 0 then {
      var founding = evidence.FounderProof { }
      if !evidence.founder (consent.issuer ()) founding then return false
      membership.append directory (encode founding)
    } else if !evidence.directory (consent.issuer ()) (ref journal.current.history[i]) directory then return false
    var proof = buffer byte
    if box.sealkey nonce fsid floor box.Transition directory proof != vault.Ok then return false
    membership.append out (encode (u32 proof.len))
    membership.append out proof
    var policy = buffer byte
    if !loadrecord (journal.policykey (u64 (i + 1)) false) journal.POLICY_MAX policy then return false
    var cache = buffer byte
    if !loadrecord (journal.rosterkey fsid epoch owner) (16 + 48 * membership.DEVICES + journal.WRAP + journal.CIPHER_MAX) cache then return false
    if cache.len < 16 || !blobs.same cache[0..8] "GRDNRST1" then return false
    let n = int (load u32 cache 8)
    let offset = 16 + 48 * n + journal.WRAP
    let length = int (load u32 cache 12)
    if n < 1 || n > membership.DEVICES || length < box.HEADER + 17 || length > journal.CIPHER_MAX || cache.len != offset + length then return false
    var ctx = std.fs_wrap.Context { fsid, epoch, reader.id, std.fs_wrap.EPOCH_SECRET }
    let status, wrap = vault.fsenvelope keeper epoch reader.entry.recipient ctx
    if status != vault.Ok || wrap.len != journal.WRAP then return false
    var plain = buffer byte
    membership.append plain (encode (u32 policy.len))
    membership.append plain (encode (u32 length))
    membership.append plain policy
    membership.append plain wrap
    membership.append plain cache[offset..cache.len]
    var frame = buffer byte
    if box.sealkey nonce fsid floor box.Transition plain frame != vault.Ok then return false
    membership.append out (encode (u32 frame.len))
    membership.append out frame
  }
  true
}

type Part = rec
  policy int,
  close int,
  wrap int,
  roster int,
  end int,
  accounts slice std.vault.FsAccount,
  founder opt membership.journal.FounderCertificate

fn part data str, pos int, result ref Part -> bool = {
  use membership.journal
  if pos < 0 || data.len - pos < 8 then return false
  let policy = int (load u32 data pos)
  let roster = int (load u32 data (pos + 4))
  if policy < journal.SIGNED || policy > journal.POLICY_MAX || roster < membership.box.HEADER + 17 || roster > journal.CIPHER_MAX then return false
  let start = pos + 8
  let wrap = start + policy
  let end = wrap + journal.WRAP + roster
  if end > data.len then return false
  result.policy = start
  result.close = start + journal.SIGNED
  result.wrap = wrap
  result.roster = wrap + journal.WRAP
  result.end = end
  true
}

fn readframe data str, start int, limit int, nonce std.fs.Digest, fsid arr 16 byte, floor std.fs.Digest, plain ref buffer byte -> int = {
  use membership.box
  if data.len - start < 4 then return -1
  let n = int (load u32 data start)
  let pos = start + 4
  if n < box.HEADER + 17 || n > limit || n > data.len - pos then return -1
  if !box.frame nonce fsid floor box.Transition data[pos..pos + box.HEADER] data[pos + box.HEADER..pos + n] true plain then return -1
  pos + n
}

-- Authenticate the chain and the invitation floor before installing any link. Each directory
-- key carries its own Playbit receipt, including keys in the selected invitation.
-- A verified sibling is durable evidence even when its package is refused.
-- A close authenticates the preceding roster's history. Fill that close
-- before advancing so later closes cannot reserve space for the same gap.
fn install port ref Port, keeper ref std.vault.Link, pair membership.consent.Accounts, sealed str, length int -> std.fs.Status = {
  use membership.journal std.fs std.vault
  if sealed.len < PREFIX + membership.box.HEADER + 17 || sealed.len > MAX || !blobs.same sealed[0..8] "GRDNKPK3" || int (load u32 sealed 1177) != sealed.len - PREFIX then return fs.Invalid
  var self = journal.Subject { }
  if !journal.identify keeper self || !blobs.same pair.recipient.id self.account.id || !blobs.same pair.owner.id journal.current.origin then return fs.Denied
  let fsid = journal.current.fs
  let floor = journal.current.floor
  var ctx = context fsid floor self.id
  let opened, nonce = vault.fschallenge keeper self.recipient ctx sealed[8..1177]
  if opened != vault.Ok then return fs.Denied
  var data = buffer byte
  var parts = buffer Part
  var listed = buffer byte
  var pos = readframe sealed PREFIX INVENTORY_FRAME nonce fsid floor listed
  if pos < 0 || listed.len < 4 + membership.SIG then return fs.Damaged
  let end = listed.len - membership.SIG
  let digest = inventorydigest ctx sealed[8..1177] sealed[pos..sealed.len] listed[0..end]
  if !std.mldsa.verify journal.current.owner (vault.fsdomain vault.OwnerKey) digest listed[end..listed.len] then return fs.Denied
  var inventory = history.Inventory { }
  if !history.decodeinventory listed[0..end] length inventory then return fs.Damaged
  while pos < sealed.len {
    if parts.len == epoch_wire.CLOSES + 1 || sealed.len - pos < 4 then return fs.Damaged
    var directory = buffer byte
    pos = readframe sealed pos DIR_FRAME nonce fsid floor directory
    if pos < 0 then return fs.Denied
    var plain = buffer byte
    pos = readframe sealed pos FRAME nonce fsid floor plain
    if pos < 0 then return fs.Damaged
    let start = data.len
    membership.append data plain
    var p = Part { }
    if !part data start p || p.end != data.len then return fs.Damaged
    var accounts = buffer vault.FsAccount
    if parts.len == 0 then {
      let genesis = sha256 data[p.policy..p.policy + membership.RECORD]
      if let proof = evidence.foundingproof (membership.consent.issuer ()) genesis directory accounts then p.founder = Some proof else return fs.Denied
    } else if !evidence.verified (membership.consent.issuer ()) directory accounts then return fs.Denied
    p.accounts = accounts
    push parts p
  }
  if parts.len < 2 then return fs.Damaged
  let anchor = parts[parts.len - 2].policy
  if !blobs.same (sha256 data[anchor..anchor + membership.RECORD]) floor then return fs.Denied
  if journal.current.forked then return fs.Conflict
  var checked = journal.current
  for i in 0..parts.len {
    let p = parts[i]
    if load u64 data (p.policy + 24) != u64 (i + 1) then return fs.Damaged
    var next = membership.Policy { }
    var event = buffer byte
    let ok = membership.policy checked data[p.policy..p.close] data[p.close..p.wrap] next event
    if ok == fs.Conflict && checked.forked then return journal.acceptpolicy data[p.policy..p.close] data[p.close..p.wrap] false
    if ok != fs.Ok then return ok
    if membership.install checked next != fs.Ok then return fs.Damaged
  }
  if journal.current.count > parts.len then return fs.Stale
  let first = parts[0]
  let started = journal.acceptpolicy data[first.policy..first.close] data[first.close..first.wrap] false
  if started != fs.Ok then return started
  for i in 0..parts.len {
    if i + 1 < parts.len then {
      let next = parts[i + 1]
      let applied = journal.acceptpolicy data[next.policy..next.close] data[next.close..next.wrap] false
      if applied != fs.Ok then return applied
    }
    let p = parts[i]
    let epoch = journal.current.history[i].head
    let retained = journal.retainverified keeper epoch data[p.wrap..p.roster] data[p.roster..p.end] p.accounts p.founder
    if retained != fs.Ok then return retained
    if !history.receive port keeper self i inventory then return fs.Damaged
  }
  if inventory.next != inventory.groups.len then return fs.Damaged
  if let grant = membership.access journal.current self.id then {
    if !blobs.same grant.account self.account.id then return fs.Denied
    let ok, stamp = vault.fsstamp keeper self.account.id self.writer self.recipient
    if ok == vault.Ok && blobs.same self.stamp.revision stamp.revision && blobs.same self.stamp.selection stamp.selection then return journal.mountedgrant self grant.scope false
  }
  fs.Denied
}
