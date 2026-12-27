-- Each durable slot records one input. A generation installs a completed
-- selection. Only the service that owns the mounted record space can
-- submit verified events.
global first std.fs.Digest

global closes buffer epochs.Close
global saves buffer epochs.Save

const RECORDS int = epoch_wire.CLOSES + epoch_wire.STATEMENTS + 1

global records buffer RECORDS std.fs.Digest
global receipts int
global selected epochs.Selection
global fence std.fs.Status
global policy std.fs.Digest

-- While preparing a record, kept marks the committed prefixes. A candidate can append
-- evidence and intern domains beyond those ends. Reads use the installed
-- rows, heads and admitted groups until the candidate is committed.
type Limits = rec
  closes int,
  saves int,
  facts int,
  domains int

global kept Limits

type Candidate = rec
  bytes str,
  choice epochs.Selection,
  fence std.fs.Status,
  publish bool

global candidate Candidate
global approvedroot int

-- Local receipt suffix. Remote evidence always has an all-zero suffix.
const RECEIPT int = 32

type Receipt = rec grant int, file int, request std.fs.RequestId

fn active -> bool = records.len != 0

-- A successor may use only capacity beyond its predecessor's reservation,
-- just like unrelated evidence. Within one close all members must fit.
fn room -> bool = {
  var missing = 0
  var unrelated = saves.len > kept.saves
  var successor = false
  for j in 0..closes.len {
    for k in closes[j].members {
      var found = false
      for i in 0..saves.len {
        if !epochs.same k saves[i].key then continue
        if i == kept.saves then unrelated = false
        found = true
        break
      }
      if !found then {
        if fence != std.fs.Ok && j == kept.closes then successor = true
        missing = missing + 1
      }
    }
  }
  let freefacts = epoch_wire.FACTS - publication.facts.len
  if missing > epoch_wire.STATEMENTS - saves.len || missing > freefacts then return false
  !(unrelated || successor) || missing * epoch_wire.MEMBER_FACTS <= freefacts
}

fn extend h epoch_wire.Header, tail str -> std.fs.Status = {
  use std.fs
  if h.kind == 0 then {
    if records.len != 0 || history.len != 0 || tail.len != 0 || !blobs.same h.digest (arr 32 byte) then return fs.Damaged
    first = h.epoch
  } else if records.len == 0 then {
    return fs.Damaged
  } else if h.kind == 1 then {
    if closes.len == epoch_wire.CLOSES then return fs.Full
    let previous = if closes.len == 0 then first else closes[closes.len - 1].head
    if !blobs.same h.epoch previous || blobs.same h.digest first then return fs.Damaged
    for c in closes { if blobs.same h.digest c.head then return fs.Damaged }
    if tail.len % 56 != 0 || tail.len / 56 > epoch_wire.STATEMENTS then return fs.Damaged
    var members = buffer epochs.Key
    for i in 0..tail.len / 56 {
      let pos = i * 56
      let bytes = tail[pos..pos + 56]
      if i != 0 && resolver.names.compare tail[pos - 56..pos - 32] bytes[0..24] >= 0 then return fs.Damaged
      let k = try decode epochs.Key bytes
      if k.publication.serial == 0 then return fs.Damaged
      push members k
    }
    push closes epochs.Close { h.digest, members }
  } else if h.kind == 2 then {
    if tail.len < 56 then return fs.Damaged
    let count = int (load u32 tail 48)
    if saves.len == epoch_wire.STATEMENTS || count > epoch_wire.MEMBER_FACTS || count > epoch_wire.FACTS - publication.facts.len then return fs.Full
    if !epoch_wire.unpack h tail (ref saves) (ref publication.facts) then return fs.Damaged
    let k = saves[saves.len - 1].key
    for i in 0..saves.len - 1 { if epochs.same saves[i].key k then return fs.Damaged }
  } else return fs.Damaged
  fs.Ok
}

