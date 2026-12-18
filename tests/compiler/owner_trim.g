-- run: trim: 1
type Owners = rec out buffer 2 wchan int
global rows arr 2 Owners
global probes int
fn next -> int = { probes = probes + 1; 1 }
fn clear items ref buffer 2 wchan int = { trim items }

fn main = {
  let tx, rx = channel int
  push rows[1].out (clone tx)
  push rows[1].out (clone tx)
  trim rows[next ()].out
  assert probes == 1 && rows[1].out.len == 0
  push rows[1].out (clone tx)
  clear rows[1].out
  assert rows[1].out.len == 0
  var items = buffer 2 wchan int
  push items tx
  trim items
  assert items.len == 0
  if recv rx then panic "owner retained"
  print "trim: " probes "\n"
}
