-- The local operator pins an authenticated owner's invitation on an empty
-- physical archive. Its logical filesystem ID can be shared by many devices.
-- The pin is immutable and selects membership enforcement on later boots.
global current State

global pending bool
global pendinghead std.fs.Digest

const ANCHOR int = 2144

fn anchorkey -> std.fs.Digest = sha256 "garden.fs.mount.pin.v1"

fn unpack state ref State, bytes str -> std.fs.Status = {
  if bytes.len != ANCHOR || !blobs.same bytes[0..8] "GRDNMNT1" then return std.fs.Damaged
  let account = try decode std.vault.FsAccount bytes[8..56]
  pin state account bytes[56..ANCHOR]
}

fn restore -> std.fs.Status = {
  var bytes = arr ANCHOR byte
  let n = recordread (anchorkey ()) 0 bytes
  if n == -66 then return std.fs.Missing
  if n < 0 then return status (blobs.failure n)
  if n != ANCHOR then return std.fs.Damaged
  unpack current bytes
}

fn write k std.fs.Digest, bytes str, sync bool -> std.fs.Status = {
  let stage = cache.stage bytes.len
  if stage < 0 then return status (blobs.failure stage)
  let wrote = cache.write 0 bytes
  if wrote < 0 then {
    assert recordfinish "" == 0
    return status (blobs.failure wrote)
  }
  let finished = if sync then cache.finish k else cache.publish k
  if finished < 0 then return status (blobs.failure finished)
  std.fs.Ok
}

-- The operator claims one empty archive for one confirmed account and writer
-- interval before the vault allocates any keys. A retry can only resume it.
type Founding = rec
  magic u64,
  physical arr 16 byte,
  account std.vault.FsAccount,
  first int,
  last int

fn foundingid claim Founding -> arr 16 byte = {
  let digest = sha256 (encode claim)
  try decode arr 16 byte digest[0..16]
}

fn founding -> std.fs.Status, Founding = {
  use std.fs
  var bytes = arr 88 byte
  let n = recordread (physicalkey 1) 0 bytes
  if n == -66 then return fs.Missing, Founding { }
  if n < 0 then return status (blobs.failure n), Founding { }
  if n < 8 then return fs.Damaged, Founding { }
  if !blobs.same bytes[0..8] "GRDNFND1" then return fs.Missing, Founding { }
  if n != bytes.len then return fs.Damaged, Founding { }
  let claim = try decode Founding bytes
  if blobs.same claim.physical (arr 16 byte) || claim.first < 2 || claim.last < claim.first || claim.last == 9223372036854775807 then return fs.Damaged, Founding { }
  fs.Ok, claim
}

fn emptyarchive -> std.fs.Status = {
  var header = arr 8 byte
  let first = recordread (key 1) 0 header
  if first >= 0 || history.len != 0 || epoch_archive.active () then return std.fs.Conflict
  if first != -66 then return status (blobs.failure first)
  std.fs.Ok
}

fn reserve claim Founding -> std.fs.Status = {
  use std.fs
  let empty = emptyarchive ()
  if empty != fs.Ok then return empty
  let found, prior = founding ()
  if found == fs.Ok then return if blobs.same (encode prior) (encode claim) then fs.Ok else fs.Conflict
  if found != fs.Missing then return found
  let saved = write (physicalkey 1) (encode claim) true
  if saved == fs.Ok then journalbase = 1
  saved
}

-- The caller supplies the verifier through its privileged owner-admission
-- channel. Network packets never select that verifier or create this pin.
fn bind account std.vault.FsAccount, invitation str -> std.fs.Status = {
  use std.fs
  let exists = restore ()
  if exists == fs.Ok then return pin current account invitation
  if exists != fs.Missing then return exists
  let empty = emptyarchive ()
  if empty != fs.Ok then return empty
  var next = State { }
  let verified = pin next account invitation
  if verified != fs.Ok then return verified
  let reserved, claim = founding ()
  if reserved == fs.Ok then {
    if !blobs.same next.fs (foundingid claim) || !blobs.same (encode claim.account) (encode account) then return fs.Conflict
  } else if reserved != fs.Missing then return reserved
  var bytes = arr ANCHOR byte
  store bytes 0 (load u64 "GRDNMNT1" 0)
  store bytes 8 account
  for i in 0..invitation.len { bytes[56 + i] = invitation[i] }
  let saved = write (anchorkey ()) bytes true
  if saved != fs.Ok then return saved
  current = next
  filesystem = current.fs
  publication.domains[0] = current.fs
  fs.Ok
}

