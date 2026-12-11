-- The account authority supplies each verifier independently of the invitation.
type Role = enum#u32 Reader#1 | Writer#2

type Enrollment = rec
  account arr 16 byte,
  writer arr 1952 byte,
  recipient arr 1216 byte,
  certificate arr 64 byte,
  role Role,
  reserved u32,
  scope int,
  first int,
  last int

type Device = rec id std.fs.Digest, entry Enrollment, verifier arr 32 byte

type Record = rec
  magic u64,
  fs arr 16 byte,
  number u64,
  previous std.fs.Digest,
  close std.fs.Digest,
  roster std.fs.Digest,
  commitment std.fs.Digest

type Policy = rec
  head std.fs.Digest,
  record Record,
  closed slice epochs.Key,
  devices slice Device,
  complete bool,
  openedfor std.fs.Digest

type State = rec
  fs arr 16 byte,
  origin arr 16 byte,
  floor std.fs.Digest,
  pinned bool,
  owner arr 1952 byte,
  history arr 17 Policy,
  count int,
  forked bool,
  fork arr 3469 byte

const DEVICES int = 16
const ENTRY int = 3280
const RECORD int = 160
const SIG int = 3309

fn append out ref buffer byte, value str = { for b in value { push out b } }

fn credential fsid arr 16 byte, account arr 16 byte, writer str, recipient str -> std.fs.Digest = {
  var body = buffer byte
  append body "garden.fs.device.v1"
  append body fsid
  append body account
  append body (sha256 writer)
  append body (sha256 recipient)
  sha256 body
}

-- Only the mounted filesystem receives the vault link which may attest an
-- account. Copy each public key into the credential before the next call.
fn enrolllocal fsid arr 16 byte, keeper ref std.vault.Link, writer str, recipient str, entry ref Enrollment -> std.vault.Status = {
  use std.vault
  let status, account = vault.fsaccount keeper
  if status != vault.Ok then return status
  let first, signing = vault.fspublic keeper writer vault.WriterKey
  if first != vault.Ok then return first
  if signing.len != entry.writer.len then return vault.Damaged
  entry.writer = try decode arr 1952 byte signing
  let second, wrapping = vault.fspublic keeper recipient vault.RecipientKey
  if second != vault.Ok then return second
  if wrapping.len != entry.recipient.len then return vault.Damaged
  entry.recipient = try decode arr 1216 byte wrapping
  let id = credential fsid account.id entry.writer entry.recipient
  let attested, certificate = vault.fsattest keeper account vault.Device id
  if attested != vault.Ok then return attested
  entry.account = account.id
  entry.certificate = certificate
  vault.Ok
}

-- A local grant must match the current account and both private key slots.
fn localsubject fsid arr 16 byte, account std.vault.FsAccount, keeper ref std.vault.Link, writer str, recipient str -> opt std.fs.Digest = {
  use std.vault
  let one, public = vault.fspublic keeper writer vault.WriterKey
  if one != vault.Ok || public.len != 1952 then return None
  let signing = try decode arr 1952 byte public
  let two, wrapping = vault.fspublic keeper recipient vault.RecipientKey
  if two != vault.Ok || wrapping.len != 1216 then return None
  let id = credential fsid account.id signing wrapping
  let checked, live = vault.fsaccount keeper
  if checked != vault.Ok || !blobs.same live.id account.id || !blobs.same live.verifier account.verifier then return None
  Some id
}

-- The nonce travels only inside a one-use hybrid challenge to this recipient.
-- The verifier obtains the account public key and owner scope independently.
fn challenge fsid arr 16 byte, account arr 16 byte, writer str, recipient str, ownerkey str, nonce std.fs.Digest -> std.fs.Digest = {
  var body = buffer byte
  append body "garden.fs.enroll.v1"
  append body fsid
  append body account
  append body (sha256 writer)
  append body (sha256 recipient)
  append body (sha256 ownerkey)
  append body nonce
  sha256 body
}

