-- expect: ok
-- build: E010 main:1 Literal unknown escape \q
-- build: E010 main:2 Literal unknown escape \x
-- An escape no string has, where a program reads the string: a literal and
-- a constant. A definition no program reaches is not asked.
const Bad str = "a\qb"
fn dead = print "\q"
fn shown s str = print s
fn main = {
  print Bad
  shown "\x"
  print "ok\n"
}
