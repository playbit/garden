-- File slots and immutable binding/version chains serve pinned readers. Only
-- the resolver's visible rows and heads are installed in those chains.
type Body = rec stamp std.fs.Token, descriptor std.fs.BlobInfo

-- Bodies counts the alternatives, and body names the only one. Nearly every
-- file has just that, which info describes. Heads has them all if this is an
-- epoch's archive.
type Version = rec
  generation int,
  previous int,
  groups int,
  bodygroup std.fs.Digest,
  heads slice Body,
  bodies int,
  body std.fs.Token,
  info std.fs.FileInfo

global versions buffer Version

-- One-based first free slot. A free version links the next in previous.
global freeversion int

fn addversion v ref Version -> int = {
  if freeversion == 0 then {
    push versions (copy v)
    return versions.len
  }
  let slot = freeversion
  freeversion = versions[slot - 1].previous
  versions[slot - 1] = copy v
  slot
}

fn dropversions node int = {
  var h = tree.nodes[node].head
  while h != 0 {
    let next = versions[h - 1].previous
    versions[h - 1] = Version { previous = freeversion }
    freeversion = h
    h = next
  }
}

global currentheads buffer resolver.Head
global pinned arr HANDLES buffer GENERATIONS Body

fn alternatives heads view resolver.Head, id int -> buffer Body = {
  var result = buffer Body
  for i in resolver.headof heads id..heads.len {
    let h = ref heads[i]
    if h.id != id then break
    push result Body { publication.token h.body.stamp, try decode std.fs.BlobInfo h.body.bytes }
  }
  result
}

-- Materialize alternatives only for readers that inspect them. A file
-- version names its immutable group prefix. Even a list that first opens
-- an old entry after publication can reconstruct precisely that selection.
fn pin handle int, node int, generation int = {
  let h = tree.versionat node generation
  let result = ref pinned[handle]
  trim result
  if h == 0 then return
  let id = tree.nodes[node].id
  let view = tree.nodes[node].view
  if versions[h - 1].bodies <= 1 then {
    if versions[h - 1].bodies == 1 then push result Body { versions[h - 1].body, versions[h - 1].info.descriptor }
    return
  }
  if epoch_archive.active () then {
    for head in versions[h - 1].heads { push result head }
    return
  }
  let count = versions[h - 1].groups
  let ready = views.selection view count
  var rows = buffer resolver.Row
  var heads = buffer resolver.Head
  var work = resolver.Work { }
  assert resolver.snapshot 1 publication.groups[0..count] publication.facts ready rows heads (ref work)
  for head in alternatives heads id { push result head }
}

-- Conditional tokens identify the whole selection. A competing head, a
-- fallback binding or a bodyless restoration cannot reuse a writer's token
-- for a different result. Each direct edit keeps its authored reply token
-- when that exact selection is visible, independent of arrival order.
type Witness = rec signature std.fs.Digest, token std.fs.Token, next int

const WITNESSES int = 2 * (tree.FILES + tree.CATALOGUE) + GENERATIONS

global witnesses buffer WITNESSES Witness

-- The newest witness of each bucket, plus one. Each leads to the one before.
const BUCKETS int = 4096

global newest arr BUCKETS int

fn bucket digest std.fs.Digest -> int = int (load u16 digest 0) % BUCKETS

fn witness digest std.fs.Digest, token std.fs.Token = {
  let b = bucket digest
  push witnesses Witness { digest, token, newest[b] }
  newest[b] = witnesses.len
}

fn signature row ref resolver.Row, heads slice Body -> std.fs.Digest = {
  var bytes = arr 415 byte
  store bytes 0 (load u64 "GRDNREV1" 0)
  store bytes 8 filesystem
  store bytes 24 row.file.id
  store bytes 32 row.parent
  store bytes 40 (publication.token row.origin)
  store bytes 64 (publication.token row.direct)
  store bytes 88 (publication.token row.fields.body.stamp)
  store bytes 112 (publication.token row.fields.kind.stamp)
  store bytes 136 (publication.token row.fields.alias.stamp)
  std.blit bytes[160..160 + row.name.len] row.name
  var digest = sha256 bytes[0..160 + row.name.len]
  for h in heads {
    var next = arr 56 byte
    store next 0 digest
    store next 32 h.stamp
    digest = sha256 next
  }
  digest
}

fn revision row ref resolver.Row, heads slice Body -> std.fs.Token = {
  use std.fs
  if epoch_archive.active () then return epoch_archive.revision row heads
  if row.file.id == 1 && row.direct.clock == 0 then return fs.Token { try decode fs.Epoch filesystem, 18446744073709551615 }
  let digest = signature row heads
  var link = newest[bucket digest]
  while link != 0 {
    let w = ref witnesses[link - 1]
    if blobs.same w.signature digest then return w.token
    link = w.next
  }
  fs.Token { try decode fs.Epoch digest[0..16], 0x8000000000000000 | load u64 digest 16 }
}

fn remember changes view resolver.Fact, rows view resolver.Row, heads view resolver.Head, c ref publication.Command, op int = {
  for f in changes {
    if f.op == resolver.Fallback || f.op == resolver.Delete then continue
    let i = resolver.rowof rows (publication.file f.id)
    let bodies = alternatives heads f.id
    var token = c.stamp
    if f.op == resolver.Birth && copies.rows.len > 1 then {
      let offset = f.id - copies.rows[0].info.file
      let ordinal = if op == std.fs.COPY then offset else copies.rows.len - 1 - offset
      token = tree.birthrevision c.stamp.epoch (int c.stamp.serial) ordinal
    }
    witness (signature rows[i] bodies) token
  }
}

