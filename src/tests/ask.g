-- tests.ask: a request with its reply channel across two binaries, with
-- tests.answer on the boot Channel (docs/lang_plan.md A7): the message
-- type is a record with a wchan int, so each request carries a capability
-- that the type's descriptor places (lang.md 3, "Messages are flat"). For
-- each of three numbers a fresh channel of one value is made, its sending
-- handle moves to the other cell inside the request, which promotes the
-- channel to one of sv's, and the square comes back on it. main's exit
-- closes the boot Channel for the answering cell, which ends its loop.
-- ./run.sh _build/tests/ask.g.bin _build/tests/answer.g.bin
-- run: ask: 1 squared is 1
-- run: ask: 2 squared is 4
-- run: ask: 3 squared is 9
-- run: ask: ok

type Req = rec n int, reply wchan int;

fn main = {
  let out, inbox = endpoint Req;
  for i in 1..4 {
    let reply, answer = channel int 1;
    try send out Req { i, reply };
    let a = try recv answer;
    assert a == i * i;
    print "ask: " i " squared is " a "\n";
  };
  print "ask: ok\n";
};
