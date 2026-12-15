fn early held wchan int = exit 237
fn wait gate rchan int, held wchan int = exit (try recv gate)
fn fail = { panic "deliberate worker fault" }
fn worker code int = exit code

-- The first cell inspects the worker slot between sends.
fn checkpoint boot rchan int = {
  assert try recv boot == 1
  assert try recv boot == 2
}

-- Hold the worker until the first cell samples this share. Dropping
-- the only Cell must stop it even with the gate's writer still alive.
fn abandon boot rchan int = {
  let keep, gate = channel int
  let held, closed = channel int
  let child = try spawn cell wait gate held
  checkpoint boot
  drop child
  if let _ = recv closed then panic "unexpected data"
  drop keep
}

fn churn boot rchan int = {
  let held, closed = channel int
  let saved = try spawn cell early held
  -- EOF witnesses release of the writer. Only await takes the result.
  if let _ = recv closed then panic "unexpected data"
  checkpoint (clone boot)
  for _ in 0..4 {
    abandon (clone boot)
    checkpoint (clone boot)
    let fault = try spawn cell fail
    assert try await fault == std.cell.FAULTED
    drop fault
    for i in 0..512 {
      let code = i % 256
      let child = try spawn cell worker code
      assert try await child == code
    }
    checkpoint (clone boot)
  }
  assert try await saved == 237
  if let _ = await saved then panic "duplicate result"
  print "late result 237 once\n"
}

-- Ask for a C content leaf without starting it or granting it any data.
fn main = {
  bedrock platform.BEDROCK
  let _, boot = endpoint int
  -- Drain the startup burst before using the boot Channel for checkpoints.
  for i in 0..17 { assert try recv boot == i }
  let source = encode (binary platform.SOURCE)
  assert source.len == 32
  assert std.text.inter.FONT.len == 78776
  let report, result = channel int
  let child = try spawn prog child.main report
  assert try recv result == 7
  assert try await child == 0
  print "asset and child 7 passed\n"
  churn boot
}