-- Distinct accounts and filesystems on the same device have separate slots.
fn keyname fsid arr 16 byte, account arr 16 byte, role std.vault.FsRole -> std.fs.Digest = {
  var data = buffer 72 byte
  for b in "garden.fs.local.key.v1\0" { push data b }
  for b in fsid { push data b }
  for b in account { push data b }
  push data (byte (u32 role))
  sha256 data
}

type Subject = rec
  valid bool,
  fsid arr 16 byte,
  account std.vault.FsAccount,
  id std.fs.Digest,
  writer std.fs.Digest,
  recipient std.fs.Digest,
  stamp std.vault.FsStamp

type Custody = rec link opt std.vault.Link, subject Subject

-- Verified directory keys enter through the trusted account operation.
-- The retained local copy lets the same device verify the roster offline.
const WRAP int = 1169

const CIPHER_MAX int = 16 + DEVICES * ENTRY + box.HEADER + 32

fn rosterkey fsid arr 16 byte, head std.fs.Digest, subject std.fs.Digest -> std.fs.Digest = {
  var bytes = buffer 128 byte
  for b in "garden.fs.member.cache.v1\0" { push bytes b }
  for b in fsid { push bytes b }
  for b in head { push bytes b }
  for b in subject { push bytes b }
  sha256 bytes
}

-- A replacement receives its own addressed wraps for the owner's selected
-- history. Only the current roster can authorize a mounted session.
fn openroster keeper ref std.vault.Link, recipient str, id std.fs.Digest, head std.fs.Digest, wrapped str, ciphertext str, accounts slice std.vault.FsAccount, verified ref Policy -> std.fs.Status = {
  use std.fs std.vault
  let i = slot current head
  if i < 0 || current.forked then return fs.Denied
  let fsid = current.fs
  let commitment = current.history[i].record.commitment
  var ctx = std.fs_wrap.Context { fsid, head, id, std.fs_wrap.EPOCH_SECRET }
  let installed = vault.fsimport keeper recipient head ctx wrapped commitment
  if installed != vault.Ok then return if installed == vault.Full then fs.Full else fs.Denied
  var plain = buffer byte
  if box.open keeper head fsid head box.Roster ciphertext plain != vault.Ok then return fs.Damaged
  let result = verifyroster current head plain accounts verified
  if result != fs.Ok then return result
  if i == current.count - 1 && slot current current.floor >= 0 && device verified id < 0 then return fs.Denied
  verified.openedfor = id
  fs.Ok
}

type FounderCertificate = rec verifier arr 32 byte, signature arr 64 byte

fn certifies policy ref Policy, proof FounderCertificate -> bool = {
  if policy.record.number != 1 || policy.devices.len != 1 then return false
  let original = policy.devices[0]
  if original.entry.role != Writer || original.entry.scope != 1 || !blobs.same original.entry.account current.origin then return false
  std.quic.ed25519.verify proof.verifier (std.vault.fsproof std.vault.Device current.origin original.id) proof.signature
}

fn retainroster keeper ref std.vault.Link, head std.fs.Digest, wrapped str, ciphertext str, accounts slice std.vault.FsAccount -> std.fs.Status = {
  retainverified keeper head wrapped ciphertext accounts None
}

-- The signed policy binds the plaintext roster and its exact epoch key.
-- Validate before persistence. An idempotent fresh wrap keeps the existing
-- verified local copy, which may have different encapsulation randomness.
fn retainverified keeper ref std.vault.Link, head std.fs.Digest, wrapped str, ciphertext str, accounts slice std.vault.FsAccount, founder opt FounderCertificate -> std.fs.Status = {
  use std.fs std.vault
  if wrapped.len != WRAP || ciphertext.len > CIPHER_MAX || accounts.len < 1 || accounts.len > DEVICES then return fs.Invalid
  for j in 0..accounts.len {
    for k in 0..j {
      if blobs.same accounts[j].id accounts[k].id && blobs.same accounts[j].verifier accounts[k].verifier then return fs.Invalid
    }
  }
  let fsid = current.fs
  let active, account = vault.fsaccount keeper
  if active != vault.Ok then return fs.Denied
  let recipient = keyname fsid account.id vault.RecipientKey
  if let subject = localsubject fsid account keeper (keyname fsid account.id vault.WriterKey) recipient then {
    var verified = Policy { }
    let opened = openroster keeper recipient subject head wrapped ciphertext accounts verified
    if opened != fs.Ok then return opened
    if let proof = founder then { if !certifies verified proof then return fs.Denied }
    let k = rosterkey fsid head subject
    var header = arr 16 byte
    let existing = recordread k 0 header[0..0]
    if existing >= 0 then return cachedroster keeper recipient subject head
    if existing != -66 then return status (blobs.failure existing)
    store header 0 (load u64 "GRDNRST1" 0)
    store header 8 (u32 accounts.len)
    store header 12 (u32 ciphertext.len)
    var bytes = buffer byte
    append bytes header
    for a in accounts { append bytes (encode a) }
    append bytes wrapped
    append bytes ciphertext
    let saved = write k bytes true
    if saved == fs.Ok then current.history[slot current head] = verified
    return saved
  }
  fs.Denied
}