fn possession fsid arr 16 byte, account std.vault.FsAccount, writer str, recipient str, ownerkey str, nonce std.fs.Digest, accountsig str, writersig str -> bool = {
  if writer.len != 1952 || recipient.len != 1216 || ownerkey.len != 1952 || blobs.same nonce (arr 32 byte) then return false
  let digest = challenge fsid account.id writer recipient ownerkey nonce
  std.quic.ed25519.verify account.verifier (std.vault.fsproof std.vault.Possession account.id digest) accountsig && std.mldsa.verify writer (std.vault.fsdomain std.vault.WriterKey) digest writersig
}

-- One outstanding challenge belongs to the owner operation that issued it.
-- Its digest commits to the private nonce. A reboot discards the challenge.
type Pending = rec
  live bool,
  account std.vault.FsAccount,
  context std.fs_wrap.Context,
  digest std.fs.Digest

fn sealchallenge fsid arr 16 byte, ownerkey str, account std.vault.FsAccount, e ref Enrollment, pending ref Pending, wrapped view byte -> bool = {
  if pending.live || ownerkey.len != 1952 || !blobs.same e.account account.id then return false
  let subject = credential fsid account.id e.writer e.recipient
  if !std.quic.ed25519.verify account.verifier (std.vault.fsproof std.vault.Device account.id subject) e.certificate then return false
  var ctx = std.fs_wrap.Context { fsid, sha256 ownerkey, subject, std.fs_wrap.ENROLL_NONCE }
  var nonce = arr 32 byte
  var coins = arr 64 byte
  let sent = randombytes nonce && randombytes coins && std.fs_wrap.sealchallenge e.recipient ctx coins nonce wrapped
  if sent then pending = Pending { true, account, ctx, challenge fsid account.id e.writer e.recipient ownerkey nonce }
  erasebytes coins
  erasebytes nonce
  sent
}

type Answer = rec account arr 64 byte, writer arr 3309 byte

-- The recipient pins the invitation before answering and signs only for the
-- filesystem and owner it accepted. An account switch invalidates the proof.
fn answerchallenge state ref State, keeper ref std.vault.Link, writer str, recipient str, e ref Enrollment, wrapped str, out ref Answer -> std.vault.Status = {
  use std.vault
  if !state.pinned then return vault.Invalid
  let status, account = vault.fsaccount keeper
  if status != vault.Ok then return status
  if !blobs.same account.id e.account then return vault.Invalid
  let subject = credential state.fs account.id e.writer e.recipient
  var ctx = std.fs_wrap.Context { state.fs, sha256 state.owner, subject, std.fs_wrap.ENROLL_NONCE }
  let opened, nonce = vault.fschallenge keeper recipient ctx wrapped
  if opened != vault.Ok then return opened
  let digest = challenge state.fs account.id e.writer e.recipient state.owner nonce
  let signed, sig = vault.fssign keeper writer vault.WriterKey digest
  if signed != vault.Ok then return signed
  if sig.len != 3309 then return vault.Damaged
  let proof = try decode arr 3309 byte sig
  let attested, certificate = vault.fsattest keeper account vault.Possession digest
  if attested != vault.Ok then return attested
  out = Answer { certificate, proof }
  vault.Ok
}

-- Consume the challenge synchronously before the owner publishes the roster.
fn consume pending ref Pending, e ref Enrollment, answer ref Answer -> bool = {
  if !pending.live || !blobs.same pending.account.id e.account then return false
  let subject = credential pending.context.filesystem e.account e.writer e.recipient
  if !blobs.same pending.context.recipient subject then return false
  if !std.quic.ed25519.verify pending.account.verifier (std.vault.fsproof std.vault.Possession e.account pending.digest) answer.account then return false
  if !std.mldsa.verify e.writer (std.vault.fsdomain std.vault.WriterKey) pending.digest answer.writer then return false
  pending = Pending { }
  true
}

fn invitation fsid arr 16 byte, account arr 16 byte, ownerkey str, floor std.fs.Digest -> buffer byte = {
  var body = buffer byte
  append body "GRDNINV1"
  append body fsid
  append body account
  append body ownerkey
  append body floor
  body
}

