-- A development pair pins one frozen request and the exact expected
-- executable. Rebuild even on the recovery boot, with no host service.
fn main events rchan std.instance.Boot = {
  for _ in 0..3 { let _ = try recv events }
  var assets = try recv events
  assert assets.kind == 23
  let gift = assets.memory
  let bytes = try gift
  let data = map slice byte bytes
  assert load u64 data 8 == 1 && assets.code > 88
  let input = owner.image data[88..assets.code]
  var system = try recv events
  assert system.kind == u32 sys.BootSystem
  let grant = system.instance
  var authority = try grant
  let words = try recv events
  assert words.kind == u32 sys.BootWords && words.code == 1
  var binary = try recv events
  assert binary.kind == u32 sys.BootBinary
  let seed = binary.memory
  var compiler = owner.Image { try seed, binary.code }
  var root = owner.compile authority compiler input "system"
  {
    let built = map slice byte root.binary
    let hash = sha256 built[0..root.size]
    assert sys.compiler.lex.same hash[0..32] data[56..88]
  }
  let reply, ready = channel int 1
  let child = owner.start authority root "#system" reply
  let visit = try recv ready
  assert visit > 0 && try await child == 0
  print "pair ready " visit "\n"
}
