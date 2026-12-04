-- A retry names the same predecessor, account and writer allocation. Return
-- the signed result of that decision without committing another epoch.
fn rotate keeper ref std.vault.Link, target arr 16 byte, previous std.fs.Digest, first int, last int, notice ref buffer byte -> bool = {
  use membership.journal std.fs
  var self = journal.Subject { }
  if journal.grant keeper self 1 true != fs.Ok || !blobs.same journal.current.origin self.account.id then return false
  let index = membership.slot journal.current previous
  if index < 0 then return false
  var plain = buffer byte
  if !change.roster self.id index target None first last plain then return false
  var head = arr 32 byte
  if index == journal.current.count - 1 then {
    var directory = buffer std.vault.FsAccount
    change.directory (ref journal.current.history[index]) target None directory
    if reader.transition keeper self plain directory head != fs.Ok then return false
  } else {
    let next = ref journal.current.history[index + 1]
    if !blobs.same (sha256 plain) next.record.roster then return false
    head = next.head
  }
  emit keeper self index head target None first last plain notice
}

-- Export the committed change, including across a restart. The new device
-- receives historical wraps through delivery. Previous members use this notice.
fn emit keeper ref std.vault.Link, self membership.journal.Subject, index int, head std.fs.Digest, target arr 16 byte, replacing opt change.Replacement, first int, last int, plain str, notice ref buffer byte -> bool = {
  use membership.journal membership.box std.vault std.fs
  let livehead = journal.current.history[journal.current.count - 1].head
  let previous = journal.current.history[index].head
  var signed = buffer byte
  if !keys.loadrecord (journal.policykey (u64 (index + 2)) false) journal.POLICY_MAX signed then return false
  var cipher = buffer byte
  if box.seal keeper head journal.current.fs head box.Roster plain cipher != vault.Ok then return false
  var contents = buffer byte
  membership.append contents (encode (u32 signed.len))
  membership.append contents (sha256 cipher)
  membership.append contents target
  membership.append contents self.id
  membership.append contents (encode first)
  membership.append contents (encode last)
  if let replacement = replacing then {
    membership.append contents replacement.retired
    membership.append contents (encode replacement.entry)
    var enrolled = membership.Device { entry = membership.Enrollment { role = membership.Reader } }
    if !keys.recipient index target enrolled then return false
    let signer = vault.FsAccount { target, enrolled.verifier }
    var proof = arr evidence.SIZE byte
    if archive.readexact (evidence.key signer) 0 proof evidence.SIZE != fs.Ok || !evidence.authentic (membership.consent.issuer ()) proof signer then return false
    membership.append contents (encode signer)
    membership.append contents proof
  }
  membership.append contents signed
  var continuing = buffer membership.Device
  for member in journal.current.history[index].devices { push continuing member }
  for member in continuing {
    if blobs.same member.id self.id then continue
    if let replacement = replacing then {
      if blobs.same member.id replacement.retired then continue
    } else if blobs.same member.entry.account target then continue
    var ctx = std.fswrap.Context { journal.current.fs, head, member.id, std.fswrap.EPOCH_SECRET }
    let made, wrap = vault.fsenvelope keeper head member.entry.recipient ctx
    if made != vault.Ok || wrap.len != journal.WRAP then return false
    membership.append contents member.id
    membership.append contents wrap
  }
  var sealed = buffer byte
  if box.seal keeper previous journal.current.fs previous box.Transition contents sealed != vault.Ok then return false
  if journal.writerstamp self livehead 1 keeper != fs.Ok then return false
  var header = arr 12 byte
  store header 0 (load u64 (if let _ = replacing then "GRDNREP1" else "GRDNROT1") 0)
  store header 8 (u32 sealed.len)
  membership.append notice header
  membership.append notice sealed
  membership.append notice cipher
  true
}

const PREFIX int = 100
const WRAPPED int = 32 + membership.journal.WRAP
const EXTRA int = 32 + membership.ENTRY + 48 + evidence.SIZE
const META_MAX int = EXTRA + membership.box.HEADER + 16 + PREFIX + membership.journal.POLICY_MAX + (membership.DEVICES - 1) * WRAPPED
const LIMIT int = 12 + META_MAX + membership.journal.CIPHER_MAX

