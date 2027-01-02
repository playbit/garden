fn fault = { panic "scoped: swallowed fault" }
fn quiet = { }

fn worker = {
  let grandchild = try spawn cell fault ()
  let _ = await grandchild
  for _ in 0..300 {
    let replacement = try spawn cell quiet ()
    assert try await replacement == 0
  }
  exit 7
}

fn main = {
  let child = try spawn cell worker ()
  assert try await child == 7
  print "scoped: expected output\n"
}
