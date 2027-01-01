-- A project revision is a causally closed set of saves. Its bytes name only
-- the saves that no other member follows, in token order: GRDNREV2, then
-- at most three 24-byte tokens. No token is the empty project. The same
-- bytes are the body of a branch's catalogue entry, the author's input to
-- the next save and what a reader opens tomorrow.
const TIPS int = 3

const SIZE int = 8 + TIPS * 24

type Tips = buffer TIPS std.fs.Token

fn marked bytes str -> bool = bytes.len >= 8 && blobs.same bytes[0..8] "GRDNREV2"

fn encode tips view std.fs.Token -> buffer SIZE byte = {
  var bytes = buffer SIZE byte
  for b in "GRDNREV2" { push bytes b }
  for t in tips {
    var wire = arr 24 byte
    store wire 0 t
    for b in wire { push bytes b }
  }
  bytes
}

fn single t std.fs.Token -> buffer SIZE byte = {
  var tips = buffer TIPS std.fs.Token
  push tips t
  encode tips
}

fn before a std.fs.Token, b std.fs.Token -> bool = {
  if a.epoch[0] != b.epoch[0] then return a.epoch[0] < b.epoch[0]
  if a.epoch[1] != b.epoch[1] then return a.epoch[1] < b.epoch[1]
  a.serial < b.serial
}

fn parse bytes str -> opt Tips = {
  if !marked bytes || bytes.len > SIZE || bytes.len % 24 != 8 then return None
  var tips = buffer TIPS std.fs.Token
  for i in 0..bytes.len / 24 {
    let t = try decode std.fs.Token bytes[8 + 24 * i..32 + 24 * i]
    if i > 0 && !before tips[i - 1] t then return None
    push tips t
  }
  Some tips
}

-- A save's group in this journal. Catalogue events never match, since
-- their serials carry a bit that no save has.
fn slotof t std.fs.Token -> int = {
  if t.serial & collection.CATALOG != 0 then return -1
  for j in 0..publication.groups.len {
    let i = publication.groups.len - 1 - j
    if std.fs.same t (publication.token publication.groups[i].edit.stamp) then return i
  }
  -1
}

-- Reduce any installed saves to the revision that contains them all.
fn reduce tokens view std.fs.Token -> std.fs.Status, Tips = {
  use std.fs
  var tips = buffer TIPS fs.Token
  for i in 0..tokens.len {
    let slot = slotof tokens[i]
    if slot < 0 then return fs.Missing, tips
    var covered = false
    for j in 0..tokens.len {
      if i == j then continue
      if fs.same tokens[i] tokens[j] then {
        if j < i then covered = true
        continue
      }
      let other = slotof tokens[j]
      if other < 0 then return fs.Missing, tips
      if resolver.sees (ref publication.groups[other]) slot publication.groups[slot].edit.stamp then covered = true
    }
    if covered then continue
    if tips.len == TIPS then return fs.Full, tips
    push tips tokens[i]
    var k = tips.len - 1
    while k > 0 && before tokens[i] tips[k - 1] {
      tips[k] = tips[k - 1]
      k = k - 1
    }
    tips[k] = tokens[i]
  }
  return fs.Ok, tips
}

-- Admit a save and everything it follows into a projection.
fn mark slot int, ready ref views.Selection = {
  let g = ref publication.groups[slot]
  assert slot < ready.len && g.edit.context.len == 0
  ready[slot] = resolver.Ready
  for i in 0..slot {
    if i / 64 < g.known.len && g.known[i / 64] & u64 1 << u64 (i % 64) != 0 then ready[i] = resolver.Ready
  }
}

-- The revision that the running commit assigns. Its record is yet to be
-- written. Whatever the result, nothing may find it here afterwards.
type Recent = rec stamp resolver.Stamp, descriptor std.fs.BlobInfo, tips Tips

global recent opt Recent

fn describe tips Tips, created int, modified int -> std.fs.BlobInfo = {
  let bytes = encode tips
  std.fs.blobinfo bytes.len created modified (sha256 bytes)
}

