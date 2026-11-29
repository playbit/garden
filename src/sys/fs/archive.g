-- Keep the original generation keys. Each record identifies its own layout.
const HEADER int = 184

const GRANT_HEADER int = HEADER + 8
const RECORD_MAX int = GRANT_HEADER + std.fs.PATH_MAX
const EDIT_HEADER int = 96

-- The preceding records of this mount are the author's exact observation.
-- Replay only against that prefix. The source ID selects its physical subtree
-- for delete, or its placement and selected contents for move.
fn replayedit wire str, saved ref Saved -> std.fs.Status = {
  if wire.len < EDIT_HEADER || !blobs.same wire[24..40] filesystem then return std.fs.Damaged
  let node = tree.byid (load int wire 40)
  let stamp = try decode std.fs.Token wire[48..72]
  if stamp.serial != u64 (history.len + 1) then return std.fs.Damaged
  saved.grant = load int wire 72
  let scope = tree.byid saved.grant
  if scope < 0 || receipt saved.grant saved.request != 0 then return std.fs.Damaged
  let dest = load int wire 80
  let mode = load int wire 88
  let name = wire[EDIT_HEADER..wire.len]
  var parent = -1
  var occupied = -1
  if dest == 0 then {
    if mode != 0 || name.len != 0 then return std.fs.Damaged
    saved.op = std.fs.DELETE
  } else {
    parent = tree.byid dest
    if parent < 0 || mode != 0 && mode != std.fs.EXCLUSIVE || !resolver.names.component name then return std.fs.Damaged
    occupied = tree.child parent name
    saved.op = std.fs.MOVE
  }
  if tree.bindingcheck scope node parent occupied mode != std.fs.Ok then return std.fs.Damaged
  tree.mutate saved stamp node parent name occupied
  std.fs.Ok
}

fn restore -> std.fs.Status = {
  for i in 0..GENERATIONS {
    let k = key (i + 1)
    var wire = arr RECORD_MAX byte
    let n = recordread k 0 wire[0..0]
    if n == -66 then return std.fs.Ok
    if n < 0 then return status (blobs.failure n)
    if n < 24 || n > wire.len then return std.fs.Damaged
    let read = recordread k 0 wire[0..n]
    if read < 0 then return status (blobs.failure read)
    if read != n then return std.fs.Damaged
    var saved = Saved { grant = 1 }
    saved.request = try decode std.fs.RequestId wire[8..24]
    if saved.request.client == 0 || saved.request.number == 0 then return std.fs.Damaged
    if blobs.same wire[0..8] "GRDNFIL4" then {
      if replayedit wire[0..n] saved != std.fs.Ok then return std.fs.Damaged
      continue
    }
    if n <= 168 then return std.fs.Damaged
    saved.info = try decode std.fs.FileInfo wire[24..168]
    let info = saved.info
    if info.revision.serial != u64 (i + 1) || info.file <= 1 then return std.fs.Damaged
    if !blobs.same info.filesystem filesystem || !blobs.same info.blob (sha256 info.descriptor) then return std.fs.Damaged
    if !blobs.same info.descriptor[0..8] "GRDNBLB1" then return std.fs.Damaged
    var start = HEADER
    var parent = 0
    var first = 0
    if blobs.same wire[0..8] "GRDNFIL1" then {
      start = 168
      if !resolver.names.component wire[start..n] then return std.fs.Damaged
      if tree.child parent wire[start..n] < 0 then first = info.file
    } else {
      if blobs.same wire[0..8] "GRDNFIL3" then {
        start = GRANT_HEADER
        if n <= start then return std.fs.Damaged
        saved.grant = load int wire HEADER
        if saved.grant <= 1 then return std.fs.Damaged
      } else if !blobs.same wire[0..8] "GRDNFIL2" || n <= HEADER then return std.fs.Damaged
      parent = tree.byid (load int wire 168)
      let scope = tree.byid saved.grant
      if scope < 0 || tree.access scope parent != std.fs.Ok then return std.fs.Damaged
      first = load int wire 176
    }
    if receipt saved.grant saved.request != 0 then return std.fs.Damaged
    let path = wire[start..n]
    let count = tree.components path
    if count == 0 then return std.fs.Damaged
    let existing = tree.child parent path[0..tree.endof path 0]
    if first == 0 then {
      if count != 1 || existing < 0 || tree.nodes[existing].id != info.file then return std.fs.Damaged
    } else {
      if first < 2 || first > info.file || count - 1 != info.file - first || existing >= 0 then return std.fs.Damaged
      if count > tree.NODES - tree.nodes.len then return std.fs.Damaged
      for entry in tree.nodes {
        if entry.id >= first && entry.id <= info.file then return std.fs.Damaged
      }
    }
    tree.apply parent path first saved
  }
  std.fs.Ok
}

fn install saved ref Saved, parent int, path str, first int, sync bool -> std.fs.Status = {
  let start = if saved.grant == 1 then HEADER else GRANT_HEADER
  let n = start + path.len
  var wire = arr RECORD_MAX byte
  if saved.grant == 1 then store wire 0 (load u64 "GRDNFIL2" 0) else {
    store wire 0 (load u64 "GRDNFIL3" 0)
    store wire HEADER saved.grant
  }
  store wire 8 saved.request
  store wire 24 saved.info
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