fn invitelocal fsid arr 16 byte, floor std.fs.Digest, keeper ref std.vault.Link, owner str, out ref buffer byte -> std.vault.Status = {
  use std.vault
  let status, account = vault.fsaccount keeper
  if status != vault.Ok then return status
  let found, public = vault.fspublic keeper owner vault.OwnerKey
  if found != vault.Ok then return found
  if public.len != 1952 then return vault.Damaged
  var body = invitation fsid account.id public floor
  let attested, sig = vault.fsattest keeper account vault.Invitation (sha256 body)
  if attested != vault.Ok then return attested
  append body sig
  out = body
  vault.Ok
}

-- The account signs the invitation digest under the Invitation proof purpose.
-- The trusted invitation flow checks the owner's account identity before pin.
fn pin state ref State, account std.vault.FsAccount, bytes str -> std.fs.Status = {
  use std.fs
  if bytes.len != 2088 || !blobs.same bytes[0..8] "GRDNINV1" || !blobs.same bytes[24..40] account.id || blobs.same bytes[8..24] (arr 16 byte) then return fs.Invalid
  if !std.quic.ed25519.verify account.verifier (std.vault.fsproof std.vault.Invitation account.id (sha256 bytes[0..2024])) bytes[2024..2088] then return fs.Denied
  if blobs.same bytes[1992..2024] (arr 32 byte) then return fs.Invalid
  if state.pinned then return if blobs.same state.owner bytes[40..1992] && blobs.same state.fs bytes[8..24] && blobs.same state.origin account.id && blobs.same state.floor bytes[1992..2024] then fs.Ok else fs.Conflict
  state.floor = try decode fs.Digest bytes[1992..2024]
  state.origin = account.id
  state.fs = try decode arr 16 byte bytes[8..24]
  state.owner = try decode arr 1952 byte bytes[40..1992]
  state.pinned = true
  fs.Ok
}

fn slot state ref State, head std.fs.Digest -> int = {
  for i in 0..state.count { if blobs.same state.history[i].head head then return i }
  -1
}

fn device p ref Policy, id std.fs.Digest -> int = {
  for i in 0..p.devices.len { if blobs.same p.devices[i].id id then return i }
  -1
}

fn author fsid arr 16 byte, id std.fs.Digest, mount std.fs.Epoch -> std.fs.Epoch = {
  var body = buffer byte
  append body "garden.fs.author.v1"
  append body fsid
  append body id
  append body (encode mount)
  let d = sha256 body
  try decode std.fs.Epoch d[0..16]
}

-- The roster and the close are separate objects so excluded devices can verify
-- the closing decision without the next epoch's roster or working keys.
fn policy state ref State, signed str, close str, next ref Policy, event ref buffer byte -> std.fs.Status = {
  use std.fs
  if signed.len != RECORD + SIG || close.len % 56 != 0 || close.len / 56 > epoch_wire.STATEMENTS || !state.pinned then return fs.Invalid
  let r = try decode Record signed[0..RECORD]
  if r.magic != load u64 "GRDNPOL1" 0 || !blobs.same r.fs state.fs || !blobs.same r.fs filesystem || !blobs.same r.close (sha256 close) || r.number == 0 || r.number > u64 (epoch_wire.CLOSES + 1) then return fs.Damaged
  let head = sha256 signed[0..RECORD]
  if !std.mldsa.verify state.owner (std.vault.fsdomain std.vault.OwnerKey) head signed[RECORD..signed.len] then return fs.Denied
  let i = int r.number - 1
  if i > state.count then return fs.Unavailable
  if i == 0 then {
    if close.len != 0 || !blobs.same r.previous (arr 32 byte) then return fs.Damaged
  } else if !blobs.same r.previous state.history[i - 1].head then return fs.Stale
  if state.forked then return fs.Conflict
  var keys = buffer epochs.Key
  for j in 0..close.len / 56 {
    let pos = j * 56
    let k = try decode epochs.Key close[pos..pos + 56]
    if k.publication.serial == 0 || j > 0 && resolver.names.compare close[pos - 56..pos - 32] close[pos..pos + 24] >= 0 then return fs.Damaged
    push keys k
  }
  for j in 0..i {
    if blobs.same r.commitment state.history[j].record.commitment then return fs.Denied
  }
  if i < state.count && !blobs.same state.history[i].head head then {
    state.fork = try decode arr 3469 byte signed
    state.forked = true
    return fs.Conflict
  }
  if i > 0 then {
    event = epoch_wire.close r.previous epochs.Close { head, keys }
  } else {
    event = epoch_wire.founding head
  }
  next = if i < state.count then state.history[i] else Policy { head = head, record = r, closed = keys }
  fs.Ok
}

