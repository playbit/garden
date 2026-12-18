-- tests.math: std.math against values known to 17 digits, against what
-- its functions must be to each other, and as the hash of the bits of
-- 4,000 results, which is the same wherever it runs.
--   ./run.sh incognito=1 _build/tests/math.g.bin
-- run: math: sqrt, exp, sin and cos within 1 parts in 10^16 of 12 known values
-- run: math: 1000 points: sin^2 + cos^2, exp x * exp -x and sqrt x squared within 4 parts in 10^16
-- run: math: the bits of 4000 results hash to e78e842f60d4827d
fn main = {
  use std.math
  var worst = float 0
  worst = off worst (math.sqrt 2) 1.4142135623730951
  worst = off worst (math.sqrt 1000000) 1000
  worst = off worst (math.sqrt 0.000001) 0.001
  worst = off worst (math.exp 1) 2.718281828459045
  worst = off worst (math.exp (-1)) 0.36787944117144233
  worst = off worst (math.exp 10) 22026.465794806718
  worst = off worst (math.exp (-20.5)) 0.0000000012501528663867426
  let s1, c1 = math.sincos 1
  worst = off worst s1 0.8414709848078965
  worst = off worst c1 0.5403023058681398
  let s2, c2 = math.sincos 100
  worst = off worst s2 (-0.5063656411097588)
  worst = off worst c2 0.8623188722876839
  let s3, _ = math.sincos (math.PI / 6)
  worst = off worst s3 0.5
  var endless = float 10
  for _ in 0..12 { endless = endless * endless }
  assert endless * 0 != 0 && math.sqrt endless == endless && math.sqrt (endless * 0) == 0
  assert worst < 0.000000000000001
  print "math: sqrt, exp, sin and cos within " (int (worst * 10000000000000000)) " parts in 10^16 of 12 known values\n"
  var apart = float 0
  for i in 0..1000 {
    let x = (float i - 500) * 0.0371
    let s, c = math.sincos x
    apart = off apart (s * s + c * c) 1
    apart = off apart (math.exp x * math.exp (-x)) 1
    let q = math.sqrt (float (i + 1) * 0.37)
    apart = off apart (q * q) (float (i + 1) * 0.37)
    keep s
    keep c
    keep (math.exp x)
    keep q
  }
  assert apart < 0.000000000000002
  print "math: 1000 points: sin^2 + cos^2, exp x * exp -x and sqrt x squared within " (int (apart * 10000000000000000)) " parts in 10^16\n"
  let h = sha256 results[0..results.len]
  var hex = buffer 16 byte
  let digits = "0123456789abcdef"
  for i in 0..8 {
    push hex digits[int (h[i] >> 4)]
    push hex digits[int (h[i] & 15)]
  }
  print "math: the bits of 4000 results hash to " hex[0..16] "\n"
}

-- The larger of most and how far got is from want, as a part of want.
fn off most float, got float, want float -> float = {
  let d = if got > want then (got - want) / want else (want - got) / want
  let a = if d < 0 then -d else d
  if a > most then a else most
}

-- The results whose bits are hashed.
global results buffer 32000 byte

fn keep v float = { for b in encode v { push results b } }
