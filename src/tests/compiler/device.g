-- run: device: inspected cell and input rights
-- A first cell gets a separate reader and writer for the same Input.
type Assets = rec memory opt cap Memory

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
      assert instance.inspect authority instance.CELLS 0 1 page == -1
      assert instance.stop authority (int index) 0 == -1
      assert instance.stop authority (-1) 1 == -1
      let invalid, absent, other = instance.spaces authority ""
      assert invalid == -1
      if absent then panic "heap on refusal"
      if other then panic "data on refusal"
      let opened, heap, data = instance.spaces authority "device"
      assert opened == 0
      let _ = try heap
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
      assert instance.publish authority memory 4096 hash hash hash assets.memory < 0
      assert reads && writes
      print "device: inspected cell and input rights\n"
      return
    }
  }
  panic "missing instance"
}