-- The caller commits the received signed record and archive event and calls
-- install on the same serialized path. Replaying a known head is idempotent.
fn install state ref State, next ref Policy -> std.fs.Status = {
  use std.fs
  if state.forked then return fs.Conflict
  let i = int next.record.number - 1
  if i >= 0 && i < state.count then return if blobs.same next.head state.history[i].head then fs.Ok else fs.Conflict
  if i != state.count || i > epoch_wire.CLOSES || !blobs.same state.fs next.record.fs || i > 0 && !blobs.same state.history[i - 1].head next.record.previous then return fs.Stale
  state.history[state.count] = copy next
  state.count = state.count + 1
  fs.Ok
}

fn overlap a Enrollment, b Enrollment -> bool = a.role == Writer && b.role == Writer && a.first <= b.last && b.first <= a.last

-- Historical rosters give disjoint grants across transitions and prevent a
-- later account from taking over an existing device key.
fn readroster state ref State, i int, digest std.fs.Digest, bytes str, accounts slice std.vault.FsAccount, members ref buffer DEVICES Device -> std.fs.Status = {
  use std.fs
  if state.forked then return fs.Conflict
  if i < 0 || i > state.count || i >= state.history.len then return fs.Unavailable
  if accounts.len > DEVICES || bytes.len < 16 || bytes.len > 16 + DEVICES * ENTRY || !blobs.same bytes[0..8] "GRDNROS1" then return fs.Invalid
  let n = int (load u32 bytes 8)
  if n < 1 || n > DEVICES || bytes.len != 16 + n * ENTRY || load u32 bytes 12 != 0 || !blobs.same (sha256 bytes) digest then return fs.Damaged
  for j in 0..i { if !state.history[j].complete then return fs.Unavailable }
  for j in 0..n {
    let pos = 16 + j * ENTRY
    if let e = decode Enrollment bytes[pos..pos + ENTRY] then {
      if e.reserved != 0 || blobs.same e.writer state.owner || e.scope < 1 || e.role == Reader && (e.first != 0 || e.last != 0) || e.role == Writer && (e.first < 2 || e.last < e.first) then return fs.Denied
      let id = credential state.fs e.account e.writer e.recipient
      var attested = false
      var verifier = arr 32 byte
      for a in accounts {
        if blobs.same a.id e.account && std.quic.ed25519.verify a.verifier (std.vault.fsproof std.vault.Device a.id id) e.certificate then {
          verifier = a.verifier
          attested = true
          break
        }
      }
      if !attested then return fs.Denied
      if j > 0 && resolver.names.compare members[j - 1].id id >= 0 then return fs.Damaged
      for other in members {
        if blobs.same other.entry.writer e.writer || blobs.same other.entry.recipient e.recipient || overlap other.entry e then return fs.Denied
      }
      for k in 0..i {
        for prior in state.history[k].devices {
          if overlap prior.entry e || !blobs.same prior.id id && (blobs.same prior.entry.writer e.writer || blobs.same prior.entry.recipient e.recipient) then return fs.Denied
        }
      }
      push members Device { id, e, verifier }
    } else return fs.Damaged
  }
  fs.Ok
}

fn verifyroster state ref State, head std.fs.Digest, bytes str, accounts slice std.vault.FsAccount, verified ref Policy -> std.fs.Status = {
  let i = slot state head
  if i < 0 then return std.fs.Unavailable
  var members = buffer DEVICES Device
  let status = readroster state i state.history[i].record.roster bytes accounts members
  if status != std.fs.Ok then return status
  let prior = ref state.history[i]
  verified = Policy { prior.head, prior.record, prior.closed, members, true, prior.openedfor }
  std.fs.Ok
}

fn roster state ref State, head std.fs.Digest, bytes str, accounts slice std.vault.FsAccount -> std.fs.Status = {
  var verified = Policy { }
  let result = verifyroster state head bytes accounts verified
  if result == std.fs.Ok then state.history[slot state head] = verified
  result
}

