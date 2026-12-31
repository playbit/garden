-- run: a deep queue: true 3 of 700, true 2 of 0, then 700 of 9, closed none
type Pt = rec x int, y int

fn numbers n int, tag int -> arr int = {
  var xs = buffer int
  for _ in 0..n { push xs tag }
  copy xs[0..n]
}

-- A channel deeper than 16 that stays in its cell keeps an array of any
-- length whole. A select offers and receives it as send and recv do.
fn main = {
  let tx, rx = channel arr int 17
  select { send tx (numbers 700 3) ok => print "a deep queue: " ok }
  select { recv rx m => { let xs = try m; print " " xs[699] " of " xs.len } }
  let out, input = channel arr Pt 17
  let points = arr 3 Pt
  select { send out (copy points[0..2]) ok => print ", " ok }
  select { recv input m => { let ps = try m; print " " ps.len " of " ps[1].y } }
  try send tx (numbers 700 9)
  let xs = try recv rx
  print ", then " xs.len " of " xs[699]
  drop tx
  select { recv rx m => print ", closed " (if let _ = m then "some" else "none") "\n" }
}
