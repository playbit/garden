-- run: bytes 170 -1234 3.5 186 173
type Header = rec mark byte, n i16, x f32

fn grow xs ref buffer byte -> i16 = {
  push xs 3
  push xs 4
  -1234
}

fn main = {
  var bytes = arr 257 byte
  let h = Header { 170, -1234, 3.5 }
  store bytes 1 h
  assert load byte bytes 1 == 170 && load i16 bytes 3 == -1234
  assert load f32 bytes 5 == 3.5
  std.blit bytes[2..10] bytes[1..9]
  var xs = buffer byte
  push xs 1
  push xs 2
  store xs[0..4] 2 (grow xs)
  assert load i16 xs 2 == -1234
  let digest = sha256 "abc"
  assert digest[0] == 186 && digest[31] == 173
  let product = std.crypto.ghashmul 9223372036854775808 0 3 4
  assert product[0] == 3 && product[1] == 4
  let block = std.crypto.aes bytes[16..192] bytes[224..240]
  print "bytes " (load byte bytes 2) " " (load i16 bytes 4) " " (load f32 bytes 6) " " digest[0] " " digest[31] "\n"
  assert block[0] == 54 && block[15] == 54
  entropy bytes
  exit 0
}

fn entropy bytes view byte = {
  assert !randombytes bytes[0..0] && !randombytes bytes
  assert randombytes bytes[0..16]
  erasebytes bytes[0..16]
  assert load u64 bytes 0 == 0 && load u64 bytes 8 == 0
  assert walltime () > 0
}

fn bad_blit = {
  var dst = arr 16 byte
  std.blit dst "short"
}

fn bad_aes = { let _ = std.crypto.aes "short" "short" }
