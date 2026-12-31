persist mine int

global other int

persist spare buffer int
persist kept buffer int

fn forget = trim kept

-- The message has the function's own name, without its namespace.
fn holds = {
  let v = kept[0..1]
  forget ()
  assert v.len == 1
}

fn once n int, f (fn int) = f n

fn worker = {
  other = 1
  mine = 2
}

-- A root that only another program uses is not the one to name.
fn starts = {
  push spare 1
  once 1 { _ => forget () }
  let _ = spawn prog worker "w"
}
