-- GRDNFIL6 stores the destination births. Child rows refer to their earlier
-- parent by ordinal, so replay never looks up or contacts the source.
const HEADER int = 104

const ROW int = 140
const ROW_MAX int = ROW + 510

fn rowsize row ref copies.Row -> int = ROW + row.name.len + row.info.kind.len

fn writerow row ref copies.Row, bytes view byte = {
  store bytes 0 row.parent
  store bytes 8 row.info.file
  var target = std.fs.FileRef { }
  if let alias = row.info.alias then target = alias
  store bytes 16 target.filesystem
  store bytes 32 target.file
  store bytes 40 row.info.blob
  store bytes 72 row.info.descriptor
  store bytes 136 (u16 row.name.len)
  store bytes 138 (u16 row.info.kind.len)
  for i in 0..row.name.len { bytes[ROW + i] = row.name[i] }
  for i in 0..row.info.kind.len { bytes[ROW + row.name.len + i] = row.info.kind[i] }
}

fn readrow wire str, fsid arr 16 byte -> bool = {
  use std.fs resolver.names
  if wire.len < ROW then return false
  let n = int (load u16 wire 136)
  let t = int (load u16 wire 138)
  if n > 255 || t > 255 || wire.len != ROW + n + t then return false
  let parent = load int wire 0
  let file = load int wire 8
  if file < 1 || (if copies.rows.len == 0 then parent != -1 else parent < 0 || parent >= copies.rows.len) then return false
  let name = wire[ROW..ROW + n]
  let kind = wire[ROW + n..wire.len]
  if !names.component name || !names.utf8 kind then return false
  var row = copies.Row { parent = parent, info = fs.FileInfo { filesystem = fsid, file = file } }
  for c in name { push row.name c }
  for c in kind { push row.info.kind c }
  let target = try decode fs.FileRef wire[16..40]
  if target.file < 0 then return false
  if target.file == 0 then {
    if !blobs.same target.filesystem (arr 16 byte) then return false
  } else row.info.alias = Some target
  row.info.blob = try decode fs.Digest wire[40..72]
  row.info.descriptor = try decode fs.BlobInfo wire[72..136]
  if fs.hasblob row.info then {
    if !archive.validbody (ref row.info) then return false
  } else if !blobs.same row.info.blob (arr 32 byte) || !blobs.same row.info.descriptor (arr 64 byte) then return false
  for prev in copies.rows {
    if prev.info.file == file || prev.parent == parent && blobs.same prev.name name then return false
  }
  push copies.rows row
  true
}

fn install saved ref Saved, parent int, mode int -> std.fs.Status = {
  let top = ref copies.rows[0].info
  var header = arr HEADER byte
  store header 0 (load u64 "GRDNFIL6" 0)
  store header 8 saved.request
  store header 24 filesystem
  store header 40 top.revision
  store header 64 saved.grant
  store header 72 tree.nodes[parent].id
  store header 80 copies.rows.len
  store header 88 top.file
  store header 96 mode
  var size = HEADER
  for i in 0..copies.rows.len { size = size + rowsize (ref copies.rows[i]) }
  let stage = recordstage size
  if stage < 0 then return status (blobs.failure stage)
  var wrote = recordwrite 0 header
  var pos = HEADER
  for i in 0..copies.rows.len {
    if wrote < 0 then break
    let row = ref copies.rows[i]
    let n = rowsize row
    var bytes = arr ROW_MAX byte
    writerow row bytes
    wrote = recordwrite pos bytes[0..n]
    pos = pos + n
  }
  if wrote < 0 then {
    assert recordfinish "" == 0
    return status (blobs.failure wrote)
  }
  let commit = recordfinish (key (history.len + 1))
  if commit < 0 then return status (blobs.failure commit)
  std.fs.Ok
}

fn replay k std.fs.Digest, size int -> std.fs.Status = {
  use std.fs
  var header = arr HEADER byte
  if size < HEADER then return fs.Damaged
  let read = archive.readexact k 0 header size
  if read != fs.Ok then return read
  if !blobs.same header[24..40] filesystem then return fs.Damaged
  let request = try decode fs.RequestId header[8..24]
  let stamp = try decode fs.Token header[40..64]
  let grant = load int header 64
  let scope = tree.byid grant
  let parent = tree.byid (load int header 72)
  let count = load int header 80
  let first = load int header 88
  let mode = load int header 96
  if request.client == 0 || request.number == 0 || receipt grant request != 0 || stamp.serial != u64 (history.len + 1) then return fs.Damaged
  if count < 1 || count > tree.NODES - tree.nodes.len || first < 2 || count - 1 > 9223372036854775807 - first then return fs.Damaged
  if scope < 0 || parent < 0 || !copies.modevalid mode || u64 mode & u64 fs.COPY_SHALLOW != 0 && count != 1 then return fs.Damaged
  let last = first + (count - 1)
  for node in tree.nodes { if node.id >= first && node.id <= last then return fs.Damaged }
  trim copies.rows
  var pos = HEADER
  for i in 0..count {
    var wire = arr ROW_MAX byte
    if size - pos < ROW then return fs.Damaged
    let fixed = archive.readexact k pos wire[0..ROW] size
    if fixed != fs.Ok then return fixed
    let n = ROW + int (load u16 wire 136) + int (load u16 wire 138)
    if n > ROW_MAX || n > size - pos then return fs.Damaged
    let variable = archive.readexact k (pos + ROW) wire[ROW..n] size
    if variable != fs.Ok then return variable
    if !readrow wire[0..n] filesystem || copies.rows[i].info.file != first + i then return fs.Damaged
    copies.rows[i].info.revision = stamp
    pos = pos + n
  }
  if pos != size || !copies.room first count 9223372036854775807 then return fs.Damaged
  let occupied = tree.child parent copies.rows[0].name
  if copies.destcheck scope parent occupied mode != fs.Ok then return fs.Damaged
  var saved = Saved { grant = grant, op = fs.COPY, request = request }
  copies.apply parent occupied (ref saved)
  fs.Ok
}