fn cachedroster keeper ref std.vault.Link, recipient str, id std.fs.Digest, head std.fs.Digest -> std.fs.Status = {
  use std.fs
  let k = rosterkey current.fs head id
  var header = arr 16 byte
  let size = recordread k 0 header
  if size == -66 then return fs.Unavailable
  if size < 0 then return status (blobs.failure size)
  let n = int (load u32 header 8)
  let cipher = int (load u32 header 12)
  let offset = 16 + 48 * n
  if !blobs.same header[0..8] "GRDNRST1" || n < 1 || n > DEVICES || cipher < box.HEADER + 17 || cipher > CIPHER_MAX || size != offset + WRAP + cipher then return fs.Damaged
  var bytes = buffer byte
  for _ in 0..size - 16 { push bytes 0 }
  let fetched = archive.readexact k 16 bytes size
  if fetched != fs.Ok then return fetched
  var accounts = buffer std.vault.FsAccount
  for j in 0..n {
    let pos = 48 * j
    push accounts (try decode std.vault.FsAccount bytes[pos..pos + 48])
  }
  let start = offset - 16
  var verified = Policy { }
  let opened = openroster keeper recipient id head bytes[start..start + WRAP] bytes[start + WRAP..bytes.len] accounts verified
  if opened == fs.Ok then current.history[slot current head] = verified
  opened
}

-- The vault checks the live selection and sealed row versions in one call.
-- Sandwich discovery between matching stamps so concurrently replaced keys
-- cannot populate the cache with an identity from an earlier generation.
fn identify keeper ref std.vault.Link, s ref Subject -> bool = {
  use std.vault
  let fsid = current.fs
  if s.valid && blobs.same s.fsid fsid then {
    let status, live = vault.fsstamp keeper s.account.id s.writer s.recipient
    if status == vault.Ok && blobs.same live.revision s.stamp.revision then return true
  }
  s.valid = false
  let status, identity = vault.fsaccount keeper
  if status != vault.Ok then return false
  let writer = keyname fsid identity.id vault.WriterKey
  let recipient = keyname fsid identity.id vault.RecipientKey
  let began, before = vault.fsstamp keeper identity.id writer recipient
  if began != vault.Ok then return false
  if let id = localsubject fsid identity keeper writer recipient then {
    let done, after = vault.fsstamp keeper identity.id writer recipient
    if done != vault.Ok || !blobs.same before.revision after.revision then return false
    s = Subject { true, fsid, identity, id, writer, recipient, after }
    return true
  }
  false
}

-- A cached subject can exercise its grant only on the fully installed head.
fn mountedgrant s Subject, scope int, writing bool -> std.fs.Status = {
  use std.fs
  if !s.valid || !current.pinned || !blobs.same s.fsid current.fs || pending || epoch_archive.fence != fs.Ok then return fs.Denied
  if let e = access current s.id then {
    let p = ref current.history[current.count - 1]
    if !blobs.same p.openedfor s.id || !blobs.same p.head epoch_archive.selected.head || !blobs.same e.account s.account.id || writing && e.role != Writer then return fs.Denied
    return tree.access (tree.byid e.scope) (tree.byid scope)
  }
  fs.Denied
}

