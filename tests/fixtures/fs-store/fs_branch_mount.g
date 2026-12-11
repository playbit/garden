-- Reopen the ten-event common base while the first branch remains on disk.
-- Reserve its six occupied slots. The real public service can now author
-- another branch into fresh slots without acquiring the first one's context.
-- A second copy of the disk admits the same complete groups in
-- the opposite branch order, using the production archive reader.
fn main = {
  use sys.fs
  let _, boot = endpoint fs.Mount
  var m = try recv boot
  if let archive = m.archive then { assert recordmount archive == 0 } else panic "missing archive"
  fs.initialize m
  assert fs.archive.restore 10 == std.fs.Ok && fs.history.len == 10
  var probe = arr 8 byte
  if recordread (fs.key 17) 0 probe == -66 then {
    for i in 11..17 {
      assert recordread (fs.key i) 0 probe >= fs.group_wire.HEADER
      push fs.history fs.Saved { }
    }
  } else {
    for pass in 0..2 {
      let first = if pass == 0 then 17 else 11
      let end = if pass == 0 then 22 else 17
      for i in first..end {
        let key = fs.key i
        let size = recordread key 0 probe
        assert size >= fs.group_wire.HEADER && fs.group_wire.replay key size == std.fs.Ok
      }
    }
  }
  assert fs.projection.check ()
  fs.sessions m std.fs.Ok
}
