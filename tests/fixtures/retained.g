type Job = rec reply wchan int, depth int
fn worker job Job = {
  if job.depth > 0 then {
    let inner = try spawn prog worker Job { clone job.reply, 0 }
    assert try await inner == 0
    return
  }
  write "worker online\n"
  -- The receiver samples the executing Memory before granting more credit.
  for _ in 0..8 { try send job.reply 7 }
}
fn first job Job = {
  if job.depth > 0 then {
    let c = try spawn prog second Job { clone job.reply, job.depth - 1 }
    assert try await c == 0
  } else {
    let w = try spawn prog worker Job { clone job.reply, 1 }
    assert try await w == 0
  }
}
fn second job Job = {
  if job.depth > 0 then {
    let c = try spawn prog first Job { clone job.reply, job.depth - 1 }
    assert try await c == 0
  } else {
    let w = try spawn prog worker Job { clone job.reply, 0 }
    assert try await w == 0
  }
}
fn main report wchan int = {
  let a = try spawn prog first Job { clone report, 2 }
  assert try await a == 0
  let b = try spawn prog second Job { report, 2 }
  assert try await b == 0
}
