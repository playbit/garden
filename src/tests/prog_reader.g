-- The caller supplies the committed revision as shared.
persist count int in shared

fn main inbox rchan int = {
  let value = try recv inbox
  assert value == count
  print "prog_reader: received " value "\n"
}
