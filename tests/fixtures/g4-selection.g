fn worker n int = {
  if n > 0 then {
    let c = try spawn prog worker (n - 1)
    assert try await c == 0
  }
}

fn first n int = {
  if n > 0 then {
    let c = try spawn prog second (n - 1)
    assert try await c == 0
  }
  let w = try spawn prog worker 1
  assert try await w == 0
}

fn second n int = {
  if n > 0 then {
    let c = try spawn prog first (n - 1)
    assert try await c == 0
  }
  let w = try spawn prog worker 0
  assert try await w == 0
}

fn main report wchan int = {
  let a = try spawn prog first 2
  assert try await a == 0
  let b = try spawn prog second 1
  assert try await b == 0
  write "G4 child: cyclic edition\n"
  try send report 7
}