-- All prior members can authenticate the owner's signed close. Only a
-- continuing device receives a hybrid wrap for the committed successor.
fn apply keeper ref std.vault.Link, owner arr 16 byte, previous std.fs.Digest, notice str, accepted ref arr 32 byte -> bool = {
  use membership.journal membership.box std.vault std.fs
  if !journal.current.pinned || journal.current.forked || !blobs.same owner journal.current.origin then return false
  let index = membership.slot journal.current previous
  var self = journal.Subject { }
  if index < 0 || !journal.identify keeper self then return false
  for i in 0..index + 1 {
    if journal.current.history[i].complete && blobs.same journal.current.history[i].openedfor self.id then continue
    let head = journal.current.history[i].head
    if journal.cachedroster keeper self.recipient self.id head != fs.Ok then return false
  }
  if membership.device (ref journal.current.history[index]) self.id < 0 then return false
  if notice.len < 12 || notice.len > LIMIT then return false
  let replacement = blobs.same notice[0..8] "GRDNREP1"
  if !replacement && !blobs.same notice[0..8] "GRDNROT1" then return false
  let prefix = if replacement then PREFIX + EXTRA else PREFIX
  let wrapped = int (load u32 notice 8)
  let roster = notice.len - 12 - wrapped
  if wrapped < box.HEADER + 16 + prefix + journal.SIGNED || wrapped > META_MAX || roster < box.HEADER + 17 || roster > journal.CIPHER_MAX then return false
  let encrypted = notice[12..12 + wrapped]
  let cipher = notice[12 + wrapped..notice.len]
  var contents = buffer byte
  if box.open keeper previous journal.current.fs previous box.Transition encrypted contents != vault.Ok then return false
  if contents.len < prefix + journal.SIGNED || !blobs.same contents[4..36] (sha256 cipher) then return false
  let size = int (load u32 contents 0)
  if size < journal.SIGNED || size > journal.POLICY_MAX || size > contents.len - prefix then return false
  let target = try decode arr 16 byte contents[36..52]
  let founder = try decode fs.Digest contents[52..84]
  let retired = if replacement then try decode fs.Digest contents[PREFIX..PREFIX + 32] else arr 32 byte
  let replacing = if replacement then {
    if let entry = decode membership.Enrollment contents[PREFIX + 32..PREFIX + 32 + membership.ENTRY] then Some change.Replacement { retired, entry } else return false
  } else None
  var signer = vault.FsAccount { }
  if replacement then {
    let pos = PREFIX + 32 + membership.ENTRY
    signer = try decode vault.FsAccount contents[pos..pos + 48]
    if !blobs.same signer.id target || !evidence.authentic (membership.consent.issuer ()) contents[pos + 48..prefix] signer then return false
  }
  var expected = buffer byte
  if !change.roster founder index target replacing (load int contents 84) (load int contents 92) expected then return false
  let signed = contents[prefix..prefix + size]
  if !blobs.same (sha256 expected) signed[96..128] then return false
  if load u64 signed 24 != u64 (index + 2) || !blobs.same signed[32..64] previous then return false
  let entries = contents[prefix + size..contents.len]
  if entries.len % WRAPPED != 0 || entries.len / WRAPPED >= membership.DEVICES then return false
  var mine = -1
  var pos = 0
  for member in journal.current.history[index].devices {
    if blobs.same member.id founder || (if replacement then blobs.same member.id retired else blobs.same member.entry.account target) then continue
    if pos >= entries.len || !blobs.same entries[pos..pos + 32] member.id then return false
    if blobs.same member.id self.id then mine = pos + 32
    pos = pos + WRAPPED
  }
  if pos != entries.len then return false
  let checked, stamp = vault.fsstamp keeper self.account.id self.writer self.recipient
  if checked != vault.Ok || !blobs.same self.stamp.revision stamp.revision || !blobs.same self.stamp.selection stamp.selection then return false
  if journal.acceptpolicy signed[0..journal.SIGNED] signed[journal.SIGNED..signed.len] false != fs.Ok then return false
  let successor = sha256 signed[0..membership.RECORD]
  if mine >= 0 then {
    var accounts = buffer vault.FsAccount
    if replacement then {
      change.directory (ref journal.current.history[index]) target (Some retired) accounts
      change.add accounts signer
    } else change.directory (ref journal.current.history[index]) target None accounts
    if journal.retainroster keeper successor entries[mine..mine + journal.WRAP] cipher accounts != fs.Ok then return false
  }
  let live, end = vault.fsstamp keeper self.account.id self.writer self.recipient
  if live != vault.Ok || !blobs.same self.stamp.revision end.revision || !blobs.same self.stamp.selection end.selection then return false
  accepted = successor
  true
}

