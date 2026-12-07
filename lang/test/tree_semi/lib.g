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

-- A "{" in place of then begins the then branch where its braces close
-- at the branch's end, before a line's end, an else or a "}": after a
-- name, a literal, a ")" or a "]", an upper-case name too, after else if
-- and in an if let, and renders as then {. Any other "{" in a condition
-- is a construction or a block argument, as before then follows it.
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
  if has xs { y => y == x } { n = 6 }
  if !has xs { y => y < x } then { n = 7 }
  if yes { ok } { n = 8 }
  if !yes { ok } && ok { n = 9 } else if yes { ok } then { n = 10 }
  if let v = pick { o } { n = v }
  if x < MAX { n = 11 }
  if x > MAX {
    n = 12
  }
  if if ok then yes { ok } else false { n = 13 }
  if x == 1 then { n = 14 } -- An else below a line that ends in a comment continues its if.
  else { n = 15 }
  n
}
const MAX int = 3
fn yes f (fn -> bool) -> bool = f ()

-- A block argument in a condition may hold a statement that begins with
-- the name resource, which is a definition's word only at the top level.
fn named n int -> int = {
  var resource = 0
  if yes {
    resource = n
    resource > 0
  } then {
    resource = 2
  }
  resource
}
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