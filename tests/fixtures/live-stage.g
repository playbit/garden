fn main ready wchan int = {
  bedrock platform.BEDROCK
  assert platform.PANEL.len == 4 && platform.PANEL[0] == 105
  let tx, rx = channel std.fs.Attach 1
  let _ = try spawn prog files "files" rx
  checkfile (clone tx)
  print "revision " (revision ()) " " (studio.machines ()) "\n"
  sys.desktop.root.run ready (binary platform.SOURCE)
  drop tx
}

-- An ordinary named child owns its persistent archive. As in tests.fs_cross,
-- the two peers agree on a private mount, here on its own default store.
fn files rx rchan std.fs.Attach = {
  var mount = sys.fs.Mount { root = rx, first = 2, last = 1000 }
  mount.filesystem[0] = 42
  mount.epoch[0] = 1
  sys.fs.run mount std.fs.Ok
}

fn save s ref std.fs.Session, text str, serial u64 = {
  use std.fs
  let writer = fs.open s "garden.txt" fs.WRITE (fs.any ())
  assert writer.status == fs.Ok
  let status, count = fs.write s writer.file 0 text
  assert status == fs.Ok && count == text.len
  let closed = fs.close s writer.file fs.SYNC fs.RequestId { 42, serial }
  assert closed.status == fs.Ok
  print "a9 saved garden.txt " closed.info.file " " text "\n"
}

fn checkfile tx wchan std.fs.Attach = {
  use std.fs
  var mount = fs.Root { tx }
  let status, conn = fs.session mount
  assert status == fs.Ok
  var s = try conn
  let reader = fs.open s "garden.txt" fs.READ (fs.any ())
  if reader.status == fs.Missing then {
    save (ref s) "irises" 1
    return
  }
  assert reader.status == fs.Ok
  var b = arr 64 byte
  let code, n = fs.read s reader.file 0 b
  assert code == fs.Ok
  assert (fs.close s reader.file 0 { }).status == fs.Ok
  print "a9 reopened garden.txt " reader.info.file " " b[0..n] "\n"
  if fs.same reader.info.revision (fs.any ()) then panic "empty revision"
  -- A returning to the longer note. Give the test time to cut power before readiness.
  if n > 6 && revision () == 1 then {
    print "return before readiness\n"
    select { until (monotime () + 2000000000) => { } }
  }
  if n == 6 && revision () == 2 then save (ref s) "irises and poppies" 2
}

fn revision -> int = 1
