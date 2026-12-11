-- Each page starts with its absolute byte offset in little-endian order.
-- The rest of the page counts modulo 251. The host hashes the same file
-- independently and checks the descriptors at publication and after reboot.
const EXTENT int = 16777216

const GIB int = 1073741824

fn sample offset int, salt int -> byte = {
  let i = offset % 4096
  if i < 8 then return byte (u64 (offset - i + salt) >> u64 (i * 8) & 255)
  byte ((i + salt) % 251)
}

fn stream s ref std.fs.Session, file std.fs.Token, length int, salt int -> std.fs.Status = {
  use std.fs
  let mem = try memcreate fs.WINDOW
  let data = try map mem
  for p in 0..fs.WINDOW { data[p] = byte ((p % 4096 + salt) % 251) }
  var offset = 0
  while offset < length {
    let n = if length - offset < fs.WINDOW then length - offset else fs.WINDOW
    for p in 0..(n + 4095) / 4096 { store data (p * 4096) (offset + p * 4096 + salt) }
    let status, count = fs.writememory s file offset (clone mem) n
    if status != fs.Ok then {
      print "fs: write refused at " offset " status " (u32 status) "\n"
      assert count == 0
      return status
    }
    assert count == n
    offset = offset + n
    if offset % GIB == 0 then print "fs: streamed " offset "\n"
  }
  fs.Ok
}

fn range s ref std.fs.Session, file std.fs.Token, size int, offset int, salt int = {
  var bytes = arr 37 byte
  let status, n = std.fs.read s file offset bytes
  assert status == std.fs.Ok && n == (if size - offset < bytes.len then size - offset else bytes.len)
  for i in 0..n { assert bytes[i] == sample (offset + i) salt }
  print "fs: checked range " offset " " n "\n"
}

-- The service maps a fresh bounded range each time. Hash its returned
-- bytes and the expected page sequence independently within the client.
fn readall s ref std.fs.Session, file std.fs.Token, size int, salt int = {
  use std.fs
  let mem = try memcreate fs.WINDOW
  let expected = try map mem
  for p in 0..fs.WINDOW { expected[p] = byte ((p % 4096 + salt) % 251) }
  var offset = 0
  while offset < size {
    let n = if size - offset < fs.WINDOW then size - offset else fs.WINDOW
    for p in 0..(n + 4095) / 4096 { store expected (p * 4096) (offset + p * 4096 + salt) }
    var reply = fs.maprange s file offset fs.WINDOW
    assert reply.status == fs.Ok && reply.count == n
    if let body = reply.memory then {
      var bytes = arr sys.fs.blobs.CHUNK byte
      var p = 0
      while p < n {
        let end = if n - p < bytes.len then n else p + bytes.len
        assert memread body p bytes[0..end - p]
        assert sys.fs.blobs.same (sha256 bytes[0..end - p]) (sha256 expected[p..end])
        p = end
      }
    } else panic "missing window"
    offset = offset + n
  }
  let eof = fs.maprange s file size fs.WINDOW
  assert eof.status == fs.Ok && eof.count == 0
  print "fs: compared " offset " returned bytes\n"
}

fn check s ref std.fs.Session, name str, length int, salt int, request u64, whole bool = {
  use std.fs
  let f = fs.open s name fs.READ (fs.any ())
  assert f.status == fs.Ok && load int f.info.descriptor 8 == length
  let receipt = fs.recover s (fs_client.id request)
  assert receipt.status == fs.Ok && fs.same receipt.info.revision f.info.revision
  assert sys.fs.blobs.same receipt.info.blob f.info.blob && sys.fs.blobs.same f.info.blob (sha256 f.info.descriptor)
  print "fs: blob " name " "
  blobs.hex f.info.blob
  print "\n"
  if whole then readall s f.file length salt
  range s f.file length (EXTENT - 5) salt
  if length > 7 * EXTENT then range s f.file length (7 * EXTENT - 7) salt
  if length > 4 * GIB + EXTENT then range s f.file length (4 * GIB + EXTENT - 3) salt
  range s f.file length (length - 11) salt
  range s f.file length length salt
  print "fs: digest " name " " length " "
  blobs.hex f.info.descriptor[32..64]
  print "\n"
  assert (fs.close s f.file 0 (fs_client.noid ())).status == fs.Ok
}

fn create s ref std.fs.Session, name str, length int, request u64 = {
  use std.fs
  let file = fs_client.opened s name (fs.WRITE + fs.EXCLUSIVE) (fs.any ())
  assert stream s file length 0 == fs.Ok
  let info = fs_client.closeok s file fs.SYNC request
  let again = fs.close s file fs.SYNC (fs_client.id request)
  assert again.status == fs.Ok && fs.same again.info.revision info.revision
  assert sys.fs.blobs.same again.info.blob info.blob
}

fn main = {
  use std.fs
  let tx, _ = endpoint fs.Attach
  var root = fs.Root { tx }
  var s = fs_client.connected root
  let initial = fs.recover s (fs_client.id 1)
  if initial.status == fs.Missing then {
    create s "three" (3 * GIB) 1
    create s "twenty" (20 * GIB) 2
  } else assert initial.status == fs.Ok
  check s "three" (3 * GIB) 0 1 (initial.status == fs.Ok)
  check s "twenty" (20 * GIB) 0 2 (initial.status == fs.Ok)
  print "fs: large files verified\n"
}
