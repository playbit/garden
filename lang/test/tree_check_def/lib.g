persist kept buffer int

fn forget = trim kept

-- The message has the function's own name, without its namespace.
fn holds = {
  let v = kept[0..1]
  forget ()
  assert v.len == 1
}
