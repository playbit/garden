-- run: device: inspected cell and input rights
-- A first cell gets a separate reader and writer for the same Input.
type Assets = rec memory opt cap Memory

fn worker gate rchan bool, code int = {
  assert try recv gate
  exit code
}

-- Both workers are live before either can finish. Leave this
-- reader alone through their releases and the next pair of starts.
fn main events rchan std.instance.Boot = {
  use std.instance
  var packet = arr 240 byte
  store packet 0 (u32 sys.Move)
  let identity = instance.identity ()
  assert load u64 identity 0 != 0 || load u64 identity 8 != 0
  var reads = false
  var writes = false
  for _ in 0..16 {
    var grant = try recv events
    if grant.kind == u32 sys.BootInput then {
      let h = grant.input
      var input = try h
      assert std.input.write input "partial" == -1
      if grant.flags == 1 then {
        assert std.input.write input packet == 1
        writes = true
      } else {
        assert std.input.write input packet == -6
        reads = true
      }
    }
    if grant.kind == u32 sys.BootSystem then {
      let system = grant.instance
      var authority = try system
      var page = arr 256 byte
      assert instance.inspect authority instance.CELLS 0 0 page == 1
      let index = load u32 page 0
      assert instance.inspect authority instance.CELLS (u64 index) 0 page == 1
      assert load u32 page 0 == index && load u64 page 32 != 0
      assert instance.inspect authority instance.CELLS 0 3 page == -1
      assert instance.stop authority (int index) 0 == -1
      assert instance.stop authority (-1) 1 == -1
      let invalid, absent, other = instance.spaces authority ""
      assert invalid == -1
      if absent then panic "heap on refusal"
      if other then panic "data on refusal"
      let opened, heap, data = instance.spaces authority "device"
      assert opened == 0
      if let _ = std.replica.restrict (try heap) then { } else panic "heap not restricted"
      var space = try data
      assert std.space.write space 0 "short" == -1
      assert std.space.read space (-1) page == -1
      assert std.space.read space 0 page > 0 && load u32 page 0 == 0
      var memory = try memcreate 4096
      var hash = arr 32 byte
      var assets = Assets { }
      let size, cached = std.binary_cache.read hash
      assert size < 0
      if cached then panic "unexpected cache hit"
      assert std.binary_cache.assets memory 4096 assets.memory 0 == -1
      let changes = instance.changes ()
      assert instance.inspect authority instance.CELLS 0 instance.ARM_CELLS page == 1
      for i in 0..4 {
        let release, gate = channel bool 2
        let first = try spawn cell worker (clone gate) i
        let second = try spawn cell worker gate (i + 1)
        try send release true
        try send release true
        assert try await first == i
        assert try await second == i + 1
      }
      assert try recv changes
      select {
        recv changes _ => panic "more than one wake for one scan"
        default => { }
      }
      assert reads && writes
      print "device: inspected cell and input rights\n"
      return
    }
  }
  panic "missing instance"
}
