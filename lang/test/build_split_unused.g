-- expect: ok
-- What crosses between cells is checked where the program can reach it.
type M = rec n int, name arr byte
fn dead b cap Mailbox = {
  let x, y = std.mailbox.split M b
  drop x
  drop y
}
fn main = print "ok\n"
