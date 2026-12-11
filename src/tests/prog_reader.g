-- The caller supplies the committed revision as shared.
persist count int in shared

fn main = {
  let out, inbox = endpoint int
  if send out count then return
  if sendraw out (encode count) None then panic "closed boot direction accepted a raw send"
  let value = try recv inbox
  assert value == count
  print "prog_reader: received " value "\n"
}
