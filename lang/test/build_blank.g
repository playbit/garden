-- expect: ok
-- run: blank bindings passed
fn twice visit (fn int) = { visit 1; visit 2 }

fn main = {
  var visits = 0
  let out, inbox = channel int 1
  {
    let _ = clone out
    let _ = clone out
    drop out
    let counts, _ = channel int 1
    assert send counts 1
    twice { _ => visits = visits + 1 }
  }
  assert visits == 2
  var pointer = ref visits
  pointer = 3
  assert visits == 3
  if recv inbox then panic "a blank kept its handle after scope exit"
  print "blank bindings passed\n"
}
