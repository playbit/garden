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

-- The revision that the running commit decoded, whose record is yet to be
-- written. Whatever its result, nothing may find it here afterwards.
type Recent = rec descriptor std.fs.BlobInfo, tips Tips

global recent opt Recent

fn describe tips Tips, created int, modified int -> std.fs.BlobInfo = {
  let bytes = encode tips
  let d = std.fs.blobinfo bytes.len created modified (sha256 bytes)
  recent = Some Recent { d, tips }
  d
}

-- The revision that a catalogue body names, or None for an ordinary file.
-- A body is either inline in the catalogue record that wrote it, or follows
-- from the save that advanced the branch. Files on a branch can hold any
-- bytes, so none of theirs is a revision.
fn named d str -> opt Tips = {
  if d.len != 64 || load int d 8 > SIZE then return None
  if let r = recent then if blobs.same d r.descriptor then return Some r.tips
  for j in 0..history.len {
    let i = history.len - 1 - j
    let h = ref history[i]
    if h.branch != 0 && blobs.same h.entry d then {
      var tips = buffer TIPS std.fs.Token
      push tips h.stamp
      return Some tips
    }
    if h.branch == 0 && h.bodyoffset > 0 && blobs.same h.info.descriptor d then {
      var bytes = arr SIZE byte
      let n = load int d 8
      if compact.read i 0 bytes[0..n] != blobs.Ok then return None
      return parse bytes[0..n]
    }
  }
  None
}

-- Did `named` find no revision because the body's record did not read?
fn unread d str -> bool = {
  if d.len != 64 || load int d 8 > SIZE then return false
  let i = compact.find (sha256 d)
  var bytes = arr SIZE byte
  i >= 0 && compact.read i 0 bytes[0..load int d 8] != blobs.Ok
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

-- Admit what every current assignment of a branch selects. False means
-- that the entry has no assignment left or is not a branch.
fn markentry heads view resolver.Head, id int, ready ref views.Selection -> bool = {
  var found = false
  for h in heads {
    if h.id != id then continue
    if let tips = named h.body.bytes then {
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

-- An exact revision is one save, or the body some branch entry once had.
fn find digest std.fs.Digest -> opt Tips = {
  for i in 0..publication.groups.len {
    let s = publication.groups[i].edit.stamp
    if collection.catalogued s then continue
    let bytes = single (publication.token s)
    if blobs.same (sha256 bytes) digest then return parse bytes
  }
  for h in history {
    if h.branch == 0 && h.bodyoffset > 0 && blobs.same h.info.descriptor[32..64] digest then return named h.info.descriptor
  }
  None
}
