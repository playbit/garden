-- run: 5 5 1 2
-- run: 7 7 -1 0
type Dir = enum Left | Up | Right | Down
fn group d Dir -> int = match d { Left | Right => 5; Up => 1; _ => 2 }
fn number n int -> int = match n { 3 | 17 => 7; 0 => -1; _ => 0 }
fn main = {
  print (group Left) " " (group Right) " " (group Up) " " (group Down) "\n"
  print (number 3) " " (number 17) " " (number 0) " " (number 42) "\n"
  exit 0
}
