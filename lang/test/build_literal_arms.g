-- expect: ok
-- run: 32767 -32768 5 0 7 -1 4 9
-- An arm of an if or a match that is a literal takes the type of the arms
-- that are not, whichever comes first, as a literal operand takes the other
-- side's (lang.md 2, "Lexical"): under a conversion the if is the int its
-- other arm is, and the conversion applies to it, and beside an i16 the
-- literal is an i16.
fn clamp16 x int -> i16 = i16 (if x < -32768 then -32768 else if x > 32767 then 32767 else x)
fn pick c bool, n i16 -> i16 = {
  let v = if c then 0 else n
  v
}
fn or_none o opt int -> i16 = i16 (match o { None => -1; Some v => v })
fn either o opt i16 -> i16 = {
  let v = match o { None => 9; Some v => v }
  v
}
fn main = {
  print (clamp16 40000) " " (clamp16 (-40000)) " " (clamp16 5)
  print " " (pick true 7) " " (pick false 7)
  print " " (or_none None) " " (or_none (Some 4)) " " (either None) "\n"
  exit 0
}
