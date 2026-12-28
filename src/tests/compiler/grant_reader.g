-- run: grants: GPU
-- run: grants: conversation
-- Check the actual supervisor grant. The producer sends both ends of one
-- buffered GPU channel, so it needs no service, and opens a conversation.
fn main boot rchan sys.llm.Grant = {
  var grant = try recv boot
  let toopt = grant.gputx
  let to = try toopt
  let repliesopt = grant.gpurx
  let replies = try repliesopt
  try send to std.wgpu.Note { head = 42 }
  let note = try recv replies
  assert note.head == 42
  print "grants: GPU\n"
  let opensopt = grant.opens
  let opens = try opensopt
  var o = try recv opens
  match try recv o.turns {
    std.llm.Go maxtokens => assert maxtokens == 23
    std.llm.Say _ _ _ => panic "a Say for a Go"
  }
  print "grants: conversation\n"
}
