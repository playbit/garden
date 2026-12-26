-- A file body outlives the branch it was saved on. When the disk needs the
-- room, the bodies go that no live entry, open view or publication in
-- progress holds. Their records stay as receipts and as the ancestry of
-- other saves, so a revision that lost a body reads as missing.

-- One more than the first group of the publication being written, or zero.
global writing int

-- Room to close a branch on a full disk. A save rewrites up to three of the
-- store's 2 MiB blocks and is refused before that many are free, so the
-- last save that fits can leave too little for a close, by less than one
-- save's own pages. No page is all zeros, which would take no room.
const RESERVE int = 2097152

global closing bool

-- The bodies of kept saves, by the first 16 bits of their contents' digest.
-- Most bodies to drop are not here, which saves a look at every save.
global bodies arr 1024 u64

-- Saves with no body left to drop, and saves whose bodies were all seen in
-- the store and not dropped since. A lookup in the store is slow, and a
-- full disk would repeat it for every closed branch at every refused write.
global swept views.Groups

global whole views.Groups

fn reservekey -> std.fs.Digest = {
  var bytes = arr 16 byte
  store bytes 0 (load u64 "GRDNROOM" 0)
  sha256 bytes
}

-- Make the reserve unless it is there. A disk without room for it still
-- serves, and the next change to the catalogue tries again.
fn reserve = {
  let key = reservekey ()
  var part = arr 4096 byte
  if recordread key 0 part[0..0] >= 0 || cache.stage RESERVE < 0 then return
  for p in 0..RESERVE / part.len {
    store part 0 (p + 1)
    if cache.write (p * part.len) part < 0 then {
      let _ = recordfinish ""
      return
    }
  }
  if cache.finish key < 0 then { let _ = recordfinish "" }
}

fn has kept ref views.Groups, i int -> bool = kept.bits[i / 64] & u64 1 << u64 (i % 64) != 0

fn set kept ref views.Groups, i int, on bool = {
  let bit = u64 1 << u64 (i % 64)
  kept.bits[i / 64] = if on then kept.bits[i / 64] | bit else (kept.bits[i / 64] | bit) ^ bit
}

fn keep kept ref views.Groups, slot int = {
  let g = ref publication.groups[slot]
  set kept slot true
  for i in 0..g.known.len { kept.bits[i] = kept.bits[i] | g.known[i] }
}

fn hold tips view std.fs.Token, kept ref views.Groups = {
  for t in tips {
    let slot = revision.slotof t
    if slot >= 0 then keep kept slot
  }
}

-- Every save that something still selects. A closed branch that a session
-- has open keeps what that view has shown, and all that it follows. What was
-- saved before the project had branches stays, since a local branch of that
-- time (GRDNBRN1) can share it and this mount can't see one.
fn held -> views.Groups = {
  var kept = views.Groups { }
  var founded = false
  for i in 0..publication.groups.len {
    let entry = collection.catalogued publication.groups[i].edit.stamp
    if entry then founded = true
    if entry || !founded || writing != 0 && i >= writing - 1 then keep kept i
  }
  for h in projection.currentheads {
    if tree.live (tree.byid h.id) != std.fs.Ok then continue
    if let tips = revision.named h.body.bytes then hold tips kept else if revision.unread h.body.bytes then {
      for i in 0..publication.groups.len { keep kept i }
      return kept
    }
  }
  for i in 0..views.VIEWS {
    let v = ref views.slots[i]
    if v.sessions != 0 then for j in 0..kept.bits.len {
      kept.bits[j] = kept.bits[j] | v.seen.bits[j]
    }
  }
  if writing != 0 then if let next = revision.recent then hold next.tips kept
  kept
}

-- The body that a save brought, unless it is empty.
fn brought g ref resolver.Group, f ref resolver.Fact -> bool = {
  let d = f.fields.body.bytes
  resolver.same f.fields.body.stamp g.edit.stamp && d.len == 64 && load int d 8 != 0
}

-- Can a new entry or view hold this revision? A sweep may have taken bodies
-- that nothing held until now. A small one is in its record.
fn intact next ref views.Groups -> bool = {
  var kept = held ()
  for i in 0..publication.groups.len {
    if !has next i || has (ref kept) i || has whole i then continue
    let g = ref publication.groups[i]
    for j in g.start..g.start + g.count {
      let f = ref publication.facts[j]
      if !brought g f then continue
      let id = sha256 f.fields.body.bytes
      var none = arr 1 byte
      if recordread id 0 none[0..0] < 0 && compact.find id < 0 then return false
    }
    set whole i true
  }
  true
}

fn mark kept ref views.Groups = {
  bodies = arr 1024 u64
  for i in 0..publication.groups.len {
    if !has kept i then continue
    let g = ref publication.groups[i]
    for j in g.start..g.start + g.count {
      let d = publication.facts[j].fields.body.bytes
      if d.len != 64 then continue
      let n = int (load u16 d 32)
      bodies[n / 64] = bodies[n / 64] | u64 1 << u64 (n % 64)
    }
  }
}

-- Is a copy being made of this body?
fn copying id std.fs.Digest -> bool = {
  for i in 0..copies.rows.len { if blobs.same copies.rows[i].info.blob id then return true }
  false
}

-- Call `mark` first.
fn needed d str, id std.fs.Digest, kept ref views.Groups -> bool = {
  for i in 0..SESSIONS {
    if let pinned = leases[i].payload then if blobs.same pinned id then return true
  }
  for program in cache.programs { if blobs.same program id then return true }
  if let sending = peer.outgoing then if blobs.same sending.id id then return true
  let n = int (load u16 d 32)
  if bodies[n / 64] & u64 1 << u64 (n % 64) == 0 then return false
  for i in 0..publication.groups.len {
    if !has kept i then continue
    let g = ref publication.groups[i]
    for j in g.start..g.start + g.count {
      if blobs.same publication.facts[j].fields.body.bytes d then return true
    }
  }
  false
}

-- Drop bodies from the group at the cursor on, until a save has the room it
-- asks for. The caller runs without yielding, so nothing can select a body
-- between check and drop.
fn reclaim cursor ref int -> bool = {
  if !collection.active then return false
  var kept = held ()
  mark kept
  var freed = 0
  for i in copy cursor..publication.groups.len {
    cursor = i
    if has (ref kept) i then {
      set swept i false
      continue
    }
    if has swept i then continue
    let g = ref publication.groups[i]
    var left = false
    for j in g.start..g.start + g.count {
      let f = ref publication.facts[j]
      if !brought g f then continue
      let d = f.fields.body.bytes
      let id = sha256 d
      if compact.find id >= 0 then continue
      if copying id || needed d id (ref kept) then {
        left = true
        continue
      }
      let dropped = recorddrop id
      if dropped >= 0 then freed = freed + load int d 8 else if dropped != -66 then left = true
      set whole i false
    }
    if !left then set swept i true
    if freed >= 3 * RESERVE then return true
  }
  cursor = publication.groups.len
  freed != 0 || closing && recorddrop (reservekey ()) >= 0
}

-- A refused save or copy leaves no body behind. Its record would have named
-- it, so no sweep would find it.
fn forget = {
  whole = views.Groups { }
  var kept = held ()
  mark kept
  for i in 0..copies.rows.len {
    let info = ref copies.rows[i].info
    if std.fs.hasblob (copy info) && !needed info.descriptor info.blob (ref kept) then {
      let _ = recorddrop info.blob
    }
  }
}
