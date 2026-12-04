fn main = {
  let fixture = go vaultmember.exercise (prog receipt.main)
  assert try await fixture == 0
}
