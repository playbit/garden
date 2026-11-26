-- expect: ok
persist left int in first
persist right int in second
fn run f (fn -> int) -> int = f ()
fn through f (fn -> int) -> int = run { f () }
fn a = { print (through { left }) }
fn b = { print (through { right }) }
fn main = {
  let x = try spawn a "chess" in first
  let y = try spawn b "chess2" in second
}