-- Regenerate a replacement notice only for the exact committed predecessor.
fn replacementnotice keeper ref std.vault.Link, target arr 16 byte, previous std.fs.Digest, notice ref buffer byte -> bool = {
  use membership.journal
  var self = journal.Subject { }
  if journal.grant keeper self 1 true != std.fs.Ok || !blobs.same self.account.id journal.current.origin || journal.current.count < 2 then return false
  let index = membership.slot journal.current previous
  if index < 0 || index + 1 >= journal.current.count then return false
  var prior = journal.current.history[index]
  var current = journal.current.history[index + 1]
  var retired = arr 32 byte
  var found = false
  for member in prior.devices {
    if !blobs.same member.entry.account target || membership.device current member.id >= 0 then continue
    if found then return false
    retired = member.id
    found = true
  }
  if !found then return false
  var entry = membership.Device { entry = membership.Enrollment { role = membership.Reader } }
  if !keys.recipient index target entry then return false
  let replacing = Some change.Replacement { retired, entry.entry }
  let founder = membership.device current self.id
  if founder < 0 then return false
  let first = current.devices[founder].entry.first
  let last = current.devices[founder].entry.last
  let head = current.head
  var plain = buffer byte
  if !change.roster self.id index target replacing first last plain || !blobs.same (sha256 plain) current.record.roster then return false
  emit keeper self index head target replacing first last plain notice
}

fn handle s ref Service, keeper ref std.vault.Link -> bool = {
  let cmd = s.command
  let id = std.base58.encode s.id
  let removing = cmd.len > 7 && blobs.same cmd[0..7] "remove."
  let notifying = cmd.len > 7 && blobs.same cmd[0..7] "notify."
  let start = if removing || notifying then 7 else 8
  let sep = start + id.len
  if cmd.len <= sep + 1 || !removing && !notifying && !blobs.same cmd[0..8] "advance." || !blobs.same cmd[start..sep] id || cmd[sep] != 46 then return false
  var action = arr 8 byte
  var previous = arr 32 byte
  if !read (ref s.port) action || !blobs.same action (if removing then "GRDNREM1" else if notifying then "GRDNNOT1" else "GRDNADV1") || !read (ref s.port) previous then return false
  if !blobs.same cmd[sep + 1..cmd.len] (std.base58.encode previous) then return false
  var notice = buffer byte
  if removing || notifying then {
    let ok = if removing then rotate keeper s.id previous s.boot.mount.first s.boot.mount.last notice else replacementnotice keeper s.id previous notice
    if !ok then return false
    return reply (ref s.port) 0 (encode (u32 notice.len)) && history.sendbytes (ref s.port) notice
  }
  var length = arr 4 byte
  if !read (ref s.port) length then return false
  let size = int (load u32 length 0)
  if size < 12 || size > LIMIT then return false
  for _ in 0..size { push notice 0 }
  var head = arr 32 byte
  read (ref s.port) notice && apply keeper s.id previous notice head && reply (ref s.port) 0 head
}

fn main = {
  var s = try bootservice ()
  var ok = false
  if let opened = custody s then {
    var keeper = opened
    ok = handle s keeper
  }
  finish s ok
}
