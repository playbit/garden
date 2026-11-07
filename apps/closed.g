-- apps/closed.g: a try send on a closed channel ends the cell with the
-- message (lang.md 4: send returns false after close, and try panics on
-- false, which is Go's behavior). The second line is the failed check,
-- then the fault record; the run ends.
-- run: closed: sending on a closed channel
-- run: main:4 send on a closed channel
fn main = {
  let ch = channel int 1;
  close ch;
  print "closed: sending on a closed channel\n";
  try send ch 1;
  print "closed: not reached\n";
  exit 0;
};