fn storeevent bytes str, local Receipt, slot int, sync bool, op int -> std.fs.Status = {
  use std.fs
  let prefix = if op == fs.DELETE then "GRDNDEL1" else if op == fs.COPY then "GRDNCPR1" else if op == fs.MOVE then "GRDNMOV1" else ""
  let suffix = encode local
  let stage = cache.stage (prefix.len + bytes.len + suffix.len)
  if stage < 0 then return status (blobs.failure stage)
  var wrote = if prefix.len != 0 then cache.write 0 prefix else 0
  if wrote >= 0 then wrote = cache.write prefix.len bytes
  if wrote >= 0 then wrote = cache.write (prefix.len + bytes.len) suffix
  if wrote < 0 then {
    assert recordfinish "" == 0
    return status (blobs.failure wrote)
  }
  let committed = if sync then cache.finish (key slot) else cache.publish (key slot)
  if committed < 0 then return status (blobs.failure committed)
  fs.Ok
}

fn mix digest std.fs.Digest, value str -> std.fs.Digest = {
  var pair = arr 64 byte
  store pair 0 digest
  store pair 32 (sha256 value)
  sha256 pair
}

fn commitment s epochs.Selection -> std.fs.Digest = {
  var sorted = buffer std.fs.Digest
  for key in s.open {
    push sorted key.digest
    var i = sorted.len - 1
    while i > 0 && resolver.names.compare sorted[i - 1] key.digest > 0 {
      sorted[i] = sorted[i - 1]
      i = i - 1
    }
    sorted[i] = key.digest
  }
  var digest = mix (sha256 "GRDNREV2") s.head
  for d in sorted { digest = mix digest d }
  digest
}

fn assigning stamp std.fs.Token -> std.fs.Digest = {
  for k in selected.admitted { if std.fs.same k.publication stamp then return k.digest }
  assert std.fs.same stamp (std.fs.any ())
  arr 32 byte
}

fn revision row ref resolver.Row, heads slice projection.Body -> std.fs.Token = {
  let info = publication.info row
  var digest = mix policy (projection.signature row heads)
  digest = mix digest (assigning (publication.token row.origin))
  digest = mix digest (assigning (publication.token row.direct))
  digest = mix digest (assigning (publication.token row.fields.body.stamp))
  digest = mix digest info.blob
  digest = mix digest (assigning (publication.token row.fields.kind.stamp))
  digest = mix digest info.kind
  digest = mix digest (assigning (publication.token row.fields.alias.stamp))
  if let to = info.alias then digest = mix digest (encode to)
  digest = mix digest row.requested
  digest = mix digest (encode row.maxrank)
  digest = mix digest (encode row.fallback)
  digest = mix digest (encode row.children)
  digest = mix digest (encode row.active)
  for h in heads {
    digest = mix digest (assigning h.stamp)
    digest = mix digest (sha256 h.descriptor)
  }
  std.fs.Token { try decode std.fs.Epoch digest[0..16], 0x8000000000000000 | load u64 digest 16 }
}

-- Copy only when an unpublished tail actually needs to be removed.
fn discard = {
  if closes.len != kept.closes then {
    var prefix = buffer epochs.Close
    for i in 0..kept.closes { push prefix closes[i] }
    closes = prefix
  }
  if saves.len != kept.saves then {
    var prefix = buffer epochs.Save
    for i in 0..kept.saves { push prefix saves[i] }
    saves = prefix
  }
  if publication.facts.len != kept.facts then {
    var prefix = buffer resolver.Fact
    for i in 0..kept.facts { push prefix publication.facts[i] }
    publication.facts = prefix
  }
  if publication.domains.len != kept.domains then {
    var prefix = buffer arr 16 byte
    for i in 0..kept.domains { push prefix publication.domains[i] }
    publication.domains = prefix
  }
  candidate = Candidate { }
  approvedroot = 0
}

