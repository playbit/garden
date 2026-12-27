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

fn validbody info ref std.fs.FileInfo -> bool = {
  let size = load int info.descriptor 8
  size >= 0 && size <= blobs.CAPACITY - blobs.HEADER && blobs.same info.descriptor[0..8] "GRDNBLB1" && blobs.same info.blob (sha256 info.descriptor)
}

fn newids first int, last int, count int -> bool = {
  let spare, _ = tree.spare ()
  if first < 2 || first > last || count == 0 || count - 1 != last - first || count > spare then return false
  for entry in tree.nodes { if entry.id >= first && entry.id <= last then return false }
  true
}

fn targetaccess scope int, target opt std.fs.FileRef -> std.fs.Status = {
  if let to = target then {
    if !blobs.same filesystem to.filesystem then return std.fs.Denied
    return if scope < 0 then std.fs.Missing else tree.access scope (tree.byidin tree.nodes[scope].view to.file)
  }
  std.fs.Ok
}

-- A v5 update names an existing File ID directly. A birth names its physical
-- parent and fresh suffix. Applying an unchanged metadata patch records just
-- the retry receipt with the old revision; it does not edit the file.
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
    if flags != ALIAS && flags != 0 && tree.visible tree.nodes[node].child history.len == 0 then if let _ = prev.alias then return fs.Damaged
  } else {
    if flags & BODY == 0 && (flags != ALIAS || target.file == 0) then return fs.Damaged
    if tree.access scope parent != fs.Ok || !newids first saved.info.file (tree.components path) then return fs.Damaged
    if tree.visible tree.nodes[parent].child history.len == 0 then if let _ = (tree.infoat parent history.len).alias then return fs.Damaged
    if tree.child parent path[0..tree.endof path 0] >= 0 then return fs.Damaged
  }
  if flags & BODY != 0 then {
    if !validbody (ref saved.info) then return fs.Damaged
  } else if !blobs.same prev.blob saved.info.blob || !blobs.same prev.descriptor saved.info.descriptor then return fs.Damaged
  if flags == ALIAS then {
    if targetaccess scope saved.info.alias != fs.Ok then return fs.Damaged
  } else if !tree.sametarget prev.alias saved.info.alias then return fs.Damaged
  if flags & KIND == 0 && !blobs.same prev.kind kind then return fs.Damaged
  var command = publication.closecmd 0 parent path first flags saved
  publication.local command saved false false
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
  var command = publication.bindingcmd stamp node parent name occupied mode
  publication.local command saved false false
}

-- Each range read reports the complete record extent.
fn readexact k str, offset int, dest view byte, extent int -> std.fs.Status = {
  let read = recordread k offset dest
  if read < 0 then return status (blobs.failure read)
  if read == extent then std.fs.Ok else std.fs.Damaged
}

fn restore limit int -> std.fs.Status = {
  use std.fs
  for i in 0..limit {
    let k = key (i + 1)
    var wire = arr RECORD_MAX byte
    let n = recordread k 0 wire[0..0]
    if n == -66 then return fs.Ok
    if n < 0 then return status (blobs.failure n)
    if n < 24 then return fs.Damaged
    let probe = readexact k 0 wire[0..8] n
    if probe != fs.Ok then return probe
    let op = if blobs.same wire[0..8] "GRDNDEL1" then fs.DELETE else if blobs.same wire[0..8] "GRDNCPR1" then fs.COPY else if blobs.same wire[0..8] "GRDNMOV1" then fs.MOVE else 0
    if op != 0 || blobs.same wire[0..8] "GRDNEPC1" then {
      if project then return fs.Denied
      let result = epoch_archive.replay k n op
      if result != fs.Ok then return result
      continue
    }
    if epoch_archive.active () then return fs.Damaged
    if compact.valid wire[0..8] n then {
      let result = group_wire.replay k n wire[0..8]
      if result != fs.Ok then return result
      continue
    }
    if project then return fs.Damaged
    if blobs.same wire[0..8] "GRDNFIL6" then {
      let copied = copy_wire.replay k n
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
    if tree.visible tree.nodes[parent].child history.len == 0 then if let _ = (tree.infoat parent history.len).alias then return fs.Damaged
    if first == 0 then {
      if count != 1 || existing < 0 || tree.nodes[existing].id != info.file then return fs.Damaged
      let prev = tree.infoat existing history.len
      if tree.visible tree.nodes[existing].child history.len == 0 then if let _ = prev.alias then return fs.Damaged
      saved.info.alias = prev.alias
      saved.info.kind = prev.kind
    } else {
      if !newids first info.file count || existing >= 0 then return fs.Damaged
    }
    var command = publication.closecmd 0 parent path first BODY saved
    if publication.local command saved false false != fs.Ok then return fs.Damaged
  }
  fs.Ok
}
