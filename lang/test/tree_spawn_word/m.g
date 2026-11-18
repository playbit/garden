-- m: spawns w.counter.run, named counter.

fn main = {
  let c = try spawn w.counter.run
  exit 0
}
