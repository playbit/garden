-- Semicolons (docs/lang.md 2): the end of a line is one after a token
-- that can end a statement, one may be written, and one may be left out
-- before a "}". Every form here renders without one.

type Unit = rec;
type Pair = rec
  a int,
  b int; -- an explicit one, and a comment beside it

-- A ";" written after every statement, and after the block.
fn explicit x int -> int = { let y = x + 1; y; };

-- None before the "}".
fn before x int -> int = { let y = x + 1; y }

-- A line that ends in an operator goes on.
fn lines x int -> int = {
  let y = x +
    1
  y
}

-- break, continue and return end their lines.
fn ends x int -> int = {
  var n = 0
  loop {
    n = n + 1
    if n == x then break
    if n < x then continue
    return n
  }
  n
}

fn arms o opt int -> int = match o { Some v => v; None => 0 }

-- A construction over lines: a "," after each field, the last too.
fn cons x int -> Pair = Pair {
  a = x,
  b = x,
}

-- An else on the line of the "}" before it.
fn other x int -> int = if x == 0 then {
  1
} else {
  2
}

-- An else at the start of a line continues the if before it, the nearest
-- one still open, and renders on the line of what comes before it.
fn below x int -> int = if x == 0 then {
  let y = x + 1
  y
}
else {
  let y = x - 1
  y
}
fn nested x int, y int -> int = {
  if x == 0 then if y == 0 then 1
  else 2
  else 3
}
fn closed x int, y int -> int = {
  var n = 0
  if x == 0 then {
    if y == 0 then n = 1
  }
  else n = 2
  n
}

-- A "{" in place of then begins the then branch, after a name, a literal,
-- a ")" or a "]", after else if and in an if let, and renders as then {.
-- After an upper-case name it begins a construction, as anywhere; after a
-- call, a block with parameters is its argument, and a block argument with
-- none is written in parentheses.
fn braces x int, ok bool, bs arr 2 bool, o opt int, xs arr 3 int -> int = {
  var n = 0
  if ok { n = 1 }
  if x == 0 {
    n = 2
  } else if (x == 1) {
    n = 3
  } else if bs[1] {
    n = 4
  }
  if let v = o { n = v }
  if alike Pair { a = x, b = x } { n = 5 }
  if (has xs { y => y == x }) { n = 6 }
  if has xs { y => y > x } { n = 7 }
  if !has xs { y => y < x } then { n = 8 }
  if (yes { ok }) { n = 9 }
  if !(yes { ok }) { n = 10 } else if ok && (yes { ok }) { n = 11 }
  if let v = (pick { o }) { n = v }
  if x == 1 then { n = 12 } -- An else below a line that ends in a comment continues its if.
  else { n = 13 }
  n
}
fn yes f (fn -> bool) -> bool = f ()
fn pick f (fn -> opt int) -> opt int = f ()
fn alike p Pair -> bool = p.a == p.b
fn has xs view int, p (fn int -> bool) -> bool = {
  for x in xs { if p x { return true } }
  false
}

-- One function four ways (docs/lang.md 2, "Semicolons"): each renders as
-- the first.
fn one n int = {
  var left = n
  while left != 0 {
    print left "\n"
    left = left - 1
  }
}
fn two n int = {
  var left = n;
  while left != 0 { print left "\n"; left = left - 1
  }
}
fn three n int = {
  var left = n;
  while left != 0 { print left "\n"; left = left - 1; }
}
fn four n int = { var left = n; while left != 0 { print left "\n"; left = left - 1; } }

-- A comment after the last token of a line, and the end of the text
-- with no line end before it.
fn noted -> int = 1 -- beside
fn last = { }