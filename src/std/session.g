-- Like garden.program, the first 33 bytes name an exact Source function.
-- Only the opening program interprets the rest of a garden.session file.
const KIND str = "garden.session"

const VERSION byte = 1
const SIZE int = 33

type Prefix = rec version byte, hash arr 32 byte
type Record = rec target fs.FileRef, revision fs.Token, entry arr 32 byte

fn request -> fs.RequestId = {
  var bytes = arr 16 byte
  if !randombytes bytes then return fs.RequestId { }
  fs.RequestId { load u64 bytes 0 | 1, load u64 bytes 8 | 1 }
}

-- Keep id in the launcher so it can recover a lost creation receipt.
fn create s ref fs.Session, path str, entry arr 32 byte, id fs.RequestId -> fs.Status, Record = snapshot s path entry id None

-- Publish the entry and the opaque body together. The caller keeps the
-- pinned source handle open for the duration of this operation.
fn snapshot s ref fs.Session, path str, entry arr 32 byte, id fs.RequestId, original opt fs.Result -> fs.Status, Record = {
  if ap.equal entry (arr 32 byte) then return fs.Invalid, Record { }
  if id.client == 0 || id.number == 0 then return fs.Invalid, Record { }
  let w = fs.open s path (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  publish s w entry id original
}

-- A replacement retains the file identity and its kind. The source
-- handle pins one version of the body through the entire write.
fn publish s ref fs.Session, w fs.Result, entry arr 32 byte, id fs.RequestId, original opt fs.Result -> fs.Status, Record = {
  if w.status != fs.Ok then return w.status, Record { }
  var kind = buffer 255 byte
  for b in KIND { push kind b }
  var status = (fs.setinfo s w.file fs.Kind { kind }).status
  if status == fs.Ok then {
    let wrote, n = fs.write s w.file 0 (encode Prefix { VERSION, entry })
    status = if wrote == fs.Ok && n != SIZE then fs.Damaged else wrote
  }
  if status == fs.Ok then if let file = original then status = body s file w.file
  if status != fs.Ok then {
    let _ = fs.close s w.file fs.DISCARD ({ })
    return status, Record { }
  }
  let saved = fs.close s w.file fs.SYNC id
  if saved.status != fs.Ok then return saved.status, Record { }
  fs.Ok, Record { fs.FileRef { saved.info.filesystem, saved.info.file }, saved.info.revision, entry }
}

fn body s ref fs.Session, file fs.Result, dest fs.Token -> fs.Status = {
  if file.status != fs.Ok || !ap.equal file.info.kind KIND then return fs.Invalid
  let end = load int file.info.descriptor 8
  if end < SIZE then return fs.Damaged
  var offset = SIZE
  var bytes = arr fs.CHUNK byte
  while offset < end {
    let status, n = fs.read s file.file offset bytes
    if status != fs.Ok then return status
    if n <= 0 || n > end - offset then return fs.Damaged
    let wrote, count = fs.write s dest offset bytes[0..n]
    if wrote != fs.Ok then return wrote
    if count != n then return fs.Damaged
    offset = offset + n
  }
  fs.Ok
}

-- Read from the same pinned handle that supplied the resolved identity.
fn inspect s ref fs.Session, r fs.Result -> fs.Status, Record = {
  if !ap.equal r.info.kind KIND then return fs.Invalid, Record { }
  var bytes = arr SIZE byte
  let status, n = fs.read s r.file 0 bytes
  if status != fs.Ok then return status, Record { }
  if let prefix = decode Prefix bytes[0..n] then {
    if prefix.version == VERSION && !ap.equal prefix.hash (arr 32 byte) then {
      return fs.Ok, Record { fs.FileRef { r.info.filesystem, r.info.file }, r.info.revision, prefix.hash }
    }
  }
  fs.Invalid, Record { }
}

fn open s ref fs.Session, path str -> fs.Status, Record = {
  let r = fs.open s path fs.READ (fs.any ())
  if r.status != fs.Ok then return r.status, Record { }
  let status, record = inspect s r
  let closed = fs.close s r.file 0 { }
  if status != fs.Ok then return status, Record { }
  closed.status, record
}