fn committedmember s ref epochs.Save -> bool = {
  var epoch = first
  for c in closes {
    if blobs.same epoch s.epoch then return epochs.contains c.members s.key
    epoch = c.head
  }
  false
}

-- Keep the longest newly completed prefix. Stop at the installed head so
-- a damaged close cannot replace its preceding generation's open edits.
fn completedprefix choice ref epochs.Selection -> bool = {
  var end = closes.len - 1
  while end > 0 && !blobs.same closes[end - 1].head selected.head {
    if epochs.project 1 first closes[0..end] saves publication.facts false choice projection.otherrows projection.otherheads == epochs.Applied then return true
    end = end - 1
  }
  false
}

fn prepare bytes str -> std.fs.Status = {
  use std.fs
  if bytes.len < 96 || bytes.len > epoch_wire.BYTES then return fs.Damaged
  let h = try decode epoch_wire.Header bytes[0..96]
  if h.magic != load u64 "GRDNEPC1" 0 || !blobs.same h.fs filesystem then return fs.Damaged
  if collection.active then return fs.Denied
  if candidate.bytes.len != 0 then discard ()
  kept = Limits { closes.len, saves.len, publication.facts.len, publication.domains.len }
  let added = extend h bytes[96..bytes.len]
  if added != fs.Ok then {
    discard ()
    return added
  }
  var choice = epochs.Selection { }
  let chain = epochs.project 1 first closes saves publication.facts true choice projection.otherrows projection.otherheads
  let member = chain != epochs.Applied && h.kind == 2 && committedmember (ref saves[kept.saves])
  if chain == epochs.Invalid && !member then {
    discard ()
    return fs.Damaged
  }
  let publish = chain == epochs.Applied || member && completedprefix choice
  if !room () || publish && !projection.room projection.otherrows then {
    discard ()
    return fs.Full
  }
  let blocked = if chain == epochs.Applied then fs.Ok else if chain == epochs.Waiting then fs.Unavailable else fs.Damaged
  candidate = Candidate { bytes, choice, blocked, publish }
  fs.Ok
}

-- Require the exact placements and observed replacement at this slot.
fn checkreceipt saved ref Saved -> std.fs.Status = {
  use std.fs
  if candidate.bytes.len == 0 then return fs.Invalid
  if saved.grant != 0 then {
    let file = saved.info.file
    if saves.len != kept.saves + 1 || saved.grant < 1 || file < 1 || saved.request.client == 0 || saved.request.number == 0 || receipt saved.grant saved.request != 0 then return fs.Damaged
    let s = ref saves[kept.saves]
    let k = s.key
    if candidate.fence != fs.Ok || !epochs.contains candidate.choice.admitted k then return fs.Damaged
    if saved.op == fs.DELETE then {
      let node = tree.byid file
      if node <= 0 || tree.bindingcheck (tree.byid saved.grant) node (-1) (-1) 0 != fs.Ok then return fs.Damaged
      var count = 0
      for i in 0..publication.rows.len {
        let row = ref publication.rows[i]
        if !publication.covered publication.rows file row.file.id then continue
        if count >= s.count then return fs.Damaged
        let f = ref publication.facts[s.start + count]
        if f.op != resolver.Delete || f.id != row.file.id || resolver.rowof projection.otherrows row.file >= 0 then return fs.Damaged
        count = count + 1
      }
      if count == 0 || count != s.count then return fs.Damaged
      saved.info = tree.infoat node history.len
    } else if saved.op == fs.MOVE then {
      if s.count == 0 || !publication.covered projection.otherrows saved.grant file then return fs.Damaged
      let move = publication.facts[s.start]
      let node = tree.byid file
      let parent = tree.byid move.parent
      if move.op != resolver.Move || move.id != file || node <= 0 || parent < 0 then return fs.Damaged
      let occupied = tree.child parent move.name
      if tree.bindingcheck (tree.byid saved.grant) node parent occupied 0 != fs.Ok then return fs.Damaged
      var command = publication.bindingcmd k.publication node parent move.name occupied 0
      var bytes = buffer byte
      if proposal command saved k.digest bytes != fs.Ok || !blobs.same candidate.bytes bytes then return fs.Damaged
    } else if saved.op == fs.COPY then {
      let facts = publication.facts[s.start..s.start + s.count]
      if !membership.importfacts publication.rows facts saved.grant || facts[0].id != file || !publication.covered projection.otherrows saved.grant file then return fs.Damaged
    } else {
      var subject = false
      for i in s.start..s.start + s.count {
        let f = ref publication.facts[i]
        if f.id == file && (f.op == resolver.Change || f.op == resolver.Birth) then subject = true
      }
      if !subject || !publication.covered projection.otherrows saved.grant file then return fs.Damaged
    }
    saved.stamp = k.publication
  }
  fs.Ok
}

