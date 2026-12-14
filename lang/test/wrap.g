-- fmt: same
-- Wrapping (lang.md 2, "Syntax"): one line up to 100 columns, else broken
-- at statement boundaries, each statement flat if it fits.
fn fits a int, b int, c int, d int, e int, f int, g int, h int -> int = a + b + c + d + e + f + g
fn wide a int, b int, c int, d int, e int, f int, g int, h int -> int = a + b + c + d + e + f + g + h
fn body = {
  let n = 1000000
  for i in 0..n { nop () }
  print "sync " ((t1 - t0) * 1000000000 / (cpuHz () * n)) " ns per round trip\n"
  exit 0
}
fn deep a int -> int = {
  if a == 0 then {
    let x = 1
    loop {
      if x > 10 then break
      x = x + 1
    }
    while x > 0 {
      if x == 5 then {
        print "five\n"
        x = 0
      } else {
        x = x - 1
      }
    }
  } else {
    let y = match a {
      Some x => x
      None => 0
    }
    return y
  }
  0
}
fn arms s Shape -> float = match s {
  Circle r => 3.14 * r * r * 3.14 * r * r * 3.14 * r * r * 3.14 * r * r * 3.14 * r * r
  Rect w h => w * h
  Dot => 0
}
fn cases a rchan int, b wchan int -> int = select {
  recv a message => {
    let v = try message
    print "a " v "\n"
    print "b " v "\n"
    print "c " v "\n"
    print "d " v "\n"
    0
  }
  send b 1 _ => 1
  default => 2
}
fn args xs view int -> buffer int = filter xs {
  let keep = it > 0 && it < 100 && it != 50 && it != 51 && it != 52 && it != 53 && it != 54
  keep
}
fn widest a int -> int = a + a + a + a + a + a + a + a + a + a + a + a + a + a + a + a + a + a + a + a + a + a + a
