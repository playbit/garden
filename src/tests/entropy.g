-- run: entropy: bounded reads without a device grant passed

-- Run in a cell with no device grants.
fn main = {
  var bytes = arr 257 byte
  bytes[0] = 123
  assert !randombytes bytes
  assert !randombytes bytes[0..0]
  assert bytes[0] == 123
  assert randombytes bytes[0..256]
  var other = arr 32 byte
  assert randombytes other
  var distinct = false
  for i in 0..32 { distinct = distinct || bytes[i] != other[i] }
  assert distinct && bytes[256] == 0
  assert randombytes bytes[256..257]
  print "entropy: bounded reads without a device grant passed\n"
}