-- Capture the proposed edit before the vault call. A change of account,
-- enrolled keys or membership head while signing invalidates the result.
fn signedgroup s Subject, head std.fs.Digest, mount std.fs.Epoch, scope int, source int, event str, objects slice std.fs.Digest, keeper ref std.vault.Link, out ref buffer byte -> std.fs.Status = {
  use std.fs std.vault
  if event.len < 152 || event.len > epoch_wire.BYTES || scope < 1 || source < IMPORT then return fs.Invalid
  if !blobs.same head epoch_archive.selected.head || mountedgrant s scope true != fs.Ok then return fs.Denied
  let h = try decode epoch_wire.Header event[0..96]
  let e = try decode epoch_wire.Edit event[96..152]
  let prefix = author current.fs s.id mount
  if h.magic != load u64 "GRDNEPC1" 0 || h.kind != 2 || !blobs.same h.fs current.fs || !blobs.same h.epoch head || e.stamp.seq == 0 || e.stamp.replica[0] != prefix[0] || e.stamp.replica[1] != prefix[1] || e.author != prefix[0] then return fs.Invalid
  var body = buffer byte
  if source > 0 then append body (encode source)
  if objects.len > epoch_wire.MEMBER_FACTS then return fs.Invalid
  append body (encode objects.len)
  for id in objects { append body id }
  append body event[96..event.len]
  let statement = Statement { statementmagic source, current.fs, head, s.account.id, s.id, mount, scope, e.stamp.seq, sha256 body }
  let header = encode statement
  let status, sig = vault.fssign keeper s.writer vault.WriterKey (sha256 header)
  if status != vault.Ok then return if status == vault.Full then fs.Full else fs.Denied
  let fresh = writerstamp s head scope keeper
  if fresh != fs.Ok then return fresh
  trim out
  append out header
  append out sig
  append out body
  fs.Ok
}

fn writerstamp s Subject, head std.fs.Digest, scope int, keeper ref std.vault.Link -> std.fs.Status = {
  use std.fs
  let checked, now = std.vault.fsstamp keeper s.account.id s.writer s.recipient
  if checked != std.vault.Ok || !blobs.same now.revision s.stamp.revision || !blobs.same now.selection s.stamp.selection then return fs.Denied
  if !blobs.same head epoch_archive.selected.head || mountedgrant s scope true != fs.Ok then return fs.Conflict
  fs.Ok
}

fn grant keeper ref std.vault.Link, s ref Subject, scope int, writing bool -> std.fs.Status = {
  use std.fs
  if !identify keeper s then return fs.Denied
  let first = copy s
  var opened = false
  for i in 0..current.count {
    if current.history[i].complete && blobs.same current.history[i].openedfor first.id then continue
    let head = current.history[i].head
    let found = cachedroster keeper first.recipient first.id head
    if found != fs.Ok then return if found == fs.Unavailable then fs.Denied else found
    opened = true
  }
  if opened && (!identify keeper s || !blobs.same first.id s.id || !blobs.same first.account.verifier s.account.verifier || !blobs.same first.stamp.selection s.stamp.selection) then return fs.Denied
  mountedgrant (copy s) scope writing
}

fn permits c ref Custody, scope int, payload bool, writing bool -> std.fs.Status = {
  use std.fs
  if !current.pinned then return fs.Ok
  if payload || pending || current.forked || current.count == 0 || epoch_archive.fence != fs.Ok then return fs.Denied
  if let held = c.link then {
    var keeper = held
    let result = grant keeper (ref c.subject) scope writing
    c.link = Some keeper
    return result
  }
  fs.Denied
}

-- Each row is an owner-signed 3,469-byte policy followed by the signed
-- close's canonical members. Policy evidence is durable before its derived
-- archive row. Replaying a surviving intent finishes a torn publication.
const SIGNED int = RECORD + SIG

const POLICY_MAX int = SIGNED + epoch_wire.STATEMENTS * 56

fn policykey number u64, fork bool -> std.fs.Digest = {
  var key = arr 33 byte
  store key 0 (load u64 "GRDNPLY1" 0)
  store key 8 current.fs
  store key 24 number
  key[32] = if fork then 1 else 0
  sha256 key
}

fn putpolicy signed str, close str, fork bool -> std.fs.Status = {
  let number = load u64 signed 24
  let k = policykey number fork
  var header = arr RECORD byte
  let size = recordread k 0 header
  if size >= 0 then {
    if size != signed.len + close.len || !blobs.same header signed[0..RECORD] then return std.fs.Conflict
    return std.fs.Ok
  }
  if size != -66 then return status (blobs.failure size)
  var bytes = buffer byte
  append bytes signed
  append bytes close
  write k bytes true
}

