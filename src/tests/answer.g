-- tests.answer: the answering cell of tests.ask (docs/lang_plan.md A7):
-- every request received on the boot Channel is a number and the wchan int
-- to answer on, which arrived as a capability and is a channel of this
-- cell from then; the square goes back on it and the handle drops with the
-- request at the end of the turn. The channel is the asking cell's word:
-- a send on it that is false, since nobody receives there or its queue is
-- full, is an answer not given, and the cell goes on. The loop ends when
-- the asking cell has exited, since its end closes the boot Channel's
-- direction. Exit 0.
-- ./run.sh _build/tests/ask.g.bin _build/tests/answer.g.bin
-- run: answer: 3 requests answered; the asking cell is gone

type Req = rec n int, reply wchan int;

fn main = {
  let out, inbox = endpoint Req;
  var count = 0;
  for r in inbox { if send r.reply (r.n * r.n) then count = count + 1; };
  print "answer: " count " requests answered; the asking cell is gone\n";
};
