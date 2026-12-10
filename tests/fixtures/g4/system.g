fn main = {
  supervisor platform.SV
  let ready, _ = endpoint int
  let report, result = channel int
  let _ = try spawn prog child.main report
  assert try recv result == 7
  try send ready 1
}
