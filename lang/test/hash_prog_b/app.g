-- hash_prog_a with worker's body changed, and again, which names its own
-- program: the hash takes the cycle as one, and the tree's check refuses
-- it as a program that holds a prog.

fn worker = exit 2

fn starter = {
  let p = prog worker
  let q = prog worker
  let r = prog main
}

fn main = exit 0
fn again = { let p = prog again }
