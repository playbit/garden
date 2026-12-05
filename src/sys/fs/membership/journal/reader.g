-- Local owner membership change. A single immutable record commits both the
-- signed successor and the founder's addressed encrypted roster. A crash
-- can interrupt their materialization, which reuses the same bytes at boot.
const HEADER int = 80

const LIMIT int = HEADER + POLICY_MAX + 16 + DEVICES * 48 + WRAP + CIPHER_MAX

fn key number int -> std.fs.Digest = {
  var input = buffer byte
  append input "garden.fs.founding.reader.v1"
  append input current.fs
  if number > 2 then append input current.history[number - 2].head
  sha256 input
}

fn materialize number int, bytes str -> std.fs.Status = {
  use std.fs
  if number < 2 || number > current.count + 1 || bytes.len < HEADER + SIGNED + 64 + WRAP + box.HEADER + 17 || bytes.len > LIMIT || !blobs.same bytes[0..8] "GRDNRDR1" then return fs.Damaged
  let n = int (load u32 bytes 8)
  let cache = int (load u32 bytes 12)
  if n < SIGNED || n > POLICY_MAX || cache < 64 + WRAP + box.HEADER + 17 || cache > 16 + DEVICES * 48 + WRAP + CIPHER_MAX || bytes.len != HEADER + n + cache then return fs.Damaged
  let device = try decode fs.Digest bytes[16..48]
  let head = try decode fs.Digest bytes[48..80]
  let signed = bytes[HEADER..HEADER + SIGNED]
  let close = bytes[HEADER + SIGNED..HEADER + n]
  let local = bytes[HEADER + n..bytes.len]
  if !blobs.same head (sha256 signed[0..RECORD]) || load u64 signed 24 != u64 number || !blobs.same signed[32..64] current.history[number - 2].head then return fs.Damaged
  let accounts = int (load u32 local 8)
  let cipher = int (load u32 local 12)
  if !blobs.same local[0..8] "GRDNRST1" || accounts < 1 || accounts > DEVICES || cipher < box.HEADER + 17 || cipher > CIPHER_MAX || cache != 16 + 48 * accounts + WRAP + cipher then return fs.Damaged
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

fn restore number int -> std.fs.Status = {
  var probe = arr 1 byte
  let address = key number
  let size = recordread address 0 probe[0..0]
  if size == -66 then return std.fs.Missing
  if size < 0 then return status (blobs.failure size)
  if size < HEADER || size > LIMIT then return std.fs.Damaged
  var bytes = buffer byte
  for _ in 0..size { push bytes 0 }
  let read = archive.readexact address 0 bytes size
  if read != std.fs.Ok then return read
  materialize number bytes
}
