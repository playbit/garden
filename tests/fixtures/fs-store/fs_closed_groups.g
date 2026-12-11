fn main = {
  let fixture = spawn coro vault_member.exercise (prog receipt.main)
  assert try await fixture == 0
}
