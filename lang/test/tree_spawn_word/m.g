-- m: spawns w.counter.run, named counter.

fn main = {
  let _ = try spawn w.counter.run
  exit 0
}
