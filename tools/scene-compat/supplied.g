-- Exercise the kit on endpoints supplied to a home.
fn main startup rchan std.gateway.Boot = {
  use std.ui std.scene
  let h = try std.gateway.open startup
  if let opened = ui.requiring (clone h.out) (clone h.inbox) scene.COLLECTIONS then {
    var w = opened
    ui.frame (ref w) { ui.box { w = 40, h = 40, color = 0x3C00000000003C00 } { } }
    loop {
      let m = try recv w.inbox
      let k = try scene.kind m
      assert k != scene.MsgRefused
      if k == scene.MsgFrame then {
        print "supplied: frame\n"
        return
      }
    }
  }
  print "supplied: incompatible display before frame\n"
}