fn acceptpolicy signed str, close str, replay bool -> std.fs.Status = {
  use std.fs
  var next = Policy { }
  var event = buffer byte
  let result = policy current signed close next event
  if result != fs.Ok then {
    if result == fs.Conflict && current.forked && !replay && blobs.same current.fork signed then {
      let saved = putpolicy signed close true
      if saved != fs.Ok then return saved
    }
    return result
  }
  let advancing = int next.record.number == current.count + 1
  let present = epoch_archive.contains event
  var remote = Saved { }
  if !present then {
    let ready = epoch_archive.prepare event
    if ready != fs.Ok then return ready
  }
  if !replay then {
    let saved = putpolicy signed close false
    if saved != fs.Ok && !present then epoch_archive.discard ()
    if saved == fs.Conflict && advancing then {
      current.fork = try decode arr 3469 byte signed
      current.forked = true
      let witness = putpolicy signed close true
      return if witness == fs.Ok then fs.Conflict else witness
    }
    if saved != fs.Ok then return saved
  }
  if advancing then {
    pending = true
    pendinghead = next.head
  }
  if !present then {
    let accepted = epoch_archive.install remote true
    if accepted != fs.Ok then {
      epoch_archive.discard ()
      return accepted
    }
  }
  let done = install current next
  if done == fs.Ok && pending && blobs.same pendinghead next.head then pending = false
  done
}

fn replay -> std.fs.Status = {
  use std.fs
  if !current.pinned then return fs.Ok
  var packet = arr POLICY_MAX byte
  for i in 1..epoch_wire.CLOSES + 2 {
    let key = policykey (u64 i) false
    var n = recordread key 0 packet[0..0]
    if n == -66 && i > 1 then {
      let grant = reader.restore i
      if grant == fs.Missing then return fs.Ok
      if grant != fs.Ok then return grant
      n = recordread key 0 packet[0..0]
      if n == -66 then return fs.Damaged
    }
    if n == -66 then return fs.Ok
    if n < 0 then return status (blobs.failure n)
    if n < SIGNED || n > POLICY_MAX then return fs.Damaged
    let read = archive.readexact key 0 packet[0..n] n
    if read != fs.Ok then return read
    if load u64 packet 24 != u64 i then return fs.Damaged
    let applied = acceptpolicy packet[0..SIGNED] packet[SIGNED..n] true
    if applied != fs.Ok then return applied
    let witness = policykey (u64 i) true
    let other = recordread witness 0 packet[0..0]
    if other == -66 then continue
    if other < 0 then return status (blobs.failure other)
    if other < SIGNED || other > POLICY_MAX then return fs.Damaged
    let evidence = archive.readexact witness 0 packet[0..other] other
    if evidence != fs.Ok then return evidence
    if load u64 packet 24 != u64 i then return fs.Damaged
    let fork = acceptpolicy packet[0..SIGNED] packet[SIGNED..other] true
    return if fork == fs.Conflict && current.forked then fs.Conflict else fs.Damaged
  }
  fs.Ok
}

-- File workers encrypt their own drafts. The mount verifies grants and
-- publishes signed statements. A reply stays bound to its selected head.
type Verdict = rec
  status std.fs.Status,
  head std.fs.Digest,
  selection std.fs.Digest,
  domain private_blob.Domain,
  assigned opt shared.Assignment,
  first int,
  last int,
  stamp std.fs.Token,
  signed int,
  proof opt cap Memory

type Closing = rec
  file std.fs.Token,
  id std.fs.RequestId,
  flags int,
  descriptor std.fs.BlobInfo,
  retained bool,
  selection std.fs.Digest,
  staged opt private_blob.Staged

type Removal = rec
  file std.fs.Token,
  id std.fs.RequestId,
  selection std.fs.Digest,
  records int

type Check = rec
  scope int,
  payload bool,
  writing bool,
  owner int,
  answer wchan Verdict,
  save opt Closing,
  reading opt std.fs.Token,
  keys bool,
  removal opt Removal,
  importing opt copy_import.Request,
  scratch opt cap Memory

type Gate = rec
  out opt wchan Check,
  transfer shared.Client,
  owner int,
  bound bool,
  retired bool,
  selection std.fs.Digest

fn readassignment keeper ref std.vault.Link, subject Subject, owner int, scope int, file std.fs.Token -> Verdict = {
  var a = shared.Assignment { owner = owner, file = file, head = epoch_archive.selected.head }
  if !shared.live a || mountedgrant subject scope false != std.fs.Ok then return Verdict { status = std.fs.Denied }
  let i = fs.slot owner file
  if files[i].target < 0 then return Verdict { status = std.fs.Missing }
  let v = tree.versionat files[i].target files[i].generation
  if v == 0 then return Verdict { status = std.fs.Missing }
  let group = projection.versions[v - 1].bodygroup
  let info = projection.versions[v - 1].info
  let found = recovery.assignment keeper subject group info.file info.descriptor a
  if found != std.fs.Ok then return Verdict { status = found }
  let checked, stamp = std.vault.fsstamp keeper subject.account.id subject.writer subject.recipient
  if checked != std.vault.Ok || !blobs.same stamp.revision subject.stamp.revision || !blobs.same stamp.selection subject.stamp.selection || !shared.live a || mountedgrant subject scope false != std.fs.Ok then return Verdict { status = std.fs.Denied }
  Verdict { assigned = Some a }
}

