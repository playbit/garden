fn main = {
  let fixture = spawn coro vaultmember.exercise (prog receipt.main)
  assert try await fixture == 0
}
