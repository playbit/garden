-- A changed worker and a program that holds its own hash.

fn worker = exit 2

fn starter = {
  let p = prog worker
  let q = prog worker
  let r = prog main
}

fn main = exit 0
fn again = { let p = prog again }