fn bindingchanged node int, r ref resolver.Row -> bool = {
  if node < 0 then return true
  if tree.nodes[node].id == 1 then return false
  let b = ref tree.bindings[tree.nodes[node].binding]
  b.retired != 0 || tree.nodes[b.parent].id != r.parent || !blobs.same b.name r.name
}

fn room rows view resolver.Row -> bool = {
  let births, bindings = need 0 rows
  let nodes, links = tree.spare 0
  births <= nodes && bindings <= links
}

fn need view int, rows view resolver.Row -> int, int = {
  var births = 0
  var bindings = 0
  for i in 0..rows.len {
    let r = ref rows[i]
    let n = tree.byidin view r.file.id
    if n < 0 then births = births + 1
    if bindingchanged n r then bindings = bindings + 1
  }
  return births, bindings
}

fn sameassignments before view resolver.Head, after view resolver.Head, id int -> bool = {
  var j = resolver.headof after id
  for i in resolver.headof before id..before.len {
    if before[i].id != id then break
    if j == after.len || after[j].id != id || !resolver.samevalue before[i].body after[j].body then return false
    j = j + 1
  }
  j == after.len || after[j].id != id
}

-- Allocate every identity before linking children. ID order need not be
-- containment order, e.g. after a cross-branch move.
-- A simple move follows the identity. A changed set of content
-- assignments invalidates a private writer, including a losing head.
fn install saved ref Saved, rows view resolver.Row, heads view resolver.Head, count int = {
  installview 0 publication.rows currentheads rows heads count (history.len + 1)
  push history (copy saved)
  changed ()
}

fn installview view int, before view resolver.Row, beforeheads view resolver.Head, rows view resolver.Row, heads view resolver.Head, count int, gen int = {
  for r in before {
    if r.file.id == 1 then continue
    if resolver.rowof rows r.file < 0 then {
      let node = tree.byidin view r.file.id
      tree.bindings[tree.nodes[node].binding].retired = gen
      backlinks.set backlinks.BODIES node None
      backlinks.set backlinks.ALIASES node None
    }
  }
  for r in rows {
    if tree.byidin view r.file.id >= 0 then continue
    tree.addnode view r.file.id
    if nextid >= 2 && r.file.id >= nextid && r.file.id <= lastid then nextid = if r.file.id == 9223372036854775807 then 0 else r.file.id + 1
  }
  for i in 0..rows.len {
    use std.fs
    let r = ref rows[i]
    let id = r.file.id
    let n = tree.byidin view id
    let node = ref tree.nodes[n]
    let old = resolver.rowof before r.file
    let bound = id != 1 && (node.binding == 0 || bindingchanged n r)
    if bound then {
      if node.binding != 0 && tree.bindings[node.binding].retired == 0 then tree.bindings[node.binding].retired = gen
      tree.bind n (tree.byidin view r.parent) r.name gen
    }
    let bodies = alternatives heads id
    let h = node.head
    let fields = old < 0 || !resolver.samefields before[old].fields r.fields
    var selected = publication.info r
    selected.revision = revision r bodies
    let revised = h == 0 || !fs.same versions[h - 1].info.revision selected.revision
    let active = old < 0 || r.active != before[old].active
    if !bound && !fields && !revised && !active then continue
    if active || !resolver.samealias before[old].fields.alias r.fields.alias then node.aliasversion = gen
    if fields || old >= 0 && !sameassignments beforeheads heads id then node.content = gen
    let direct = if !r.active && fs.hasblob selected then Some selected.blob else None
    backlinks.set backlinks.BODIES n direct
    if let alias = selected.alias then {
      backlinks.set backlinks.ALIASES n (Some (backlinks.refkey alias))
    } else backlinks.set backlinks.ALIASES n None
    let pinnedheads = if epoch_archive.active () then bodies else buffer Body
    let bodygroup = if membership.journal.current.pinned && fs.hasblob selected then epoch_archive.assigning (publication.token r.fields.body.stamp) else arr 32 byte
    let only = if bodies.len == 1 then bodies[0].stamp else fs.any ()
    if bodies.len == 1 then assert std.ap.equal bodies[0].descriptor selected.descriptor
    var next = Version { gen, h, count, bodygroup, pinnedheads, bodies.len, only, selected }
    node.head = addversion next
  }
}

-- Compare all mounted forward rows, including binding names, selected
-- fields and alternatives, against a fresh projection of the retained log.
fn check -> bool = {
  var rows = buffer resolver.Row
  var heads = buffer resolver.Head
  var work = resolver.Work { }
  let ready = views.selection 0 publication.groups.len
  if !resolver.snapshot 1 publication.groups publication.facts ready rows heads (ref work) then return false
  var seen = 0
  for n in 0..tree.nodes.len {
    if tree.nodes[n].id == 0 || tree.nodes[n].view != 0 || tree.live n != std.fs.Ok then continue
    let i = resolver.rowof rows (publication.file tree.nodes[n].id)
    if i < 0 || bindingchanged n rows[i] then return false
    let mounted = tree.infoat n history.len
    let selected = publication.info rows[i]
    if !blobs.same mounted.blob selected.blob || !blobs.same mounted.descriptor selected.descriptor || !blobs.same mounted.kind selected.kind || !tree.sametarget mounted.alias selected.alias then return false
    let bodies = alternatives heads mounted.file
    if !std.fs.same mounted.revision (revision rows[i] bodies) then return false
    if !sameassignments currentheads heads mounted.file then return false
    seen = seen + 1
  }
  seen == rows.len && backlinks.check ()
}