fn decide c ref Custody, incoming Check -> std.fs.Status = {
  use std.fs
  var request = incoming
  if let file = request.reading then {
    var reply = Verdict { status = fs.Denied }
    if let held = c.link then {
      var keeper = held
      reply = readassignment keeper c.subject request.owner request.scope file
      c.link = Some keeper
    }
    let result = reply.status
    let _ = send request.answer reply
    return result
  }
  if let importing = request.importing then {
    var verdict = Verdict { status = fs.Denied }
    if let held = c.link then {
      var keeper = held
      if let memory = request.scratch then {
        verdict.status = if let stage = map memory then copy_import.authorize keeper c.subject request.owner request.scope importing stage verdict else fs.Full
      }
      c.link = Some keeper
    }
    let result = verdict.status
    let _ = send request.answer verdict
    return result
  }
  var domain = private_blob.Domain { }
  let status = if let removal = request.removal then {
    if let held = c.link then {
      var keeper = held
      let removed = commitdelete keeper c.subject request.owner request.scope removal
      c.link = Some keeper
      removed
    } else fs.Denied
  } else if let save = request.save then {
    if let held = c.link then {
      var keeper = held
      let written = if request.keys then closekeys keeper c.subject request.owner request.scope save domain else commit keeper c.subject request.owner request.scope save
      c.link = Some keeper
      written
    } else fs.Denied
  } else permits c request.scope request.payload request.writing
  let selection = if c.subject.valid then c.subject.stamp.selection else arr 32 byte
  let _ = send request.answer Verdict { status = status, head = epoch_archive.selected.head, selection = selection, domain = domain }
  status
}

fn fetchbody gate ref Gate, scope int, file std.fs.Token -> std.fs.Status = {
  use std.fs
  if gate.retired || !gate.bound then return fs.Denied
  if let port = gate.out then {
    gate.out = Some (clone port)
    let reply, result = channel Verdict 1
    if send port Check { scope = scope, owner = gate.owner, reading = Some file, answer = reply } then if let v = recv result then {
      if v.status != fs.Ok then return v.status
      if let assigned = v.assigned then {
        let fetched = shared.recover (ref gate.transfer) assigned
        let access = check gate scope false false
        if access != fs.Ok then return access
        return fetched
      }
    }
  }
  fs.Unavailable
}

fn check gate ref Gate, scope int, payload bool, writing bool -> std.fs.Status = {
  use std.fs
  if gate.retired then return fs.Denied
  if !current.pinned then {
    gate.bound = true
    return fs.Ok
  }
  if let port = gate.out then {
    gate.out = Some (clone port)
    let answer, result = channel Verdict 1
    if send port Check { scope = scope, payload = payload, writing = writing, owner = gate.owner, answer = answer } then if let v = recv result then {
      if current.forked || pending || epoch_archive.fence != fs.Ok || !blobs.same v.head epoch_archive.selected.head then return fs.Denied
      if gate.bound && !blobs.same gate.selection v.selection then {
        gate.retired = true
        return fs.Denied
      }
      if v.status == fs.Ok then {
        gate.selection = v.selection
        gate.bound = true
      }
      return v.status
    }
  }
  fs.Denied
}

-- Capture the namespace the request observed before the custody worker
-- checks its handle and grant and requests a writer signature.
fn remove gate ref Gate, grant int, file std.fs.Token, id std.fs.RequestId -> std.fs.Status = {
  if !gate.bound || gate.retired || !current.pinned then return std.fs.Denied
  if let port = gate.out then {
    gate.out = Some (clone port)
    let answer, result = channel Verdict 1
    let removal = Removal { file, id, gate.selection, epoch_archive.records.len }
    if send port Check { scope = grant, writing = true, owner = gate.owner, answer = answer, removal = Some removal } then if let v = recv result then return v.status
  }
  std.fs.Denied
}

