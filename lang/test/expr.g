-- fmt: same
-- Expressions (lang.md 2, "Expressions and statements"), and the parentheses
-- precedence puts back: operators, application, construction, blocks.
fn ops a int, b int, c int -> bool = a * b / c % 2 + a - b == c && !(a < b) || a >= b
fn unary a int -> int = -a - -a
fn negations a int -> int = - -a + - - -1 + - -1.5 + -!-a + -(-a).f + -(-a)[0] + f (- -a) - - -a
fn bits a u32, b u32 -> bool = a & b | (a ^ b) << (2 >> 1) == a && (a | b) & 1 != 0 && a + b << 1 == (a + b) * 2
fn ranges xs view int, i int, n int -> int = xs[i] + xs[i + 1..n][0] + xs[0..n - 1][i]
fn calls f int -> int = f (g a) b + monotime () + f (if a then b else c) (match a { Some x => x })
fn names s Item, r ref Item -> int = s.w + r.f.g + xs[i].w + (f x).y + Item { 1, 0 }.id
fn cons -> Item = Item { id = 1, w = 0 }
fn variants s Shape -> Shape = Circle { 1 }
fn dot -> Shape = Dot
fn opts x int -> opt int = Some x
fn none -> opt int = None
fn blocks xs view int -> buffer int = filter xs { it > 0 }
fn params xs view int -> int = fold xs 0 { a b => a + b }
fn heads x int -> int = (f x) y + { 1 } 2
fn nested a bool -> int = if a then (if b then 1) else 2
fn open a int -> int = 1 + (if a then 2 else 3) + try f x + await t - (ref x).f
fn prefixes x int -> int = try f x + copy r * (spawn coro g x).w
fn await2 a task int, b task int -> int, int = await a, b + 1
fn strings -> arr byte = "a \"quoted\" \\ string\n"
fn numbers -> float = 3.14 * 0 + 1000000 + 0x43FF0000
fn bools -> bool = true == !false
fn headers xs buffer Item -> int = {
  for x in (Item { 1, 0 }) { f x }
  for x in f xs ({ it }) { g x }
  while f ({ 1 }) { break }
  match (Item { 1, 0 }) { Some x => x }
  for x in if a then xs else ys { f x }
  for x in Foo { f x }
  0
}
