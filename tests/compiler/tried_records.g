-- run: argument 3 a text past fifteen bytes
-- run: pushed 4 short, 5 a text past fifteen bytes
-- run: sent on 6 short
-- run: in an option 7 a text past fifteen bytes
-- run: assigned 8 short
-- run: closed
-- A record that holds a handle and a string is used where try receives it.
type Port = rec n int, tx wchan int, name str
fn port tx wchan int, n int -> Port = Port { n, tx, (if n % 2 == 0 then "short" else "a text past fifteen bytes") }
fn show what str, p Port = print what " " p.n " " p.name "\n"
fn receive rx rchan Port, tx wchan int = {
  show "argument" (try recv rx)
  var ports = buffer Port
  for _ in 0..2 { push ports (try recv rx) }
  print "pushed " ports[0].n " " ports[0].name ", " ports[1].n " " ports[1].name "\n"
  let next, last = channel Port 1
  try send next (try recv rx)
  if let p = recv last then show "sent on" p
  let some = Some (try recv rx)
  if let p = some then show "in an option" p
  var p = port tx 1
  p = try recv rx
  show "assigned" p
}
-- The wait for a value ends when the last handle has closed.
fn main = {
  let tx, rx = channel int
  let ports, received = channel Port 6
  for i in 0..6 { try send ports (port (clone tx) (i + 3)) }
  receive received tx
  if recv rx then panic "sent"
  print "closed\n"
}
