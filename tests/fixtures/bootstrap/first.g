-- Inspection belongs only to this test. The first cell is slot 11.
type Sample = rec caps int, held u64, object u32, bytes u64, holds u32

fn sample authority ref cap Instance -> Sample = {
  use std.instance
  var page = arr 4096 byte
  assert instance.inspect authority instance.CELLS 11 0 page[0..256] == 1
  var result = Sample { }
  result.held = load u64 page 240
  let n = instance.inspect authority instance.CAPS 11 0 page
  assert n >= 0 && n < page.len / 48
  result.caps = n
  for i in 0..n {
    let p = i * 48
    -- Only the root image has Memory READ and DUPLICATE.
    if load u32 page (p + 4) == 1 && load u32 page (p + 8) == 17 then {
      assert result.bytes == 0
      result.object = load u32 page (p + 12)
      result.bytes = load u64 page (p + 16)
      result.holds = load u32 page (p + 40)
    }
  }
  result
}

fn refuse authority ref cap Instance, root ref sys.bootstrap.Root = {
  let sendEnd, reader = channel int 1
  let index, owner = sys.bootstrap.start authority root 1 reader
  assert index == -1
  if owner then panic "refusal returned a Cell"
  assert !send sendEnd 1
}

fn run authority ref cap Instance, slots ref cap Space, index u32, catalog sys.bootstrap.Catalog = {
  use sys.bootstrap
  var closure = try bootstrap.selected slots index
  -- A valid asset-free image and one missing C leaf. A reader that
  -- skips content dependencies would accept this closure.
  var bad = bootstrap.Closure { count = 2 }
  bad.programs[0] = bootstrap.Program { expected.code (), expected.digest () }
  let missing = sha256 "absent content"
  bad.programs[1] = bootstrap.Program { missing, missing }
  if let _ = bootstrap.install authority bad (expected.boot ()) (bootstrap.Catalog { }) then panic "missing content"

  let before = sample authority
  var root = try bootstrap.install authority closure (expected.boot ()) catalog
  let installed = sample authority
  assert installed.holds == 2
  var empty = bootstrap.Catalog { }
  assert std.binary_cache.assets root.image.memory root.image.size empty.memory 0 < 0
  assert std.binary_cache.assets root.image.memory root.image.size root.assets 1 < 0
  print "installed " closure.count " entries, root " root.image.size " bytes, retained charge " (int installed.held - int before.held) "\n"
  for _ in 0..8 { refuse authority root }
  let after = sample authority
  assert after.caps == installed.caps && after.held == installed.held
  assert after.object == installed.object && after.holds == 2
  let tx, rx = channel int 1
  let slot, owner = bootstrap.start authority root (64 * 1024 * 1024) rx
  assert slot >= 0
  let system = try owner
  -- The root waits for its first message. Both the catalog and the
  -- running cell should now hold the exact object we kept.
  let live = sample authority
  assert live.object == installed.object && live.holds == 3
  print "shared root object " (int live.object) " Memory " (int live.bytes) " holds 2 -> 3\n"
  drop root
  try send tx 42
  assert try await system == 0
  print "offline system exited\n"
}

fn main = {
  use sys.bootstrap
  let _, events = endpoint std.instance.Boot
  var catalog = bootstrap.Catalog { }
  var grants = std.instance.Boot { }
  for _ in 0..16 {
    var grant = try recv events
    if grant.kind == 23 then catalog = bootstrap.Catalog { grant.memory, grant.code }
    else if grant.kind == 7 then grants = grant
    else if grant.kind == 11 then {
      assert grant.flags & 1 != 0 && grant.index < 3 && grant.code == 0
      var slots = if let h = grant.space then h else panic "missing boot Space"
      var authority = if let h = grants.instance then h else panic "missing Instance"
      run authority slots grant.index (bootstrap.Catalog { catalog.memory, catalog.size })
      return
    }
  }
  panic "missing selected slot"
}
