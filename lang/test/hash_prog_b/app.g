-- A changed worker and a program that holds its own hash.

fn worker = exit 2

fn starter = {
  let _ = prog worker
  let _ = prog worker
  let _ = prog main
}

fn main = exit 0
fn again = { let _ = prog again }
