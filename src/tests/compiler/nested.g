-- run: nested: 42
-- A forwarder can wrap a client's message without changing the places
-- of the two optional grants within the embedded record.
type Body = rec id int, memory opt cap Memory, reply opt wchan int

type Forward = rec source int, body Body, seen bool

fn main = {
  let tx, rx = channel Forward 2
  let writer, reader = channel int 1
  try send tx Forward { 1, Body { 8, None, None }, false }
  let memory = try memcreate 4096
  try send tx Forward { 2, Body { 42, Some memory, Some writer }, true }
  let first = try recv rx
  assert !first.seen && first.source == 1 && first.body.id == 8
  if first.body.memory then panic "unexpected grant"
  if first.body.reply then panic "unexpected reply"
  var second = try recv rx
  assert second.seen && second.source == 2
  let resource = second.body.memory
  let channelout = second.body.reply
  assert memsize (try resource) == 4096
  try send (try channelout) second.body.id
  print "nested: " (try recv reader) "\n"
}