fn install saved ref Saved, writing bool -> std.fs.Status = {
  use std.fs
  let local = Receipt { saved.grant, saved.info.file, saved.request }
  if writing then {
    let stored = storeevent candidate.bytes local (records.len + receipts + 1) (saved.grant == 0 || !membership.journal.current.pinned || saved.sync) saved.op
    if stored != fs.Ok then return stored
  }
  push records (sha256 candidate.bytes)
  fence = candidate.fence
  let publish = candidate.publish
  let choice = candidate.choice
  candidate = Candidate { }
  approvedroot = 0
  if !publish then return fs.Ok
  let digest = commitment choice
  if history.len != 0 && blobs.same policy digest then return fs.Ok
  selected = choice
  policy = digest
  trim publication.groups
  for k in selected.admitted {
    for i in 0..saves.len {
      if epochs.same k saves[i].key then {
        push publication.groups (epochs.group (ref saves[i]))
        break
      }
    }
  }
  if local.grant != 0 && saved.op != fs.DELETE then {
    let row = ref projection.otherrows[resolver.rowof projection.otherrows (publication.file local.file)]
    saved.info = publication.info row
    saved.info.revision = revision row (projection.alternatives projection.otherheads row.file.id)
  }
  projection.install saved projection.otherrows projection.otherheads publication.groups.len
  projection.currentheads = projection.otherheads
  publication.rows = projection.otherrows
  fs.Ok
}

fn contains bytes str -> bool = {
  let hash = sha256 bytes
  for d in records { if blobs.same d hash then return true }
  false
}

fn receive bytes str, saved ref Saved, writing bool -> std.fs.Status = {
  use std.fs
  if bytes.len > epoch_wire.BYTES then return fs.Full
  if contains bytes then return if writing && saved.grant == 0 then fs.Ok else fs.Damaged
  let ready = prepare bytes
  if ready != fs.Ok then return ready
  var result = checkreceipt saved
  if result == fs.Ok then result = install saved writing
  if result != fs.Ok then discard ()
  result
}

fn replay k std.fs.Digest, size int, op int -> std.fs.Status = {
  use std.fs
  let prefix = if op != 0 then 8 else 0
  let extent = size - prefix
  if extent < 128 || extent > epoch_wire.BYTES + RECEIPT then return fs.Damaged
  var bytes = buffer byte
  for _ in 0..extent { push bytes 0 }
  let read = archive.readexact k prefix bytes size
  if read != fs.Ok then return read
  let end = extent - RECEIPT
  let local = try decode Receipt bytes[end..extent]
  if local.grant == 0 && !blobs.same bytes[end..extent] (arr RECEIPT byte) then return fs.Damaged
  let kind = load u64 bytes 24
  if op != 0 && (local.grant <= 0 || kind != 2 && !(op == fs.MOVE && kind == 3)) then return fs.Damaged
  var saved = Saved { grant = local.grant, request = local.request, info = fs.FileInfo { file = local.file }, op = op }
  if kind == 3 then {
    if end != 120 || !blobs.same bytes[0..96] (epoch_wire.prefix 3 selected.head (arr 32 byte)) then return fs.Damaged
    saved.info.revision = try decode fs.Token bytes[96..120]
    return acknowledge saved false
  }
  receive bytes[0..end] saved false
}

