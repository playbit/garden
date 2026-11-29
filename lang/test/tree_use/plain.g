fn calc s lib.fs.Shape -> int = {
  let x = lib.fs.scale 3
  let y = {
    var buf = arr lib.fs.SIZE byte
    match s { lib.fs.Circle r => r + buf.len; lib.fs.Dot => lib.fs.extra.one () }
  }
  lib.fs.scale (x + y)
}
