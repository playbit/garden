-- An argument can end the function before its call. The arms around it still
-- share the choice's stack.
fn one n int -> buffer int = {
  var b = buffer int
  push b n
  b
}

fn show b view int = {
  for x in b { print x " " }
  print b.len "\n"
}

fn first i int -> buffer int = {
  if i < 5 then return if i == 0 then one (if i > 7 then panic "seven" else panic "zero") else if i == 1 then one 11 else one 12
  if i == 5 then one (if i > 7 then panic "seven" else panic "five") else if i == 6 then one 13 else one 14
}

fn middle i int -> buffer int = {
  if i < 5 then return match i {
    1 => one 15
    2 => one (if i > 7 then panic "seven" else panic "two")
    _ => one 16
  }
  let kept = if i == 5 then one 17 else if i == 6 then one (if i > 7 then panic "seven" else panic "six") else one 18
  let other = one 19
  if other[0] == 19 then kept else other
}

fn main = {
  for i in 1..5 { show (first i) }
  for i in 6..8 { show (first i) }
  show (middle 1)
  for i in 3..6 { show (middle i) }
  show (middle 7)
}
