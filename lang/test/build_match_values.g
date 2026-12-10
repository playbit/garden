-- expect: ok
-- run: Two two-or-three other K 0 4 1 x big 3 9 2 8
-- run: 4
-- A match on a number, its heads literals and constants, several to an
-- arm with |, and _ for the rest (lang.md 2, "Expressions and
-- statements"); | and _ on an enum and an option; break and continue in
-- an arm reach the loop around the match.
type Kind = enum One | Two | Three | Four
type Px = int
const K int = 7
const BIG u32 = 0x80000000
fn name i int -> str = match i {
  0 => "Zero"
  1 => "One"
  2 => "Two"
  _ => "Many"
}
fn group i int -> str = match i {
  2 | 3 => "two-or-three"
  K => "K"
  _ => "other"
}
fn kind k Kind -> int = match k {
  One => 1
  Two | Three => 0
  _ => 4
}
fn px p Px -> int = match p {
  0 => 0
  10 => 1
  _ => 2
}
fn flags f u32 -> str = match f {
  BIG => "big"
  0x1 => "x"
  _ => "-"
}
fn some o opt int -> int = match o {
  Some v => v
  _ => 9
}
fn bytes b byte -> int = match b {
  0xff => 8
  _ => 0
}
fn loopy -> int = {
  var n = 0
  for i in 0..10 {
    match i {
      3 => continue
      5 => break
      _ => n = n + 1
    }
  }
  n
}
fn main = {
  print (name 2) " " (group 3) " " (group 9) " " (group 7)
  print " " (kind Two) " " (kind Four) " " (kind One) " " (flags 1) " " (flags 0x80000000)
  print " " (some (Some 3)) " " (some None) " " (px 20) " " (bytes 255) "\n"
  print (loopy ()) "\n"
  exit 0
}
