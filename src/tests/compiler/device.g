-- run: device: inspected cell and input rights
-- A first cell gets a separate reader and writer for the same Input.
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
      assert reads && writes
      print "device: inspected cell and input rights\n"
      return
    }
  }
  panic "missing instance"
}