-- An addressed wrap can unlock the roster. Access to the mounted namespace
-- still requires a matching entry in its authenticated, committed roster.
fn importkey state ref State, head std.fs.Digest, id std.fs.Digest, vault ref std.vault.Link, recipient str, epochname str, wrapped str -> std.vault.Status = {
  let i = slot state head
  if state.forked || i < 0 then return std.vault.Invalid
  let p = ref state.history[i]
  if i == state.count - 1 && slot state state.floor >= 0 && p.complete && device p id < 0 then return std.vault.Invalid
  var ctx = std.fs_wrap.Context { state.fs, head, id, std.fs_wrap.EPOCH_SECRET }
  std.vault.fsimport vault recipient epochname ctx wrapped p.record.commitment
}

-- A statement contains the fixed header, ML-DSA-65 signature and group
-- body. The body carries an optional copy source, the descriptor count
-- and IDs, then the edit, dependencies and facts. SHA-256 of the header
-- names the statement across signature hedges. Header and edit must
-- carry the same publication sequence.
type Statement = rec
  magic u64,
  fs arr 16 byte,
  head std.fs.Digest,
  account arr 16 byte,
  device std.fs.Digest,
  mount std.fs.Epoch,
  scope int,
  sequence u64,
  group std.fs.Digest

const STATEMENT int = 168
const GROUP_BODY_MAX int = 16 + epoch_wire.MEMBER_FACTS * 32 + epoch_wire.BYTES - 96

-- Positive values select a same-filesystem copy's source ID.
const IMPORT int = -1

fn statementmagic source int -> u64 = if source == IMPORT then load u64 "GRDNIMP1" 0 else if source > 0 then load u64 "GRDNCOP1" 0 else load u64 "GRDNSTM1" 0

fn signedpolicy record Record, vault ref std.vault.Link, keyname str, bytes ref buffer byte -> std.vault.Status = {
  let encoded = encode record
  let status, sig = std.vault.fssign vault keyname std.vault.OwnerKey (sha256 encoded)
  if status != std.vault.Ok then return status
  var result = buffer byte
  append result encoded
  append result sig
  bytes = result
  std.vault.Ok
}

-- A destination parent can itself be born in this group. Follow only births,
-- then demand physical containment in the author's exact snapshot.
fn inside rows view resolver.Row, facts view resolver.Fact, root int, file int -> bool = {
  var id = file
  for _ in 0..facts.len + 1 {
    let j = resolver.effect facts id
    if j < 0 || facts[j].op != resolver.Birth then return publication.covered rows root id
    id = facts[j].parent
  }
  false
}

-- Reconstruct the selected physical entries from the signed dependencies.
-- An outside alias is preserved only if this exact source entry held it.
-- A one-entry copy can be shallow. A deep copy includes every child.
fn copyfacts rows view resolver.Row, facts view resolver.Fact, source int, grant int -> bool = {
  if facts.len == 0 || facts[0].op != resolver.Birth || !publication.covered rows grant source then return false
  let first = ref facts[0]
  let occupied = resolver.index.lookup rows (publication.file first.parent) first.name
  let births = if occupied == 0 then facts.len else facts.len - 1
  if births == 0 || occupied == source then return false
  if occupied != 0 && (facts[births].op != resolver.Delete || facts[births].id != occupied) then return false
  var selected = buffer int
  push selected (resolver.rowof rows (publication.file source))
  for i in 1..births {
    let f = ref facts[i]
    if f.op != resolver.Birth || f.id - first.id != i || f.parent < first.id || f.parent >= f.id then return false
    let parent = rows[selected[f.parent - first.id]].file
    let child = resolver.index.lookup rows parent f.name
    let index = resolver.rowof rows (publication.file child)
    if index < 0 then return false
    for other in selected { if other == index then return false }
    push selected index
  }
  if births > 1 then {
    var children = 0
    for row in rows {
      for i in selected { if row.parent == rows[i].file.id then children = children + 1 }
    }
    if children != births - 1 then return false
  }
  for i in 0..births {
    let old = ref rows[selected[i]].fields
    let fresh = ref facts[i].fields
    if !blobs.same old.body.bytes fresh.body.bytes || !blobs.same old.kind.bytes fresh.kind.bytes then return false
    var target = old.alias.target
    for j in 0..births {
      if resolver.samefile target rows[selected[j]].file then {
        target = publication.file facts[j].id
        break
      }
    }
    if !resolver.samefile target fresh.alias.target then return false
  }
  true
}

