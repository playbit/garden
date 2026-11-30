-- Keep the original generation keys. Each record identifies its own layout.
const HEADER int = 184

const GRANT_HEADER int = HEADER + 8
const META_HEADER int = 232
const RECORD_MAX int = META_HEADER + 255 + std.fs.PATH_MAX
const EDIT_HEADER int = 96

-- Bits describe the edited fields. The stored prefix through the descriptor
-- keeps its published v1 layout irrespective of the G client FileInfo.
const BODY u64 = 1

const KIND u64 = 2
const ALIAS u64 = 4

fn baseinfo wire str -> std.fs.FileInfo = {
  use std.fs
  fs.FileInfo { filesystem = try decode arr 16 byte wire[24..40], file = load int wire 40, revision = try decode fs.Token wire[48..72], blob = try decode fs.Digest wire[72..104], descriptor = try decode fs.BlobInfo wire[104..168] }
}

fn header wire view byte, saved ref Saved = {
  store wire 8 saved.request
  store wire 24 saved.info.filesystem
  store wire 40 saved.info.file
  store wire 48 saved.info.revision
  store wire 72 saved.info.blob
  store wire 104 saved.info.descriptor
}

fn validbody info ref std.fs.FileInfo -> bool = {
  let size = load int info.descriptor 8
  size >= 0 && size <= blobs.CAPACITY - blobs.HEADER && blobs.same info.descriptor[0..8] "GRDNBLB1" && blobs.same info.blob (sha256 info.descriptor)
}

fn newids first int, last int, count int -> bool = {
  if first < 2 || first > last || count == 0 || count - 1 != last - first || count > tree.NODES - tree.nodes.len then return false
  for entry in tree.nodes { if entry.id >= first && entry.id <= last then return false }
  true
}

fn targetaccess scope int, target opt std.fs.FileRef -> std.fs.Status = {
  if let to = target then {
    if !blobs.same filesystem to.filesystem then return std.fs.Denied
    return tree.access scope (tree.byid to.file)
  }
  std.fs.Ok
}

-- A v5 update names an existing File ID directly. A birth names its physical
-- parent and fresh suffix. Applying an unchanged metadata patch records just
-- the retry receipt with the old revision; it does not edit the file.
fn applymeta node int, parent int, path str, first int, flags u64, saved ref Saved = {
  if first != 0 then {
    tree.apply parent path first saved
    return
  }
  let prev = tree.infoat node history.len
  if flags & BODY == 0 && tree.sametarget prev.alias saved.info.alias && blobs.same prev.kind saved.info.kind then {
    saved.info = prev
    push history (copy saved)
  } else tree.update node saved
}

fn replaymeta wire str, saved ref Saved -> std.fs.Status = {
  use std.fs
  if wire.len < META_HEADER then return fs.Damaged
  saved.info = baseinfo wire
  if saved.info.revision.serial != u64 (history.len + 1) || !blobs.same saved.info.filesystem filesystem || saved.info.file <= 0 then return fs.Damaged
  let dest = load int wire 168
  let first = load int wire 176
  saved.grant = load int wire 184
  let scope = tree.byid saved.grant
  if scope < 0 || receipt saved.grant saved.request != 0 then return fs.Damaged
  let flags = load u64 wire 192
  if flags > ALIAS then return fs.Damaged
  let kindlen = load int wire 224
  if kindlen < 0 || kindlen > 255 || kindlen > wire.len - META_HEADER then return fs.Damaged
  let kind = wire[META_HEADER..META_HEADER + kindlen]
  if !resolver.names.utf8 kind then return fs.Damaged
  for b in kind { push saved.info.kind b }
  let target = fs.FileRef { try decode arr 16 byte wire[200..216], load int wire 216 }
  if target.file < 0 then return fs.Damaged
  let zero = arr 16 byte
  if target.file > 0 then saved.info.alias = Some target else if !blobs.same target.filesystem zero then return fs.Damaged
  let path = wire[META_HEADER + kindlen..wire.len]
  let parent = tree.byid dest
  let node = tree.byid saved.info.file
  var prev = fs.FileInfo { }
  if first == 0 then {
    if dest != 0 || path.len != 0 || tree.access scope node != fs.Ok then return fs.Damaged
    prev = tree.infoat node history.len
    if flags == ALIAS && target.file > 0 && tree.visible tree.nodes[node].child history.len != 0 then return fs.Damaged
    if flags != ALIAS && flags != 0 && tree.visible tree.nodes[node].child history.len == 0 then if let active = prev.alias then return fs.Damaged
  } else {
    if flags & BODY == 0 && (flags != ALIAS || target.file == 0) then return fs.Damaged
    if tree.access scope parent != fs.Ok || !newids first saved.info.file (tree.components path) then return fs.Damaged
    if tree.visible tree.nodes[parent].child history.len == 0 then if let active = (tree.infoat parent history.len).alias then return fs.Damaged
    if tree.child parent path[0..tree.endof path 0] >= 0 then return fs.Damaged
  }
  if flags & BODY != 0 then {
    if !validbody (ref saved.info) then return fs.Damaged
  } else if !blobs.same prev.blob saved.info.blob || !blobs.same prev.descriptor saved.info.descriptor then return fs.Damaged
  if flags == ALIAS then {
    if targetaccess scope saved.info.alias != fs.Ok then return fs.Damaged
  } else if !tree.sametarget prev.alias saved.info.alias then return fs.Damaged
  if flags & KIND == 0 && !blobs.same prev.kind kind then return fs.Damaged
  applymeta node parent path first flags saved
  fs.Ok
}