fn commitdelete keeper ref std.vault.Link, subject Subject, owner int, grant int, removal Removal -> std.fs.Status = {
  if !authorized owner || !blobs.same removal.selection subject.stamp.selection || mountedgrant subject grant true != std.fs.Ok then return std.fs.Denied
  let prior = receipt grant removal.id
  if prior != 0 then return if history[prior - 1].op == std.fs.DELETE then std.fs.Ok else std.fs.Conflict
  let i = fs.slot owner removal.file
  if i < 0 then return std.fs.Stale
  if removal.records != epoch_archive.records.len then return std.fs.Conflict
  let f = ref files[i]
  if f.mode != std.fs.READ then return std.fs.Invalid
  let scope = tree.byid grant
  let access = fs.current scope f true
  if access != std.fs.Ok then return access
  let allowed = tree.bindingcheck scope f.node (-1) (-1) 0
  if allowed != std.fs.Ok then return allowed
  if history.len == GENERATIONS || serial == 18446744073709551615 then return std.fs.Full
  serial = serial + 1
  let head = epoch_archive.selected.head
  let stamp = std.fs.Token { author filesystem subject.id epoch, serial }
  var saved = Saved { grant = grant, request = removal.id, op = std.fs.DELETE, stamp = stamp, sync = true }
  var event = buffer byte
  let proposed = propose i 0 saved event
  if proposed != std.fs.Ok then return proposed
  let key, working = std.vault.fsworking keeper head std.vault.GroupKey
  if key != std.vault.Ok then return std.fs.Denied
  var objects = buffer 1 std.fs.Digest
  var signed = buffer byte
  let valid = signedgroup subject head epoch grant 0 event objects keeper signed
  if valid != std.fs.Ok then return valid
  if removal.records != epoch_archive.records.len || !authorized owner || fs.slot owner removal.file != i then return std.fs.Conflict
  var staged = private_blob.Staged { }
  storegroup working head signed saved i false staged
}

fn closekeys keeper ref std.vault.Link, subject Subject, owner int, grant int, save Closing, out ref private_blob.Domain -> std.fs.Status = {
  if !authorized owner || !blobs.same save.selection subject.stamp.selection || mountedgrant subject grant true != std.fs.Ok then return std.fs.Denied
  let i = fs.slot owner save.file
  if i < 0 || files[i].fields & archive.BODY == 0 || !blobs.same files[i].membership epoch_archive.selected.head then return std.fs.Conflict
  let head = files[i].membership
  let checked, domain = private_blob.keys keeper head filesystem head
  if checked != std.vault.Ok then return std.fs.Denied
  out = domain
  std.fs.Ok
}

fn closecheck gate ref Gate, scope int, save Closing, keys bool -> Verdict = {
  if let port = gate.out then {
    gate.out = Some (clone port)
    let answer, result = channel Verdict 1
    if send port Check { scope = scope, writing = true, owner = gate.owner, answer = answer, save = Some save, keys = keys } then if let v = recv result then return v
  }
  Verdict { status = std.fs.Denied }
}

-- File-sized work runs on the originating session. Other grants and
-- attachments can continue while it stages ciphertext one chunk at a time.
fn close gate ref Gate, scope int, request Closing -> std.fs.Status = {
  if !gate.bound || gate.retired || !current.pinned then return std.fs.Denied
  let i = fs.slot gate.owner request.file
  if i < 0 then return std.fs.Conflict
  var save = request
  if files[i].fields & archive.BODY != 0 then {
    let keys = closecheck gate scope save true
    if keys.status != std.fs.Ok then return keys.status
    if !authorized gate.owner || fs.slot gate.owner save.file != i || !blobs.same keys.selection gate.selection || !blobs.same keys.domain.epoch epoch_archive.selected.head then return std.fs.Conflict
    let f = ref files[i]
    f.cipherdraft = true
    f.hashstate = Hashing
    var domain = keys.domain
    var staged = private_blob.Staged { }
    let ready = private_blob.stage domain i gate.owner save.file save.descriptor staged
    let retired = f.hashstate == Retired
    f.hashstate = Idle
    if retired then return std.fs.Denied
    if ready != std.fs.Ok then return ready
    save.staged = Some staged
  }
  let final = closecheck gate scope save false
  final.status
}

fn groupkey fsid arr 16 byte, digest std.fs.Digest -> std.fs.Digest = {
  var key = buffer byte
  append key "garden.fs.local.group.v1"
  append key fsid
  append key digest
  sha256 key
}