-- An import can create a tree of physical entries and remove the previous
-- leaf at its binding. Each new alias must point to a birth in that tree.
fn importfacts rows view resolver.Row, facts view resolver.Fact, root int -> bool = {
  if facts.len == 0 then return false
  let first = facts[0]
  if first.op != resolver.Birth || first.id <= 1 || !publication.covered rows root first.parent then return false
  let replaced = resolver.index.lookup rows (publication.file first.parent) first.name
  let count = if replaced == 0 then facts.len else facts.len - 1
  if count < 1 then return false
  if replaced != 0 then {
    if facts[count].op != resolver.Delete || facts[count].id != replaced then return false
    for row in rows { if row.parent == replaced then return false }
  }
  for i in 0..count {
    let f = facts[i]
    if f.op != resolver.Birth || f.id < first.id || f.id - first.id != i then return false
    if i > 0 && (f.parent < first.id || f.parent >= f.id) then return false
    let to = f.fields.alias.target
    if to.id != 0 && (to.fs != 1 || to.id < first.id || to.id - first.id >= count) then return false
  }
  true
}

fn scoped rows view resolver.Row, facts view resolver.Fact, save ref epochs.Save, grant Enrollment, root int, source int -> bool = {
  if !publication.covered rows grant.scope root || !resolver.validbase rows facts save.edit then return false
  if source == IMPORT && !importfacts rows facts root then return false
  if source > 0 && !copyfacts rows facts source grant.scope then return false
  for f in facts {
    let a = f.fields.alias
    let installs = f.op == resolver.Birth && source == 0 || f.op == resolver.Change && resolver.same a.stamp save.edit.stamp
    if installs && a.target.id > 0 && (a.target.fs != 1 || !publication.covered rows root a.target.id) then return false
    if f.op == resolver.Birth then {
      if f.id < grant.first || f.id > grant.last || !inside rows facts root f.parent then return false
    } else {
      let j = resolver.rowof rows (publication.file f.id)
      if j < 0 || !publication.covered rows root f.id then return false
      if f.op == resolver.Move || f.op == resolver.Delete || f.op == resolver.Fallback then {
        if !publication.covered rows root rows[j].parent then return false
      }
      if f.op == resolver.Move || f.op == resolver.Fallback then {
        if !inside rows facts root f.parent then return false
      }
    }
  }
  true
}

-- Reusing a birth remains invalid when its original row was deleted.
fn base state ref State, i int, s ref epochs.Save, facts view resolver.Fact, grant Enrollment, root int, source int -> std.fs.Status = {
  use std.fs
  if i + 1 < state.count && !epochs.contains state.history[i + 1].closed s.key then return fs.Denied
  for n in 1..i + 1 {
    for k in state.history[n].closed { if !epochs.contains s.deps k then return fs.Denied }
  }
  var groups = buffer resolver.Group
  var ready = buffer resolver.Admission
  for j in 0..s.deps.len {
    let k = s.deps[j]
    if i + 1 < state.count then {
      var selected = false
      for n in 1..i + 2 { if epochs.contains state.history[n].closed k then selected = true }
      if !selected then return fs.Denied
    }
    var found = false
    for n in 0..epoch_archive.saves.len {
      let earlier = ref epoch_archive.saves[n]
      if !epochs.same k earlier.key then continue
      let e = slot state earlier.epoch
      if e < 0 || e > i || e + 1 < state.count && !epochs.contains state.history[e + 1].closed k || !resolver.same s.edit.context[j] earlier.edit.stamp then return fs.Denied
      for dep in earlier.deps { if !epochs.contains s.deps dep then return fs.Denied }
      for m in earlier.start..earlier.start + earlier.count {
        let prev = ref publication.facts[m]
        if prev.op == resolver.Birth then for f in facts {
          if f.op == resolver.Birth && f.id == prev.id then return fs.Denied
        }
      }
      push groups (epochs.group earlier)
      push ready resolver.Ready
      found = true
      break
    }
    if !found then return fs.Unavailable
  }
  var rows = buffer resolver.Row
  var heads = buffer resolver.Head
  var work = resolver.Work { }
  if !resolver.snapshot 1 groups publication.facts ready rows heads work || !scoped rows facts s grant root source then return fs.Denied
  fs.Ok
}

