-- The definitions of parens.g as they render, each minus before a
-- negation apart from it: each reads as its twin there does.

fn twice x int -> int = {
  let y = - -x
  y
}

fn thrice x int -> int = - - -x
fn literal -> int = - -1
fn decimal -> float = - -1.5
fn named -> int = - -num.K + - -2num.ms
fn grouped x int -> int = -(-x + 1)
fn subtract x int, y int -> int = x - - -y

fn last x int -> int = {
  let y = x + 1
  - -y
}

fn spans xs arr 3 int, x int -> int = {
  var n = xs[- -x]
  for i in - -x..- -(x + 3) { n = n + i }
  n
}

fn wide a int, b int -> int = - -a * - -b + - -(a + b) * - -(a - b) - - -a * - -b
