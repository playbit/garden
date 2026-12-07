-- std.math: the functions a motion's closed form needs, written in the
-- four operations of binary64, which every host computes alike: a cell
-- is built with no fused multiply-add (Makefile, -ffp-contract=off), so
-- a value has the same bits on the Mac and in a browser tab. Each is
-- within a few units in the last place of the true value over what a
-- motion asks of it (tests.math).

const PI float = 3.141592653589793

-- The whole number nearest x, halves away from zero. x within what an
-- int holds.
fn nearest x float -> int = if x >= 0 then int (x + 0.5) else -int (0.5 - x)

-- The square root of x, 0 for an x that is not above 0, a NaN among
-- them, and an infinity for one: x brought into 1 to 4 by fours, then
-- Newton's steps from the middle.
fn sqrt x float -> float = {
  if !(x > 0) then return 0
  if x * 0 != 0 then return x
  var s = float 1
  var y = x
  while y >= 4 {
    y = y / 4
    s = s * 2
  }
  while y < 1 {
    y = y * 4
    s = s / 2
  }
  var r = (1 + y) / 2
  for _ in 0..6 { r = (r + y / r) / 2 }
  s * r
}

-- ln 2 in two parts, the first with zeros in its low bits so that a
-- small whole number of it is exact, and its inverse.
const LN2_HIGH float = 0.693147180369123816490

const LN2_LOW float = 0.000000000190821492927058770002
const PER_LN2 float = 1.44269504088896338700

-- e to the x: x less a whole number k of ln 2, the series of what is
-- left, at most 0.35, to its 13th power, and 2 to the k by squaring.
-- 0 below -745, where a binary64 has nothing left, and e to the 709
-- above it.
fn exp x float -> float = {
  if x < -745 then return 0
  let v = if x > 709 then float 709 else x
  let k = nearest (v * PER_LN2)
  let r = v - float k * LN2_HIGH - float k * LN2_LOW
  var p = float 1
  var n = 13
  while n > 0 {
    p = 1 + r * p / float n
    n = n - 1
  }
  var s = float 1
  var two = if k >= 0 then float 2 else 0.5
  var left = if k >= 0 then k else -k
  while left > 0 {
    if left % 2 == 1 then s = s * two
    two = two * two
    left = left / 2
  }
  p * s
}

-- Half of pi in two parts, as ln 2 is, and its inverse.
const HALF_PI_HIGH float = 1.57079632673412561417

const HALF_PI_LOW float = 0.0000000000607710050650619224932
const PER_HALF_PI float = 0.636619772367581382433

-- The sine and the cosine of x radians: x less a whole number of
-- quarter turns, the two series of what is left, at most a half of a
-- quarter turn, and the quarter says which is which. x within a few
-- thousand turns, past which the two parts of pi no longer hold it.
fn sincos x float -> float, float = {
  let k = nearest (x * PER_HALF_PI)
  let r = x - float k * HALF_PI_HIGH - float k * HALF_PI_LOW
  let rr = r * r
  var s = float 1
  var n = 17
  while n > 1 {
    s = 1 - rr * s / float (n * (n - 1))
    n = n - 2
  }
  s = r * s
  var c = float 1
  n = 16
  while n > 0 {
    c = 1 - rr * c / float (n * (n - 1))
    n = n - 2
  }
  let q = (k % 4 + 4) % 4
  if q == 0 then return s, c
  if q == 1 then return c, -s
  if q == 2 then return -s, -c
  -c, s
}