fn installmeta saved ref Saved, parent int, path str, first int, flags u64, sync bool -> std.fs.Status = {
  var wire = arr RECORD_MAX byte
  store wire 0 (load u64 "GRDNFIL5" 0)
  header wire saved
  if first != 0 then store wire 168 tree.nodes[parent].id
  store wire 176 first
  store wire 184 saved.grant
  store wire 192 flags
  if let to = saved.info.alias then {
    store wire 200 to.filesystem
    store wire 216 to.file
  }
  store wire 224 saved.info.kind.len
  for i in 0..saved.info.kind.len { wire[META_HEADER + i] = saved.info.kind[i] }
  var end = META_HEADER + saved.info.kind.len
  if first != 0 then {
    for i in 0..path.len { wire[end + i] = path[i] }
    end = end + path.len
  }
  commitrecord wire[0..end] (int saved.info.revision.serial) sync
}

-- The preceding records of this mount are the author's exact observation.
-- Replay only against that prefix. The source ID selects its physical subtree
-- for delete, or its placement and selected contents for move.
fn replayedit wire str, saved ref Saved -> std.fs.Status = {
  use std.fs
  if wire.len < EDIT_HEADER || !blobs.same wire[24..40] filesystem then return fs.Damaged
  let node = tree.byid (load int wire 40)
  let stamp = try decode fs.Token wire[48..72]
  if stamp.serial != u64 (history.len + 1) then return fs.Damaged
  saved.grant = load int wire 72
  let scope = tree.byid saved.grant
  if scope < 0 || receipt saved.grant saved.request != 0 then return fs.Damaged
  let dest = load int wire 80
  let mode = load int wire 88
  let name = wire[EDIT_HEADER..wire.len]
  var parent = -1
  var occupied = -1
  if dest == 0 then {
    if mode != 0 || name.len != 0 then return fs.Damaged
    saved.op = fs.DELETE
  } else {
    parent = tree.byid dest
    if parent < 0 || mode != 0 && mode != fs.EXCLUSIVE || !resolver.names.component name then return fs.Damaged
    occupied = tree.child parent name
    saved.op = fs.MOVE
  }
  if tree.bindingcheck scope node parent occupied mode != fs.Ok then return fs.Damaged
  tree.mutate saved stamp node parent name occupied
  fs.Ok
}

-- Each range read reports the complete record extent.
fn readexact k std.fs.Digest, offset int, dest view byte, extent int -> std.fs.Status = {
  let read = recordread k offset dest
  if read < 0 then return status (blobs.failure read)
  if read == extent then std.fs.Ok else std.fs.Damaged
}

