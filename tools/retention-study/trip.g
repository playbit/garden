-- The system chosen for a trip. It starts Music Box, whose exporter
-- first runs on the second visit.
fn main ready wchan int = {
  bedrock platform.BEDROCK
  let played, done = channel int
  let music = try spawn prog player.main "music" player.Start { played }
  assert try recv done == 1
  assert try await music == 0
  try send ready 1
}
