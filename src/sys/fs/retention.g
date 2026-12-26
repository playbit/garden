-- A file body outlives the branch it was saved on. When the disk needs the
-- room, the bodies go that no live entry, open view or publication in
-- progress holds. Their records stay as receipts and as the ancestry of
-- other saves, so a revision that lost a body reads as missing.

-- The body of the last close, for `forget`.
global sealed std.fs.Digest

-- One more than the first group of the publication being written, or zero.
global writing int

-- Room to close a branch on a full disk. A save rewrites up to three of the
-- store's 2 MiB blocks and is refused before that many are free, so the
-- last save that fits can leave too little for a close, by less than one
-- save's own pages. No page is all zeros, which would take no room.
const RESERVE int = 2097152

global closing bool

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

fn keep kept ref views.Groups, slot int = {
  let g = ref publication.groups[slot]
  kept.bits[slot / 64] = kept.bits[slot / 64] | u64 1 << u64 (slot % 64)
  for i in 0..g.known.len { kept.bits[i] = kept.bits[i] | g.known[i] }
}

fn hold tips view std.fs.Token, kept ref views.Groups = {
  for t in tips {
    let slot = revision.slotof t
    if slot >= 0 then keep kept slot
  }
}

-- Every save that something still selects. A closed branch that a session
-- has open keeps what that view shows, and all that it follows.
fn held -> views.Groups = {
  var kept = views.Groups { }
  for i in 0..publication.groups.len {
    if collection.catalogued publication.groups[i].edit.stamp || writing != 0 && i >= writing - 1 then keep kept i
  }
  for h in projection.currentheads {
    if tree.live (tree.byid h.id) != std.fs.Ok then continue
    if let tips = revision.named h.body.bytes then hold tips kept
  }
  for v in views.slots {
    if v.sessions != 0 then for i in 0..kept.bits.len {
      kept.bits[i] = kept.bits[i] | v.shown.bits[i]
    }
  }
  if writing != 0 then if let next = revision.recent then hold next.tips kept
  kept
}

fn sealedbody d str -> bool = d.len == 64 && load int d 8 != 0 && compact.find (sha256 d) < 0

-- Can a new entry or view hold this revision? A sweep may have taken bodies
-- that nothing held until now.
fn intact next ref views.Groups -> bool = {
  var kept = held ()
  for i in 0..publication.groups.len {
    if !has next i || has (ref kept) i then continue
    let g = ref publication.groups[i]
    for f in publication.facts[g.start..g.start + g.count] {
      let d = f.fields.body.bytes
      var none = arr 1 byte
      if resolver.same f.fields.body.stamp g.edit.stamp && sealedbody d && recordread (sha256 d) 0 none[0..0] < 0 then return false
    }
  }
  true
}

fn needed d str, id std.fs.Digest, kept ref views.Groups -> bool = {
  for i in 0..SESSIONS {
    if let pinned = leases[i].payload then if blobs.same pinned id then return true
  }
  for held in cache.programs { if blobs.same held id then return true }
  for row in copies.rows { if blobs.same row.info.blob id then return true }
  for i in 0..publication.groups.len {
    if !has kept i then continue
    let g = ref publication.groups[i]
    for f in publication.facts[g.start..g.start + g.count] {
      if blobs.same f.fields.body.bytes d then return true
    }
  }
  false
}

-- Drop one body, continuing after the group at the cursor. The caller runs
-- without yielding, so nothing can select a body between check and drop.
fn reclaim cursor ref int -> bool = {
  if !collection.active then return false
  var kept = held ()
  for i in copy cursor..publication.groups.len {
    cursor = i
    if !has (ref kept) i then {
      let g = ref publication.groups[i]
      for f in publication.facts[g.start..g.start + g.count] {
        let d = f.fields.body.bytes
        if !resolver.same f.fields.body.stamp g.edit.stamp || !sealedbody d then continue
        let id = sha256 d
        if !needed d id (ref kept) && recorddrop id >= 0 then return true
      }
    }
  }
  cursor = publication.groups.len
  closing && recorddrop (reservekey ()) >= 0
}

-- A refused save leaves no body behind. Its record would have named it.
fn forget = {
  let id = sealed
  sealed = arr 32 byte
  var kept = held ()
  let checked = blobs.descriptor id id
  if checked.status == blobs.Ok && !needed checked.pin.descriptor id (ref kept) then {
    let _ = recorddrop id
  }
}