-- The revision that a catalogue body names, or None for an ordinary file.
-- The event that assigned the body carried the bytes, inline or as a save's
-- advance of its branch, or had seen an event that did, as a copy has. The
-- answer is the same in whatever order records arrive. Files on a branch can
-- hold any bytes, so none of theirs is a revision.
-- Everybody knows the empty revision by its digest.
fn named v ref resolver.Value -> opt Tips = {
  let d = v.bytes
  if d.len != 64 || load int d 8 > SIZE then return None
  if let r = recent then if resolver.same v.stamp r.stamp then return Some r.tips
  if blobs.same d[32..64] (sha256 "GRDNREV2") then return Some (buffer TIPS std.fs.Token)
  let own = resolver.groupof publication.groups v.stamp
  if own < 0 then return None
  for j in 0..history.len {
    let i = history.len - 1 - j
    let h = ref history[i]
    let advance = h.branch != 0 && blobs.same h.entry d
    if !advance && !(h.branch == 0 && h.small && blobs.same h.info.descriptor d) then continue
    let slot = eventof h.stamp
    if slot < 0 || slot != own && !resolver.sees (ref publication.groups[own]) slot publication.groups[slot].edit.stamp then continue
    if advance then {
      var tips = buffer TIPS std.fs.Token
      push tips h.stamp
      return Some tips
    }
    return parse h.body[0..load int d 8]
  }
  None
}

-- The saves that two revisions share. Both are closed, so what they share
-- is closed too, and its maximal saves name it.
fn common a str, b str, tokens ref buffer std.fs.Token -> std.fs.Status = {
  let count = publication.groups.len
  var left = views.pending count
  var right = views.pending count
  let known = include a left
  if known != std.fs.Ok then return known
  let other = include b right
  if other != std.fs.Ok then return other
  for i in 0..count { if right[i] != resolver.Ready then left[i] = resolver.Pending }
  for t in compact.parents (collection.contextof left) { push tokens t }
  std.fs.Ok
}

fn include bytes str, ready ref views.Selection -> std.fs.Status = {
  if let tips = parse bytes then {
    for t in tips {
      let slot = slotof t
      if slot < 0 then return std.fs.Missing
      mark slot ready
    }
    return std.fs.Ok
  }
  std.fs.Invalid
}

-- The catalogue event of a record.
fn eventof t std.fs.Token -> int = {
  for i in 0..publication.groups.len {
    let s = publication.groups[i].edit.stamp
    if collection.catalogued s && s.seq == t.serial | collection.CATALOG && s.replica[0] == t.epoch[0] && s.replica[1] == t.epoch[1] then return i
  }
  -1
}

-- Does an event in this group's past, or this group itself, close the file?
fn closedin id int, group int -> bool = {
  for i in 0..group + 1 {
    let g = ref publication.groups[i]
    if !collection.catalogued g.edit.stamp || i != group && !resolver.sees (ref publication.groups[group]) i g.edit.stamp then continue
    for f in publication.facts[g.start..g.start + g.count] {
      if f.op == resolver.Delete && f.id == id then return true
    }
  }
  false
}

-- The saves of this group's assignment to a branch that are late. Somebody
-- closed the branch, no close had seen the assignment, and no event that has
-- seen it selects the save again. Each counts by itself, since a revision that
-- goes on from late work can have some of an assignment's saves. A save on the
-- same branch that lacks contents here goes on from nothing, since nobody can
-- open it here to get at what it follows. One that a publication brought from
-- another closed branch still hides what it follows there.
fn latein id int, group int, tips Tips, lacks ref views.Groups -> Tips = {
  var rest = buffer TIPS std.fs.Token
  var closed = false
  let own = publication.groups[group].edit.stamp
  for i in 0..publication.groups.len {
    let g = ref publication.groups[i]
    if i == group || !collection.catalogued g.edit.stamp then continue
    for f in publication.facts[g.start..g.start + g.count] {
      if f.op != resolver.Delete || f.id != id then continue
      if resolver.sees g group own then return rest
      closed = true
    }
  }
  if !closed then return rest
  var ready = views.pending publication.groups.len
  for i in 0..publication.groups.len {
    let g = ref publication.groups[i]
    if i == group || !collection.catalogued g.edit.stamp || !resolver.sees g group own then continue
    for k in g.start..g.start + g.count {
      let f = ref publication.facts[k]
      if f.op == resolver.Delete || !resolver.same f.fields.body.stamp g.edit.stamp then continue
      if let next = named f.fields.body then {
        if f.id == id && lacksany next lacks then continue
        for t in next { mark (slotof t) ready }
        var all = true
        for t in tips { if ready[slotof t] != resolver.Ready then all = false }
        if all then return rest
      }
    }
  }
  for t in tips { if ready[slotof t] != resolver.Ready then push rest t }
  rest
}

fn lacksany tips Tips, lacks ref views.Groups -> bool = {
  for t in tips { if retention.has lacks (slotof t) then return true }
  false
}