fn commit keeper ref std.vault.Link, subject Subject, owner int, grant int, closing Closing -> std.fs.Status = {
  if !authorized owner || !blobs.same closing.selection subject.stamp.selection || mountedgrant subject grant true != std.fs.Ok then return std.fs.Denied
  let i = fs.slot owner closing.file
  let scope = tree.byid grant
  if i < 0 || scope < 0 || receipt grant closing.id != 0 then return std.fs.Conflict
  let f = ref files[i]
  var info = std.fs.FileInfo { filesystem = filesystem }
  var first = 0
  let checked = checkclose scope f info first
  if checked != std.fs.Ok then return checked
  if first > 0 then {
    let entry = try access current subject.id
    let extra = info.file - first
    if first < entry.first then first = entry.first
    let last = if lastid < entry.last then lastid else entry.last
    if first > last || extra > last - first then return std.fs.Full
    info.file = first + extra
  }
  if f.fields & archive.BODY != 0 then {
    info.descriptor = closing.descriptor
    info.blob = sha256 info.descriptor
  }
  let head = f.membership
  let records = epoch_archive.records.len
  info.revision = std.fs.Token { author filesystem subject.id epoch, closing.file.serial }
  var saved = Saved { info = info, request = closing.id, grant = grant, session = owner, closed = closing.file, sync = closing.flags != 0 }
  var event = buffer byte
  let proposed = propose i first saved event
  if proposed != std.fs.Ok then return proposed
  if event.len == 0 then {
    let live = writerstamp subject head grant keeper
    if live != std.fs.Ok then return live
    if records != epoch_archive.records.len || !authorized owner || fs.slot owner closing.file != i then return std.fs.Conflict
    return epoch_archive.acknowledge saved true
  }
  let body = f.fields & archive.BODY != 0
  let key, working = std.vault.fsworking keeper head std.vault.GroupKey
  if key != std.vault.Ok then return std.fs.Denied
  var staged = private_blob.Staged { }
  var objects = buffer 1 std.fs.Digest
  if body then {
    if let prepared = closing.staged then staged = prepared else return std.fs.Invalid
    push objects (sha256 staged.descriptor)
  }
  var signed = buffer byte
  let signedstatus = signedgroup subject head epoch grant 0 event objects keeper signed
  if signedstatus != std.fs.Ok then return signedstatus
  if records != epoch_archive.records.len || !authorized owner || fs.slot owner closing.file != i then return std.fs.Conflict
  storegroup working head signed saved i closing.retained staged
}

-- Do all projection and persistence without yielding. A failed publication
-- can leave an unreachable envelope, never a receipt with missing evidence.
fn storegroup working std.fs.Digest, head std.fs.Digest, signed str, saved ref Saved, i int, retained bool, staged ref private_blob.Staged -> std.fs.Status = {
  use std.fs
  var verified = buffer byte
  let valid = statement current signed verified
  if valid != fs.Ok then return valid
  let ready = epoch_archive.prepare verified
  if ready != fs.Ok then return ready
  var result = epoch_archive.checkreceipt saved
  if result == fs.Ok && saved.op == 0 && files[i].fields & archive.BODY != 0 then {
    var preparation = blobs.Preparation { retained = retained }
    if files[i].spilled then preparation.pin = Some blobs.Pin { saved.info.blob, saved.info.descriptor, false }
    result = sealstage i (ref saved.info) saved.sync (load int saved.info.descriptor 24) preparation
    if result == fs.Ok then result = status (private_blob.install i staged saved.sync)
    if result == fs.Ok then files[i].cipherdraft = false
  }
  if result == fs.Ok then result = retaingroup working head signed saved.sync
  if result == fs.Ok then result = epoch_archive.install saved true
  if result != fs.Ok then epoch_archive.discard ()
  result
}

fn retaingroup working std.fs.Digest, head std.fs.Digest, signed str, sync bool -> std.fs.Status = {
  var sealed = buffer byte
  if box.sealkey working filesystem head box.Group signed sealed != std.vault.Ok then return std.fs.Unavailable
  write (groupkey filesystem (sha256 signed[0..STATEMENT])) sealed sync
}

-- The publication encoder's temporary rows are shared. Finish copying the
-- proposal before yielding to the vault or another file worker.
fn propose i int, first int, saved ref Saved, event ref buffer byte -> std.fs.Status = {
  let f = ref files[i]
  var command = if saved.op == std.fs.DELETE then publication.bindingcmd saved.stamp f.node (-1) "" (-1) 0 else publication.closecmd f.parent f.path first f.fields saved
  epoch_archive.proposal command saved (arr 32 byte) event
}
