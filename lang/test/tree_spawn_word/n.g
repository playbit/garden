-- n: spawns a function whose namespace's word is too long to name its cell.

fn main = {
  let _ = try spawn cell w.abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyzabcdefghijkl.run
  exit 0
}