-- Does the entry have a body? A closed branch has none, also when it is still
-- there as a folder.
fn assigned id int -> bool = {
  for h in projection.currentheads { if h.id == id then return true }
  false
}

-- The late saves that this fact gave a branch that was closed without it. Not
-- looked for if all of them lack contents.
fn lateat group int, f ref resolver.Fact, lacks ref views.Groups -> opt Tips = {
  if f.op == resolver.Delete || !resolver.same f.fields.body.stamp publication.groups[group].edit.stamp || assigned f.id then return None
  if let tips = named f.fields.body then {
    var some = false
    for t in tips { if !retention.has lacks (slotof t) then some = true }
    if !some then return None
    let rest = latein f.id group tips lacks
    if rest.len != 0 then return Some rest
  }
  None
}

-- Add a token unless the revision has as many members as one can hold, or
-- no view could show all their files. The first is not checked, since an
-- honest author had it open.
fn grow part ref buffer TIPS std.fs.Token, t std.fs.Token -> bool = {
  var more = buffer std.fs.Token
  for p in part { push more p }
  push more t
  let status, tips = reduce more
  if status != std.fs.Ok then return false
  var ready = views.pending publication.groups.len
  for tip in tips { mark (slotof tip) ready }
  if part.len != 0 && !collection.fits (ref ready) then return false
  part = tips
  true
}

-- The late saves of a closed branch that are not among these, with all that
-- they follow.
fn lateon id int, lacks ref views.Groups -> views.Selection = {
  var ready = views.pending publication.groups.len
  for i in 0..publication.groups.len {
    let g = ref publication.groups[i]
    if !collection.catalogued g.edit.stamp then continue
    for k in g.start..g.start + g.count {
      let f = ref publication.facts[k]
      if f.id != id then continue
      if let tips = lateat i f lacks then for t in tips {
        if !retention.has lacks (slotof t) then mark (slotof t) ready
      }
    }
  }
  ready
}

-- The first closed branch after this File ID that has late saves, and the
-- revision they make up. One that needs more members than a revision holds,
-- or more files than a view can show, comes in parts: once the first part has
-- a branch, the rest is next. A save that another one follows is no member.
-- The newest comes first and the first that has no room ends the part, so
-- every replica that has their contents makes the same parts. A save that
-- lacks some here would keep the others from opening, so it comes after them.
fn late after int -> int, Tips = {
  var none = views.Groups { }
  var id = 0
  for i in 0..publication.groups.len {
    let g = ref publication.groups[i]
    if !collection.catalogued g.edit.stamp then continue
    for k in g.start..g.start + g.count {
      let f = ref publication.facts[k]
      if f.id <= after || id != 0 && f.id >= id then continue
      if let _ = lateat i f none then id = f.id
    }
  }
  var part = buffer TIPS std.fs.Token
  if id == 0 then return id, part
  let ready = lateon id none
  var all = views.packed ready
  var lacks = retention.lacking all
  let good = lateon id lacks
  for t in compact.parents (collection.contextof good) { if !grow part t then break }
  if part.len == 0 then for t in compact.parents (collection.contextof ready) {
    if !grow part t then break
  }
  return id, part
}

-- Admit what every current assignment of a branch selects. False means
-- that the entry has no assignment left or is not a branch.
fn markentry heads view resolver.Head, id int, ready ref views.Selection -> bool = {
  var found = false
  for i in 0..heads.len {
    let h = ref heads[i]
    if h.id != id then continue
    if let tips = named h.body then {
      for t in tips {
        let slot = slotof t
        if slot < 0 then return false
        mark slot ready
      }
      found = true
    } else return false
  }
  found
}

-- An exact revision is one save, the body some branch entry once had, or
-- the late saves of a closed branch.
fn find digest std.fs.Digest -> opt Tips = {
  for i in 0..publication.groups.len {
    let s = publication.groups[i].edit.stamp
    if collection.catalogued s then continue
    let bytes = single (publication.token s)
    if blobs.same (sha256 bytes) digest then return parse bytes
  }
  for i in 0..history.len {
    let h = ref history[i]
    if h.branch != 0 || !h.small || !blobs.same h.info.descriptor[32..64] digest || load int h.info.descriptor 8 > SIZE then continue
    return parse h.body[0..load int h.info.descriptor 8]
  }
  var after = 0
  loop {
    let id, tips = late after
    if id == 0 then return None
    if blobs.same (sha256 (encode tips)) digest then return Some tips
    after = id
  }
}
