-- expect: ok
-- run: select: skipped disabled send
-- run: select: first 2 nested 9
-- run: select: closed
-- The value of a disabled send is skipped. Every enabled operand runs
-- before the first ready arm, including another select in a send value.
fn unreachable -> int = {
  print "evaluated disabled send\n"
  42
}
fn disabled tx opt wchan int = {
  select {
    send tx (unreachable ()) _ => panic "selected disabled send"
    default => print "select: skipped disabled send\n"
  }
}
fn main = {
  disabled None
  let atx, arx = channel int 1
  let btx, brx = channel int 1
  try send atx 2
  try send btx 9
  var nested = 0
  let first = select {
    recv arx got => try got
    send atx {
      nested = select {
        recv brx v => try v
        default => -1
      }
      nested
    } _ => 0
    default => -1
  }
  assert first == 2 && nested == 9
  print "select: first " first " nested " nested "\n"
  drop atx
  let r = Some arx
  select {
    recv r v => if v then panic "unexpected value" else print "select: closed\n"
    default => panic "missed close"
  }
  exit 0
}
