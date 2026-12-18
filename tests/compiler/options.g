-- run: -23 17 0
-- run: -23 9
-- None and a present zero have different tags.
fn choose x int -> opt int = if x > 0 then None else Some x
fn read x opt int -> int = match x { Some n => n; None => 17 }
fn value x opt int -> int = if let n = x then n else 9

fn main = {
  let a = choose (-23)
  let b = choose 42
  print (read a) " " (read b) " " (read (Some 0)) "\n"
  print (value a) " " (value b) "\n"
  exit 0
}
