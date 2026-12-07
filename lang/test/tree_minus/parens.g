-- Negations of negations, written with parentheses. "--" begins a
-- comment (docs/lang.md 2, "Lexical"), so a minus before a negation
-- renders apart from it, "- -x", in the short form and in the full,
-- and reads back as the same tree: spaced.g holds these definitions as
-- they render, and lang/test.sh asserts that each has its twin's code hash.

-- Rendered "let y = --x", this would read back as "let y = y".
fn twice x int -> int = {
  let y = -(-x)
  y
}
fn thrice x int -> int = -(-(-x))
fn literal -> int = -(-1)
fn decimal -> float = -(-1.5)

-- A name and a number with a unit, which the full form writes with "@".
fn named -> int = -(-num.K) + -(-2num.ms)

-- A binary operand is parenthesized, whatever it begins with.
fn grouped x int -> int = -(-x + 1)
fn subtract x int, y int -> int = x - -(-y)

-- A statement of a broken block that begins with the negation.
fn last x int -> int = {
  let y = x + 1
  -(-y)
}

-- The ends of a range, and an index.
fn spans xs arr 3 int, x int -> int = {
  var n = xs[-(-x)]
  for i in -(-x)..-(-(x + 3)) { n = n + i }
  n
}

-- Broken after an operator at a width, a line begins with the negation.
fn wide a int, b int -> int = -(-a) * -(-b) + -(-(a + b)) * -(-(a - b)) - -(-a) * -(-b)
