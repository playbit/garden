-- Read only the prefix through programs[0] of the source slot Bedrock
-- checked and selected. The headless root takes an endpoint int.
fn main = {
  use sys.bootstrap
  let _, events = endpoint std.instance.Boot
  for _ in 0..16 {
    var grant = try recv events
    if grant.kind != 11 then continue
    assert grant.flags & 1 != 0 && grant.index < 3 && grant.code == 0
    var slots = if let h = grant.space then h else panic "missing boot Space"
    let program = try bootstrap.root slots grant.index
    let begin = monotime ()
    let image = try bootstrap.read program (expected.boot ())
    let elapsed = monotime () - begin
    print "checked slot " (int grant.index) " image " image.size " bytes in " (int elapsed) " ns\n"
    return
  }
  panic "missing selected slot"
}
