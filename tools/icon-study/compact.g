fn point pos ref int -> std.outline.Point = {
  let i = copy pos
  pos = i + 4
  std.outline.Point { f32 (load i16 DATA i) / 1024, f32 (load i16 DATA (i + 2)) / 1024 }
}

fn prepare pos ref int, data view byte -> std.outline.Prepared = {
  use std.outline
  var p = outline.Path { }
  loop {
    let op = DATA[copy pos]
    pos = copy pos + 1
    if op == 4 then break
    if op == 3 then {
      assert outline.close p
    } else {
      let a = point pos
      if op == 0 then assert outline.move p a
      else if op == 1 then assert outline.line p a
      else {
        assert op == 2
        assert outline.quad p a (point pos)
      }
    }
  }
  try outline.prepare p data 0
}

global scratch arr std.outline.MAX_ROWS_BYTES byte

fn record pos ref int -> std.outline.Bounds, str = {
  let p = prepare pos scratch
  p.bounds, scratch[0..p.end * 4]
}
