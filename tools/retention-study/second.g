-- A second root with a required public asset. It shares tone with Music
-- Box and first starts it when its caller grants another message.
type Start = rec ready wchan int

const FONT str = blob "AvmUQ4BE3LAWMBDcMzjSmEqddYZ4FzDPZM5tJh5DX7mm"

fn main start Start = {
  bedrock platform.BEDROCK
  assert FONT.len == 78776
  try send start.ready 1
  try send start.ready 2
  let reply, result = channel int
  let voice = try spawn prog tone.main reply
  assert try recv result == 440
  assert try await voice == 0
  print "second: tone 440, font " FONT.len "\n"
}
