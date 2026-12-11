fn read result wchan int = {
  let start = monotime ()
  if std.text.cjk.FONT.len == 0 then {
    assert std.text.noto.FONT.len == 0
    try send result (-1)
    return
  }
  assert std.text.cjk.FONT.len == 36174296 && std.text.noto.FONT.len == 5038236
  assert load u32 std.text.cjk.FONT 0 == 256 && load u32 std.text.noto.FONT 0 == 256
  try send result (int (monotime () - start))
}

fn main = {
  print "installed idle, no constant read\n"
  let tx, rx = channel int 2
  let _ = try spawn cell read (clone tx)
  let _ = try spawn cell read (clone tx)
  let first = try recv rx
  let second = try recv rx
  if first < 0 || second < 0 then {
    assert first == -1 && second == -1
    print "installed no filesystem fallback\n"
    return
  }
  let _ = try spawn cell read tx
  let warm = try recv rx
  print "installed shared cold ns " first " " second " warm ns " warm "\n"
}
