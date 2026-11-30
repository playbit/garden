-- After the number 0 a word that begins with x reads as a hexadecimal
-- number, 0xc, so the short form never begins a unit's name with one there.
const xc int = 12

fn main = {
  var n = my.bare 1 + my.qualified 1 + my.words 1 + my.safe 1 + my.range 1 + trunc (my.decimal 1.0)
  n = n + my.alias 1 + my.outer 1 + my.path 1 + my.rootpath 1
  n = n + app.wide 1 + outward.inner.c.above 1 + outward.inner.c.foo 1 + outward.inner.c.inner 1
  exit n
}
