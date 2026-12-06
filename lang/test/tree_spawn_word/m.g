-- m: spawns w.counter.run, named counter.

fn main = {
  let _ = try spawn cell w.counter.run
  exit 0
}
