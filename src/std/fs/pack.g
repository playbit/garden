-- Many new files in one save. A pack holds a folder with what is under it, or
-- one file. The filesystem checks the whole pack before any of it shows, so a
-- reader finds all of it or nothing (docs/file_system.md, Copy). Its files are
-- all dated when it was begun.
type Pack = rec
  count int,
  time int,
  bodies buffer BODIES Digest,
  bytes buffer byte

-- The different bodies that one pack can have.
const BODIES int = 4096

-- What one save can bring, names and rows included.
const LIMIT int = 16777216

const HEADER int = 64
const ROW int = 140

fn begin p ref Pack = {
  trim p.bytes
  trim p.bodies
  p.count = 0
  p.time = walltime ()
  for _ in 0..HEADER { push p.bytes 0 }
}

-- Whether one more entry fits, with a byte for the first one's missing name.
fn fits p ref Pack, name str, size int -> bool = p.bodies.len < BODIES && p.bytes.len + ROW + name.len + 1 + size <= LIMIT

-- Add a folder to one that an earlier call returned, or a file with its bytes.
-- The first entry is in none, and send gives its name.
fn folder p ref Pack, parent int, name str -> int = {
  var row = arr ROW byte
  add p parent name row
}

-- A body that the pack has already is not written again.
fn file p ref Pack, parent int, name str, body str -> int = {
  var row = arr ROW byte
  let info = blobinfo body.len p.time p.time (sha256 body)
  let id = sha256 info
  store row 40 id
  store row 72 info
  var known = false
  for b in p.bodies { if load u64 b 0 == load u64 id 0 && equal b id then known = true }
  let entry = add p parent name row
  if !known then {
    push p.bodies id
    for b in body { push p.bytes b }
  }
  entry
}

fn add p ref Pack, parent int, name str, fields ref arr ROW byte -> int = {
  let label = if p.count == 0 then "-" else name
  store fields 0 parent
  store fields 8 (p.count + 1)
  store fields 136 (u16 label.len)
  for b in fields { push p.bytes b }
  for b in label { push p.bytes b }
  p.count = p.count + 1
  p.count - 1
}

fn equal a str, b str -> bool = {
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

-- Save the pack at a new path under a folder that lookup or open returned.
-- Occupied means that the path has something already.
fn send s ref Session, p ref Pack, parent Result, path str, request RequestId -> Result = {
  if parent.status != Ok || p.count == 0 || path.len < 1 || path.len > PART then return Result { status = Invalid }
  let ready = result (call s { op = COPY_PREPARE, destination = parent.file, filesystem = parent.info.filesystem, mode = EXCLUSIVE, request = request, path = path })
  if ready.status != Ok || ready.info.file != 0 then return ready
  if let memory = memcreate ((p.bytes.len + 4095) / 4096 * 4096) then if let bytes = map memory then {
    blit bytes[0..p.bytes.len] p.bytes
    store bytes 0 (load u64 "GRDNCPY1" 0)
    store bytes 8 parent.info.filesystem
    store bytes 24 p.count
    store bytes 32 ready.file
    store bytes 56 EXCLUSIVE
    return result (call s { op = COPY_IMPORT, file = ready.file, mode = COPY_PLAIN, request = request, memory = Some (clone memory), count = p.bytes.len })
  }
  close s ready.file DISCARD ({ })
  Result { status = Full }
}
