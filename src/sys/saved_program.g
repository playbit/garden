-- A saved program describes one Source pin. Installing and retaining it
-- are separate operations. The file holds a version byte and a source hash.
const KIND str = "garden.program"

const VERSION byte = 1

type Hash = arr 32 byte
type Record = rec version byte, hash Hash

fn save s ref std.fs.Session, path str, hash Hash, request std.fs.RequestId -> std.fs.Status, std.fs.FileRef = {
  use std.fs
  if request.client == 0 || request.number == 0 then return fs.Invalid, fs.FileRef { }
  let file = fs.open s path (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  if file.status != fs.Ok then return file.status, fs.FileRef { }
  var kind = buffer 255 byte
  for b in KIND { push kind b }
  let meta = fs.setinfo s file.file fs.Kind { kind }
  var status = meta.status
  if status == fs.Ok then {
    let body = encode Record { VERSION, hash }
    let written, count = fs.write s file.file 0 body
    status = if written == fs.Ok && count != body.len then fs.Damaged else written
  }
  if status != fs.Ok then {
    let _ = fs.close s file.file fs.DISCARD ({ })
    return status, fs.FileRef { }
  }
  let saved = fs.close s file.file fs.SYNC request
  saved.status, fs.FileRef { saved.info.filesystem, saved.info.file }
}

-- LOOKUP follows aliases. Check the selected target before reading even
-- when another mount or another entry happens to have a valid program.
-- Request one extra byte so a valid prefix cannot hide a longer body.
fn pinned s ref std.fs.Session, file std.fs.Result, key std.fs.FileRef -> std.fs.Status, Hash = {
  use std.fs std.ap
  let empty = arr 32 byte
  if !ap.equal file.info.filesystem key.filesystem then return fs.CrossFilesystem, empty
  if file.info.file != key.file then return fs.Conflict, empty
  if !ap.equal file.info.kind KIND then return fs.Invalid, empty
  var bytes = arr 34 byte
  let status, n = fs.read s file.file 0 bytes
  if status != fs.Ok then return status, empty
  if let body = decode Record bytes[0..n] then {
    if body.version == VERSION then return fs.Ok, body.hash
  }
  fs.Invalid, empty
}

fn read s ref std.fs.Session, key std.fs.FileRef -> std.fs.Status, Hash = {
  use std.fs
  let file = fs.lookup s key.file
  if file.status != fs.Ok then return file.status, arr 32 byte
  let status, hash = pinned s file key
  let closed = fs.close s file.file 0 { }
  if status != fs.Ok then return status, arr 32 byte
  closed.status, hash
}

-- Only an explicit Run submits a hash. The starter chooses the label and
-- grants. Its reply is a cell index or the checked start's negative error.
type Start = rec hash Hash, reply wchan int

fn run s ref std.fs.Session, key std.fs.FileRef, starter wchan Start -> std.fs.Status, opt int = {
  let status, hash = read s key
  if status != std.fs.Ok then return status, None
  let reply, answer = channel int
  if send starter Start { hash, reply } then if let result = recv answer then return std.fs.Ok, Some result
  std.fs.Offline, None
}
