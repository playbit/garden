-- expect: ok
-- run: slicelimit: malformed forms, counts and elements rejected
-- run: main:24 message larger than SYS_MSG_MAX
-- run: (a fault record)
-- An oversized Channel offer returns false. Encoding still fails.
type Bits = rec flags slice bool
type Text = rec name str
fn reject bytes str = {
  if let _ = decode Bits bytes then panic "accepted malformed flags"
}
fn main = {
  var flags = arr 16 bool
  let value = Bits { flags = flags }
  var wire = encode value
  assert wire.len == 32
  wire[15] = 128
  reject wire
  wire[15] = 64
  wire[8] = 255
  reject wire
  wire[8] = 16
  wire[16] = 2
  reject wire
  let tiny = Bits { flags = flags[0..1] }
  var short = encode tiny
  short[0] = 2
  reject short
  print "slicelimit: malformed forms, counts and elements rejected\n"
  var data = arr 3985 byte
  let tx, rx = channel Text 1
  assert !send tx Text { name = data }
  try send tx Text { name = data[0..3984] }
  let got = try recv rx
  assert got.name.len == 3984
  let _ = encode Text { name = data }
  panic "encoded 4001 bytes"
}
