-- A known program, independent of the boot messages. The fixture supplies
-- its identities at build time from a separately compiled wchan int entry.
fn main = {
  let target = expected.digest ()
  let missing, absent = std.binary_cache.read (arr 32 byte)
  assert missing == -66
  if absent then panic "missing image"
  let corrupt, mismatch = std.binary_cache.read (sha256 "mismatch")
  assert corrupt == -71
  if mismatch then panic "wrong digest"
  let length, payload = std.binary_cache.read (sha256 "short")
  assert length == 5
  if payload then {} else panic "missing short fixture"
  let size, result = std.binary_cache.read target
  let image = try result
  assert size == expected.SIZE
  if let _ = map byte image then panic "writable image"
  let bytes = map slice byte image
  let digest = sha256 bytes[0..size]
  for i in 0..32 { assert digest[i] == target[i] }
  print "checked known image " size "\n"
}
