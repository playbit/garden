persist left buffer int

fn main = {
  let v = left[0..1]
  trim left
  assert v.len == 1
}
