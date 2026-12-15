-- expect: ok
-- Links in an arr that crosses cells (lang.md 3, "Messages are flat"): the
-- check a recv makes of each element lands a link where the element that
-- covers its target has a value of the link's type, an item in any element
-- of the message and never one inside a variant, and a bare link is never
-- 0; each arr is sent back, checked the same before it leaves. It cannot
-- run without a peer: the test is the C it builds to.
type Item = rec key int, next opt link Item
type Slot = enum Empty | Full item Item
type Cell = rec item Item, s Slot, to link Item
fn main incoming cap Mailbox = {
  let out, inbox = std.mailbox.split arr Cell incoming
  for msg in inbox { if msg.len > 0 then print msg[0].to.key "\n"; try send out msg }
  exit 0
}
