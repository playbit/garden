-- tests.closed: a try send on a closed channel ends the cell with the
-- message (lang.md 4: send returns false once the last rchan has dropped, and
-- try panics on false, which is Go's behavior). The second line is the
-- failed check, then the fault record; the run ends.
-- run: closed: sending on a closed channel
-- run: main:4 send on a closed channel
-- run: (a fault record)

fn main = {
  let tx, rx = channel int 1
  drop rx
  print "closed: sending on a closed channel\n"
  try send tx 1
  print "closed: not reached\n"
  exit 0
}
