-- The experiment's two first cells share the installed cache's identity.
-- Only the operator can pin a reviewed header. No boot slot is written.
fn run events rchan std.instance.Boot, check bool = {
  use sys.bootstrap
  var grants = std.instance.Boot { }
  for _ in 0..16 {
    var grant = try recv events
    if grant.kind == 7 then grants = grant else if grant.kind == 11 then break
  }
  var authority = if let h = grants.instance then h else panic "no authority"
  drop events
  var key = arr 32 byte
  if check then key[0] = 1
  let size, found = std.binary_cache.read key
  var header = arr 1280 byte
  let memory = try found
  assert size == header.len && memread memory 0 header
  drop memory
  assert load u32 header 8 == 3 && load u32 header 12 == 1
  let count = int (load u32 header 136)
  assert count > 0 && count <= 16
  let pairs = try decode arr 16 bootstrap.Program header[256..1280]
  var closure = bootstrap.Closure { count = count, programs = pairs }
  let accepted = bootstrap.install authority closure (bootstrap.startup ()) (bootstrap.Catalog { })
  var root = if let image = accepted then image else panic "receiver: refused"
  print "receiver: admitted " count "\n"
  if check then return

  let ready, replies = channel int 1
  let opened, heap, data = std.instance.spaces authority "music-box"
  assert opened >= 0
  var grants2 = bootstrap.Grants { heap, data, Some bootstrap.Startup { ready } }
  let index, _, owner = std.instance.start authority "music-box" root.image.memory root.image.size root.assets (64 * 1024 * 1024) grants2.heap grants2.data grants2.argument
  assert index >= 0
  drop root
  let player = try owner
  assert try recv replies == 1
  assert try await player == 0
  print "receiver: completed\n"
}

fn check events rchan std.instance.Boot = run events true

fn main events rchan std.instance.Boot = run events false