-- An unchanged close or move has a local retry receipt. It consumes no
-- writer statement, birth, or membership slot. Replay selects the same row
-- at this position, before any subsequent withdrawal or replacement.
fn acknowledge saved ref Saved, writing bool -> std.fs.Status = {
  use std.fs
  if !membership.journal.current.pinned || !active () || fence != fs.Ok || saved.grant < 1 || saved.request.client == 0 || saved.request.number == 0 || receipt saved.grant saved.request != 0 then return fs.Damaged
  let node = tree.byid saved.info.file
  if node < 0 || !publication.covered publication.rows saved.grant saved.info.file then return fs.Damaged
  if saved.op == fs.MOVE then {
    if node == 0 then return fs.Damaged
    let parent = tree.bindings[tree.nodes[node].binding].parent
    if tree.bindingcheck (tree.byid saved.grant) node parent node 0 != fs.Ok then return fs.Damaged
  }
  let prior = tree.infoat node history.len
  if !fs.same saved.info.revision prior.revision then return fs.Damaged
  if receipts >= GENERATIONS - RECORDS || history.len == GENERATIONS then return fs.Full
  if writing then {
    var bytes = epoch_wire.prefix 3 selected.head (arr 32 byte)
    for b in encode prior.revision { push bytes b }
    let local = Receipt { saved.grant, prior.file, saved.request }
    let result = storeevent bytes local (records.len + receipts + 1) saved.sync saved.op
    if result != fs.Ok then return result
  }
  saved.info = prior
  push history (copy saved)
  receipts = receipts + 1
  fs.Ok
}

-- A verified local body statement already binds the descriptor's timestamps.
-- Preserve the file's creation time and seal with the approved modification
-- time. The final byte comparison also binds the payload, operation and base.
fn savetime root int, file int -> opt int = {
  if approvedroot == root && root > 0 && saves.len == kept.saves + 1 then {
    let s = ref saves[kept.saves]
    for i in s.start..s.start + s.count {
      let f = ref publication.facts[i]
      let b = f.fields.body
      if f.id == file && resolver.same b.stamp s.edit.stamp && b.bytes.len == blobs.HEADER then return Some (load int b.bytes 24)
    }
  }
  None
}

fn authorize c ref publication.Command, saved ref Saved -> std.fs.Status = {
  use std.fs
  if fence != fs.Ok then return fs.Conflict
  if approvedroot == 0 || approvedroot != saved.grant || saved.op != 0 || saves.len != kept.saves + 1 then return fs.Denied
  var bytes = buffer byte
  let result = proposal c saved saves[kept.saves].key.digest bytes
  if result != fs.Ok then return result
  if !blobs.same candidate.bytes bytes then return fs.Denied
  checkreceipt saved
}

fn proposal c ref publication.Command, saved ref Saved, digest std.fs.Digest, bytes ref buffer byte -> std.fs.Status = {
  use std.fs
  let ctx = publication.context ()
  var edit = publication.event c.stamp ctx
  var deps = buffer epochs.Key
  for stamp in ctx {
    push deps epochs.Key { publication.token stamp, assigning (publication.token stamp) }
  }
  var changes = buffer resolver.Fact
  if !publication.effects publication.rows edit c saved changes then return fs.Invalid
  if changes.len == 0 then {
    trim bytes
    return fs.Ok
  }
  if changes.len > epoch_wire.MEMBER_FACTS then return fs.Full
  let s = epochs.Save { selected.head, epochs.Key { c.stamp, digest }, deps, edit, 0, changes.len }
  bytes = epoch_wire.statement s changes
  if bytes.len > epoch_wire.BYTES then fs.Full else fs.Ok
}
