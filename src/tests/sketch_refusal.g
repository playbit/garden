-- Use the same desk, but ask for an unavailable revision on Replace.
-- A manual retry can still launch the installed viewer.
fn main display cap Mailbox = {
  let missing = try decode prog sketch_demo.viewer.Resources (arr 32 byte)
  sketch_demo.run display missing
}
