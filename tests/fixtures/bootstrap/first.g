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

-- The root can reach its first receive only at the checkpoint. It
-- cannot pass the second until inspection finishes. A free slot still
-- reports its last incarnation and status (sys_inspect_cell).
fn checkpoint authority ref cap Instance, tx wchan int, slot int, generation int, status opt int -> int = {
  use std.instance
  try send tx 1
  var page = arr 4096 byte
  -- Only #system, one worker slot and the first cell have ever run.
  assert instance.inspect authority instance.CELLS 0 0 page == 3
  assert int (load u32 page 0) == slot && load u32 page 512 == 11
  assert int (load u64 page (256 + 32)) == generation
  let state = load u32 page (256 + 4)
  if let code = status then {
    assert state == 0 && load int page (256 + 8) == code
  } else assert state == 1 || state == 2
  try send tx 2
  int (load u64 page 240)
}

fn measure authority ref cap Instance, slot int, tx wchan int = {
  -- Up to SYS_CQ_ENTRIES sends can reach the new cell before its runtime
  -- switches to counted delivery. Cross that boundary before sampling.
  for i in 0..17 { try send tx i }
  -- The catalog child used incarnation 1. Hold the result of 2 throughout.
  let idle = checkpoint authority (clone tx) slot 2 (Some 237)
  let begin = monotime ()
  var peak = 0
  for i in 0..4 {
    -- One dropped Cell, one fault and 512 ordinary exits per batch.
    let generation = 3 + i * 514
    let live = checkpoint authority (clone tx) slot generation None
    if i == 0 then peak = live
    assert live == peak && live > idle
    assert checkpoint authority (clone tx) slot generation (Some std.cell.STOPPED) == idle
    assert checkpoint authority (clone tx) slot (generation + 513) (Some 255) == idle
    print "worker incarnation " (generation + 513) " share live " live " idle " idle "\n"
  }
  print "2048 workers plus stops and faults in " (int (monotime () - begin)) " ns\n"
}

fn run authority ref cap Instance, slots ref cap Space, index u32, catalog sys.bootstrap.Catalog, events rchan std.instance.Boot = {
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
  -- The catalog is complete. No program requests or global exit reader.
  drop events
  assert (sample authority).caps == after.caps - 1
  let tx, rx = channel int
  let slot, owner = bootstrap.start authority root (64 * 1024 * 1024) rx
  assert slot >= 0
  let system = try owner
  -- The root waits for its first message. Both the catalog and the
  -- running cell should now hold the exact object we kept.
  let live = sample authority
  assert live.object == installed.object && live.holds == 3
  print "shared root object " (int live.object) " Memory " (int live.bytes) " holds 2 -> 3\n"
  drop root
  measure authority slot tx
  assert try await system == 0
  print "offline system exited\n"
}

fn main = {
  use sys.bootstrap
  let output, events = endpoint std.instance.Boot
  drop output
  var catalog = bootstrap.Catalog { }
  var grants = std.instance.Boot { }
  var selected = std.instance.Boot { }
  for _ in 0..16 {
    var grant = try recv events
    if grant.kind == 23 then catalog = bootstrap.Catalog { grant.memory, grant.code }
    else if grant.kind == 7 then grants = grant
    else if grant.kind == 11 then {
      selected = grant
      break
    }
  }
  if selected.kind != 11 then panic "missing selected slot"
  assert selected.flags & 1 != 0 && selected.index < 3 && selected.code == 0
  var slots = if let h = selected.space then h else panic "missing boot Space"
  var authority = if let h = grants.instance then h else panic "missing Instance"
  run authority slots selected.index catalog events
}
