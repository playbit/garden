-- hash_prog_a and hash_prog_b differ in worker's body: starter holds prog
-- worker, so its code hash differs with it and its text does not. A
-- function a prog names is a program, counted once however many name it,
-- main among them.

fn worker = exit 1

fn starter = {
  let _ = prog worker
  let _ = prog worker
  let _ = prog main
}

fn main = exit 0
