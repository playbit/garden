const xb int = 4
const xA int = 10
const x_b int = 11
const X1 int = 5
const xf float = 2.0

-- The bare name would be read as digits, 0xb as 11, so the name is
-- written in full: a definition of the root's, and one of any namespace's.
fn bare n int -> int = n + 0@my.xb + 0@xc

-- A qualifier that begins with x is read so too.
fn qualified n int -> int = n + 0@my.xs.ms + 0@xa.ms

-- Whatever follows the x: 0xA is 10, and 0x_b no number.
fn words n int -> int = n + 0@my.xA + 0@my.x_b + 0@my.x_s.ms + 1@my.xA

-- Only the number 0 takes the x, and only a lower-case one.
fn safe n int -> int = n + 1@my.xb + 00@my.xb + 10@my.xb + 1@my.xs.ms + 0@my.X1 + 0@lib.unit.KB
fn decimal n float -> float = n + 0.0@my.xf

fn range n int -> int = {
  var sum = n
  for i in 0@my.xb..0@my.xb { sum = sum + i }
  sum
}

-- A name that use binds is a qualifier as any other.
fn alias n int -> int = {
  use lib.unit.xs
  let a = n + 1xs.ms + 2xs.ms + 3xs.ms + 4xs.ms + 5xs.ms
  a + 0@lib.unit.xs.ms + 0@lib.unit.xs.xm
}

-- Both names are bound by a use. After 0 the first word is unit, not xs.
fn outer n int -> int = {
  let a = n + 1@lib.unit.xs.ms + 2@lib.unit.xs.ms + 3@lib.unit.xs.ms + 4@lib.unit.xs.ms
  let b = a + 1@lib.unit.KB + 2@lib.unit.KB + 3@lib.unit.KB + 4@lib.unit.KB
  b + 0@lib.unit.xs.ms + 0@lib.unit.KB
}

-- No number stands before the path of a use, so an x may begin it.
fn path n int -> int = {
  let a = n + 0@my.xs.deeper.ms + 0@my.xs.deeper.ms + 0@my.xs.deeper.ms + 0@my.xs.deeper.ms
  a + 0@my.xs.deeper.ms + 0@my.xs.deeper.ms + 0@my.xs.deeper.ms + 0@my.xs.deeper.ms
}

fn rootpath n int -> int = {
  let a = n + 0@xa.deeper.ms + 0@xa.deeper.ms + 0@xa.deeper.ms + 0@xa.deeper.ms
  a + 0@xa.deeper.ms + 0@xa.deeper.ms + 0@xa.deeper.ms + 0@xa.deeper.ms
}
