-- run: grants: GPU
-- run: grants: client
-- Check the two shapes of the actual supervisor grant. The producer
-- sends both ends of one buffered channel, so neither needs a service.
fn main boot rchan sys.llm.Grant = {
  var gpu = try recv boot
  assert gpu.kind == sys.llm.GRANT_GPU
  if gpu.tx then panic "extra tx"
  if gpu.rx then panic "extra rx"
  let toopt = gpu.gputx
  let to = try toopt
  let repliesopt = gpu.gpurx
  let replies = try repliesopt
  try send to std.wgpu.Note { head = 42 }
  let note = try recv replies
  assert note.head == 42
  print "grants: GPU\n"
  var client = try recv boot
  assert client.kind == sys.llm.GRANT_CLIENT
  if client.gputx then panic "extra gputx"
  if client.gpurx then panic "extra gpurx"
  let outputopt = client.tx
  let output = try outputopt
  let inputopt = client.rx
  let input = try inputopt
  try send output (encode (int 23))
  let message = try recv input
  assert load int message 0 == 23
  print "grants: client\n"
}
