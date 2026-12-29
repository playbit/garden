-- expect: ok
-- build: E025 main:1 Schema Local holds task int, which stays in its cell
-- A split mailbox's messages cross cells: none may hold a task.
type Local = rec t task int
type View = rec v view byte
fn main incoming cap Mailbox = {
  let _, _ = std.mailbox.split Local incoming
}
