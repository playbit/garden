-- Only the structure has to match sys.bootstrap.Startup.
type Startup = rec ready wchan int

fn main = {
  bedrock platform.BEDROCK
  let _, inbox = endpoint Startup
  let boot = try recv inbox
  let source = encode (binary platform.SOURCE)
  assert source.len == 32 && std.text.inter.FONT.len == 78776
  let report, result = channel int
  let child = try spawn prog child.main report
  assert try recv result == 7
  assert try await child == 0
  print "offline: child 7\n"
  try send boot.ready 1
}
