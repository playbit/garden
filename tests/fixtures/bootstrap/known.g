-- A known program, independent of the boot messages. The fixture supplies
-- its identities at build time from a separately compiled wchan int entry.
fn main = {
  use sys.bootstrap
  let target = bootstrap.Program { expected.code (), expected.digest () }
  let boot = expected.boot ()
  let missing, absent = std.binary_cache.read (arr 32 byte)
  assert missing == -66
  if absent then panic "missing image"
  let corrupt, mismatch = std.binary_cache.read (sha256 "mismatch")
  assert corrupt == -71
  if mismatch then panic "wrong digest"
  let short = bootstrap.Program { target.code, sha256 "short" }
  let length, payload = std.binary_cache.read short.digest
  assert length == 5
  if payload then {} else panic "missing short fixture"
  if let _ = bootstrap.read short (Some boot) then panic "truncated image"
  let image = try bootstrap.read target (Some boot)
  assert image.size == expected.SIZE
  if let _ = map byte image.memory then panic "writable image"
  let bytes = map slice byte image.memory
  let digest = sha256 bytes[0..image.size]
  for i in 0..32 { assert digest[i] == target.digest[i] }
  if let _ = bootstrap.read target (Some (arr 32 byte)) then panic "wrong startup type"
  if let _ = bootstrap.read (bootstrap.Program { arr 32 byte, target.digest }) (Some boot) then panic "wrong code"
  print "checked known image " image.size "\n"
}
