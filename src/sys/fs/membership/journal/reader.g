-- Local admission of a reader. A single immutable record commits both the
-- signed successor and the founder's addressed encrypted roster. A crash
-- can interrupt their materialization, which reuses the same bytes at boot.
const HEADER int = 80

const LIMIT int = HEADER + POLICY_MAX + 16 + 2 * 48 + WRAP + CIPHER_MAX

fn key -> std.fs.Digest = {
  var input = buffer byte
  append input "garden.fs.founding.reader.v1"
  append input current.fs
  sha256 input
}

fn materialize bytes str -> std.fs.Status = {
  use std.fs
  if current.count < 1 || bytes.len < HEADER + SIGNED + 112 + WRAP + box.HEADER + 17 || bytes.len > LIMIT || !blobs.same bytes[0..8] "GRDNRDR1" then return fs.Damaged
  let n = int (load u32 bytes 8)
  let cache = int (load u32 bytes 12)
  if n < SIGNED || n > POLICY_MAX || cache < 112 + WRAP + box.HEADER + 17 || cache > 112 + WRAP + CIPHER_MAX || bytes.len != HEADER + n + cache then return fs.Damaged
  let device = try decode fs.Digest bytes[16..48]
  let head = try decode fs.Digest bytes[48..80]
  let signed = bytes[HEADER..HEADER + SIGNED]
  let close = bytes[HEADER + SIGNED..HEADER + n]
  let local = bytes[HEADER + n..bytes.len]
  if !blobs.same head (sha256 signed[0..RECORD]) || load u64 signed 24 != 2 || !blobs.same signed[32..64] current.history[0].head then return fs.Damaged
  if !blobs.same local[0..8] "GRDNRST1" || load u32 local 8 != 2 || int (load u32 local 12) != cache - 112 - WRAP then return fs.Damaged
  var next = Policy { }
  var event = buffer byte
  let verified = policy current signed close next event
  if verified != fs.Ok then return verified
  let address = rosterkey current.fs head device
  var probe = arr 1 byte
  let size = recordread address 0 probe[0..0]
  if size == -66 then {
    let saved = write address local true
    if saved != fs.Ok then return saved
  } else {
    if size < 0 then return status (blobs.failure size)
    if size != local.len then return fs.Damaged
    var retained = buffer byte
    for _ in 0..size { push retained 0 }
    let read = archive.readexact address 0 retained size
    if read != fs.Ok then return read
    if !blobs.same local retained then return fs.Damaged
  }
  putpolicy signed close false
}

fn restore -> std.fs.Status = {
  var probe = arr 1 byte
  let address = key ()
  let size = recordread address 0 probe[0..0]
  if size == -66 then return std.fs.Missing
  if size < 0 then return status (blobs.failure size)
  if size < HEADER || size > LIMIT then return std.fs.Damaged
  var bytes = buffer byte
  for _ in 0..size { push bytes 0 }
  let read = archive.readexact address 0 bytes size
  if read != std.fs.Ok then return read
  materialize bytes
}
