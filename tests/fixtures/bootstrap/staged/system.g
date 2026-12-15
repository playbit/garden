-- Ask for a C content leaf without starting it or granting it any data.
fn main = {
  bedrock platform.BEDROCK
  let _, boot = endpoint int
  assert try recv boot == 42
  let source = encode (binary platform.SOURCE)
  assert source.len == 32
  assert std.text.inter.FONT.len == 78776
  let report, result = channel int
  let _ = try spawn prog child.main report
  assert try recv result == 7
  print "asset and child 7 passed\n"
}
