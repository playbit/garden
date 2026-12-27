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

-- The room is known to be there.
global reserved bool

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

-- Make the reserve unless it is there. Every record but a close needs it, or
-- the saves after a close that used it could take the next one's room.
fn reserve -> int = {
  if reserved then return 0
  let key = reservekey ()
  var part = arr 4096 byte
  if recordread key 0 part[0..0] < 0 then {
    let staged = cache.stage RESERVE
    if staged < 0 then return staged
    var r = 0
    for p in 0..RESERVE / part.len {
      store part 0 (p + 1)
      if r >= 0 then r = cache.write (p * part.len) part
    }
    if r >= 0 then r = cache.finish key
    if r < 0 then {
      let _ = recordfinish ""
      return r
    }
  }
  reserved = true
  0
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

-- Is this group part of the publication being written?
fn written i int -> bool = writing != 0 && i >= writing - 1

fn hold tips view std.fs.Token, kept ref views.Groups = {
  for t in tips {
    let slot = revision.slotof t
    if slot >= 0 then keep kept slot
  }
}

-- What the open branches select, with all that it follows.
fn selected -> views.Groups = {
  var kept = views.Groups { }
  for i in 0..projection.currentheads.len {
    let h = ref projection.currentheads[i]
    let read, named = revision.recall h.body
    if let tips = named then hold tips kept
    if !read then return all ()
  }
  kept
}

-- Every save that something still selects, or that the publication being
-- written does. A closed branch keeps the saves that no close had seen, and
-- one that a session has open keeps what that view has shown, each with all
-- that it follows.
fn held -> views.Groups = {
  var kept = selected ()
  for i in 0..publication.groups.len {
    if collection.catalogued publication.groups[i].edit.stamp || written i then keep kept i
  }
  for i in 0..publication.groups.len {
    let g = ref publication.groups[i]
    if !collection.catalogued g.edit.stamp then continue
    for k in g.start..g.start + g.count {
      let f = ref publication.facts[k]
      if f.op == resolver.Delete || !resolver.same f.fields.body.stamp g.edit.stamp || !written i && revision.assigned f.id then continue
      let read, named = revision.recall f.fields.body
      if let tips = named then if written i || revision.latein f.id i tips then hold tips kept
      if !read then return all ()
    }
  }
  for i in 0..views.VIEWS {
    let v = ref views.slots[i]
    if v.sessions != 0 then for j in 0..kept.bits.len {
      kept.bits[j] = kept.bits[j] | v.seen.bits[j]
    }
  }
  kept
}

-- A catalogue body that the store can't read could select anything.
fn all -> views.Groups = {
  var kept = views.Groups { }
  for i in 0..publication.groups.len { keep kept i }
  kept
}

-- The body that a save brought, unless it is empty.
fn brought g ref resolver.Group, f ref resolver.Fact -> bool = {
  let d = f.fields.body.bytes
  resolver.same f.fields.body.stamp g.edit.stamp && d.len == 64 && load int d 8 != 0
}

-- Could this entry have come to select a save whose body went before? One
-- that another mount made or moved by naming a revision could. So could one
-- that ever had an ordinary body, since the edit that settles it can let go
-- of saves. All others only grow, by saves that came with their bodies.
fn lent id int -> bool = {
  for i in 0..publication.groups.len {
    let g = ref publication.groups[i]
    if !collection.catalogued g.edit.stamp then continue
    for j in g.start..g.start + g.count {
      let f = ref publication.facts[j]
      if f.id != id || f.op == resolver.Delete || f.fields.body.bytes.len != 64 || !resolver.same f.fields.body.stamp g.edit.stamp then continue
      var t = publication.token g.edit.stamp
      let own = peer.sameepoch t.epoch epoch
      t.serial = t.serial ^ collection.CATALOG
      if revision.slotof t >= 0 then continue
      if let tips = revision.named f.fields.body then {
        if tips.len != 0 && !own then return true
      } else return true
    }
  }
  false
}

-- The first contents that these saves have and the store lacks. A sweep may
-- have taken them while nothing selected them. A lookup takes 3 ms on an
-- M5 Max. A small body is in its record. The caller can do without some.
fn gap next ref views.Groups, without slice std.fs.Digest -> opt std.fs.Digest = {
  for i in 0..publication.groups.len {
    if !has next i || has whole i then continue
    let g = ref publication.groups[i]
    var skipped = false
    for j in g.start..g.start + g.count {
      let f = ref publication.facts[j]
      if !brought g f then continue
      let id = sha256 f.fields.body.bytes
      var none = arr 1 byte
      if compact.find id >= 0 || recordread id 0 none[0..0] >= 0 then continue
      if !listed without id then return Some id
      skipped = true
    }
    if !skipped then set whole i true
  }
  None
}

fn listed ids slice std.fs.Digest, id std.fs.Digest -> bool = {
  for other in ids { if blobs.same other id then return true }
  false
}

-- Can a new entry or view hold this revision? A live entry has held its own
-- saves since they came, unless it is lent. The others are looked up.
fn intact next ref views.Groups -> bool = {
  var kept = views.Groups { }
  for i in 0..projection.currentheads.len {
    let h = ref projection.currentheads[i]
    if let tips = revision.named h.body then if !lent h.id then hold tips kept
  }
  var rest = copy next
  for i in 0..publication.groups.len { if has (ref kept) i then set rest i false }
  if let _ = gap rest (buffer std.fs.Digest) then return false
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
  if peer.using id then return true
  let n = int (load u16 d 32)
  bodies[n / 64] & u64 1 << u64 (n % 64) != 0 && named d kept
}

-- Do these saves have files with this body?
fn named d str, kept ref views.Groups -> bool = {
  for i in 0..publication.groups.len {
    if !has kept i then continue
    let g = ref publication.groups[i]
    for j in g.start..g.start + g.count {
      if blobs.same publication.facts[j].fields.body.bytes d then return true
    }
  }
  false
}

fn spend -> bool = {
  reserved = false
  recorddrop (reservekey ()) >= 0
}

-- Copies share a body, so its removal can touch several saves.
fn forgo d str = {
  for i in 0..publication.groups.len {
    let g = ref publication.groups[i]
    for j in g.start..g.start + g.count {
      if blobs.same publication.facts[j].fields.body.bytes d then set whole i false
    }
  }
}

-- A later sweep can take a body again that a peer gave back.
fn returned d str = {
  for i in 0..publication.groups.len {
    let g = ref publication.groups[i]
    for j in g.start..g.start + g.count {
      if blobs.same publication.facts[j].fields.body.bytes d then set swept i false
    }
  }
}

-- A drop waits for the disk, and a small body gives little room. After this
-- many the refused write tries again, in case that was enough.
const DROPS int = 64

-- Drop bodies from the file change at the cursor on, until a save has the
-- room it asks for. The caller runs without yielding, so nothing can select a
-- body between check and drop. An older local branch (GRDNBRN1) can have any
-- of these bodies too. This mount can't see one, so there only the reserve
-- goes.
fn reclaim cursor ref int -> bool = {
  if !collection.active then return false
  if collection.older then return closing && spend ()
  let first = copy cursor
  var kept = held ()
  mark kept
  var freed = 0
  var drops = 0
  for i in 0..publication.groups.len {
    let g = ref publication.groups[i]
    let end = g.start + g.count
    if end <= first then continue
    if has (ref kept) i then {
      set swept i false
      continue
    }
    if has swept i then continue
    let start = if first > g.start then first else g.start
    var left = start != g.start
    for j in start..end {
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
      forgo d
      if dropped < 0 then {
        if dropped != -66 then left = true
        continue
      }
      freed = freed + load int d 8
      drops = drops + 1
      if freed >= 3 * RESERVE || drops == DROPS then {
        cursor = j + 1
        return true
      }
    }
    if !left then set swept i true
  }
  cursor = publication.facts.len
  freed != 0 || closing && spend ()
}

-- A refused save or copy removes the bodies it brought. Its record would
-- have named them, so no sweep would find them.
fn forget = {
  for i in 0..copies.rows.len {
    let row = ref copies.rows[i]
    if row.fresh then { let _ = recorddrop row.info.blob }
  }
}
