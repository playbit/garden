-- Show Source for an installed cell across old and current source graphs.

-- The AP header straddles two records after both ordinary Home buffers would fill.
-- An older reply can still be in flight when the head of the same ref changes.
fn main = {
  var ap = std.gateway.Cell { state = std.gateway.Runnable }
  let binary = "/garden/_build/apps/gardenap.g.bin"
  for i in 0..binary.len { ap.name[i] = binary[i] }
  sys.home.real.cell ap
  sys.home.real.cells 0
  assert sys.home.data.ncells == 1
  assert sys.home.data.cells[0].program.len == 0
  sys.home.data.live = true
  let tx, rx = channel std.scene.Msg 16
  var gateway = std.gateway.Gateway { out = tx, inbox = rx }
  sys.home.data.sourceagain "main"
  sys.home.real.pump (ref gateway)
  assert sys.home.real.nasks == 1 && sys.home.real.nsent == 1
  assert sys.home.real.asks[0].kind == sys.home.real.AskMains
  let prefix = "abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefgh"
  for i in 100..228 {
    sys.home.real.mainbytes "fn "
    sys.home.real.mainbytes (sys.home.look.num prefix i)
    sys.home.real.mainbytes ".main\n"
    for n in 0..10 {
      sys.home.real.mainbytes "  user.functionthathappenstoreferenceanotherprogram:1\n"
    }
  }
  sys.home.real.mainbytes "fn apps.gard"
  sys.home.real.mainbytes "enap.main\n"
  sys.home.real.finish 0
  assert sys.home.data.isprogram (sys.home.look.num prefix 227)
  assert sys.home.data.isprogram "apps.gardenap"
  assert sys.home.real.nasks == 1 && sys.home.real.asks[0].kind == sys.home.real.AskCells
  sys.home.real.pump (ref gateway)
  sys.home.real.cell ap
  sys.home.real.finish 0
  assert sys.home.data.same sys.home.data.cells[0].program "apps.gardenap.main"
  sys.home.data.sourceagain "main"
  sys.home.real.pump (ref gateway)
  sys.home.real.mainbytes "fn apps.gardenap.main\n"
  sys.home.data.sourceagain "main"
  sys.home.real.pump (ref gateway)
  assert sys.home.real.nasks == 2
  sys.home.real.finish 0
  assert !sys.home.data.isprogram "apps.gardenap"
  sys.home.real.mainbytes "fn apps.gardenap.main\nfn sys.ap.main\n"
  sys.home.real.finish 0
  sys.home.real.pump (ref gateway)
  sys.home.real.cell ap
  sys.home.real.finish 0
  assert sys.home.data.same sys.home.data.cells[0].program "sys.ap.main"
  sys.home.data.sourceagain "empty"
  sys.home.real.pump (ref gateway)
  sys.home.real.finish 2
  sys.home.real.pump (ref gateway)
  sys.home.real.cell ap
  sys.home.real.finish 0
  assert sys.home.data.cells[0].program.len == 0
  print "homesource: old and current AP source links resolved\n"
}
