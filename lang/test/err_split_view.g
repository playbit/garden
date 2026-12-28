-- expect: E024 main:1 NotFlat View holds view byte
-- A split mailbox's messages cross cells: none may hold a view.
type Local = rec t task int
type View = rec v view byte
fn main incoming cap Mailbox = {
  let _, _ = std.mailbox.split View incoming
}