fn restore -> std.fs.Status = {
  use std.fs
  for i in 0..GENERATIONS {
    let k = key (i + 1)
    var wire = arr RECORD_MAX byte
    let n = recordread k 0 wire[0..0]
    if n == -66 then return fs.Ok
    if n < 0 then return status (blobs.failure n)
    if n < 24 then return fs.Damaged
    let probe = readexact k 0 wire[0..8] n
    if probe != fs.Ok then return probe
    if blobs.same wire[0..8] "GRDNFIL6" then {
      let copied = copywire.replay k n
      if copied != fs.Ok then return copied
      continue
    }
    if n > wire.len then return fs.Damaged
    let read = readexact k 0 wire[0..n] n
    if read != fs.Ok then return read
    var saved = Saved { grant = 1 }
    saved.request = try decode fs.RequestId wire[8..24]
    if saved.request.client == 0 || saved.request.number == 0 then return fs.Damaged
    if blobs.same wire[0..8] "GRDNFIL5" then {
      if replaymeta wire[0..n] saved != fs.Ok then return fs.Damaged
      continue
    }
    if blobs.same wire[0..8] "GRDNFIL4" then {
      if replayedit wire[0..n] saved != fs.Ok then return fs.Damaged
      continue
    }
    if n <= 168 then return fs.Damaged
    saved.info = baseinfo wire
    let info = saved.info
    if info.revision.serial != u64 (i + 1) || info.file <= 1 then return fs.Damaged
    if !blobs.same info.filesystem filesystem || !validbody (ref saved.info) then return fs.Damaged
    var start = HEADER
    var parent = 0
    var first = 0
    if blobs.same wire[0..8] "GRDNFIL1" then {
      start = 168
      if !resolver.names.component wire[start..n] then return fs.Damaged
      if tree.child parent wire[start..n] < 0 then first = info.file
    } else {
      if blobs.same wire[0..8] "GRDNFIL3" then {
        start = GRANT_HEADER
        if n <= start then return fs.Damaged
        saved.grant = load int wire HEADER
        if saved.grant <= 1 then return fs.Damaged
      } else if !blobs.same wire[0..8] "GRDNFIL2" || n <= HEADER then return fs.Damaged
      parent = tree.byid (load int wire 168)
      let scope = tree.byid saved.grant
      if scope < 0 || tree.access scope parent != fs.Ok then return fs.Damaged
      first = load int wire 176
    }
    if receipt saved.grant saved.request != 0 then return fs.Damaged
    let path = wire[start..n]
    let count = tree.components path
    if count == 0 then return fs.Damaged
    let existing = tree.child parent path[0..tree.endof path 0]
    if tree.visible tree.nodes[parent].child history.len == 0 then if let active = (tree.infoat parent history.len).alias then return fs.Damaged
    if first == 0 then {
      if count != 1 || existing < 0 || tree.nodes[existing].id != info.file then return fs.Damaged
      let prev = tree.infoat existing history.len
      if tree.visible tree.nodes[existing].child history.len == 0 then if let active = prev.alias then return fs.Damaged
      saved.info.alias = prev.alias
      saved.info.kind = prev.kind
    } else {
      if !newids first info.file count || existing >= 0 then return fs.Damaged
    }
    tree.apply parent path first saved
  }
  fs.Ok
}

fn install saved ref Saved, parent int, path str, first int, sync bool -> std.fs.Status = {
  let start = if saved.grant == 1 then HEADER else GRANT_HEADER
  let n = start + path.len
  var wire = arr RECORD_MAX byte
  if saved.grant == 1 then store wire 0 (load u64 "GRDNFIL2" 0) else {
    store wire 0 (load u64 "GRDNFIL3" 0)
    store wire HEADER saved.grant
  }
  header wire saved
  store wire 168 tree.nodes[parent].id
  store wire 176 first
  for i in 0..path.len { wire[start + i] = path[i] }
  commitrecord wire[0..n] (int saved.info.revision.serial) sync
}

fn installedit saved ref Saved, stamp std.fs.Token, node int, parent int, name str, mode int -> std.fs.Status = {
  var wire = arr RECORD_MAX byte
  store wire 0 (load u64 "GRDNFIL4" 0)
  store wire 8 saved.request
  store wire 24 filesystem
  store wire 40 tree.nodes[node].id
  store wire 48 stamp
  store wire 72 saved.grant
  if parent >= 0 then store wire 80 tree.nodes[parent].id
  store wire 88 mode
  for i in 0..name.len { wire[EDIT_HEADER + i] = name[i] }
  commitrecord wire[0..EDIT_HEADER + name.len] (int stamp.serial) true
}

fn commitrecord wire str, generation int, sync bool -> std.fs.Status = {
  let stage = recordstage wire.len
  if stage < 0 then return status (blobs.failure stage)
  let wrote = recordwrite 0 wire
  if wrote < 0 then {
    assert recordfinish "" == 0
    return status (blobs.failure wrote)
  }
  let k = key generation
  let committed = if sync then recordfinish k else recordpublish k
  if committed < 0 then return status (blobs.failure committed)
  std.fs.Ok
}