-- The encrypted descriptor list precedes the edit in each signed body.
fn editoffset body str, copied bool -> int = {
  let begin = if copied then 8 else 0
  if body.len < begin + 64 || copied && load int body 0 <= 0 then return -1
  let objects = load int body begin
  let start = begin + 8
  if objects < 0 || objects > epoch_wire.MEMBER_FACTS || body.len - start < objects * 32 + 56 then return -1
  for i in 0..objects {
    let pos = start + i * 32
    if blobs.same body[pos..pos + 32] (arr 32 byte) then return -1
  }
  let tail = start + objects * 32
  if body.len - tail > epoch_wire.BYTES - 96 then -1 else tail
}

-- The local evidence decoder interns alias domains. Keep its temporary
-- table private until the archive accepts and persists the returned bytes.
fn statement state ref State, bytes str, event ref buffer byte -> std.fs.Status = {
  use std.fs
  if bytes.len < STATEMENT + SIG + 64 || bytes.len > STATEMENT + SIG + GROUP_BODY_MAX then return fs.Invalid
  let h = try decode Statement bytes[0..STATEMENT]
  let body = bytes[STATEMENT + SIG..bytes.len]
  let copied = h.magic == statementmagic 1
  let imported = h.magic == statementmagic IMPORT
  if !copied && !imported && h.magic != statementmagic 0 || !blobs.same h.fs state.fs || !blobs.same h.fs filesystem || !blobs.same h.group (sha256 body) || h.scope < 1 || h.sequence == 0 then return fs.Damaged
  if state.forked then return fs.Conflict
  let i = slot state h.head
  if i < 0 || !state.history[i].complete then return fs.Unavailable
  let p = ref state.history[i]
  let j = device p h.device
  if j < 0 then return fs.Denied
  let grant = p.devices[j].entry
  let digest = sha256 bytes[0..STATEMENT]
  if grant.role != Writer || !blobs.same grant.account h.account || !std.mldsa.verify grant.writer (std.vault.fsdomain std.vault.WriterKey) digest bytes[STATEMENT..STATEMENT + SIG] then return fs.Denied
  let start = editoffset body copied
  if start < 0 then return fs.Damaged
  let source = if copied then load int body 0 else if imported then IMPORT else 0
  let objects = load int body (if copied then 8 else 0)
  let tail = body[start..body.len]
  let e = try decode epoch_wire.Edit tail[0..56]
  let prefix = author h.fs h.device h.mount
  if e.facts > u32 epoch_wire.MEMBER_FACTS || e.stamp.replica[0] != prefix[0] || e.stamp.replica[1] != prefix[1] || e.author != prefix[0] || e.stamp.seq != h.sequence then return fs.Denied
  let eh = epoch_wire.Header { load u64 "GRDNEPC1" 0, h.fs, 2, h.head, digest }
  var saves = buffer epochs.Save
  var facts = buffer resolver.Fact
  let domains = publication.domains
  let decoded = epoch_wire.unpack eh tail saves facts
  var result = fs.Damaged
  if decoded then {
    var assigned = 0
    for f in facts {
      if f.fields.body.bytes.len != 0 && resolver.same f.fields.body.stamp e.stamp then assigned = assigned + 1
    }
    if assigned == objects then result = base state i (ref saves[0]) facts grant h.scope source
  }
  publication.domains = domains
  if result != fs.Ok then return result
  var out = buffer byte
  append out (encode eh)
  append out tail
  event = out
  fs.Ok
}

-- The service uses this gate before opening the mount or installing an app
-- handle. History below an authenticated invitation floor can be staged for
-- replay while recovery is incomplete.
fn access state ref State, id std.fs.Digest -> opt Enrollment = {
  if state.forked || slot state state.floor < 0 then return None
  let head = ref state.history[state.count - 1]
  let j = device head id
  if !head.complete || j < 0 then return None
  Some head.devices[j].entry
}
