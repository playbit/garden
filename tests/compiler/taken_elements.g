-- run: 5 gone gone 6
-- run: port 7 none port 8 none none truefalsefalse
-- run: 7 9 closed
-- A function can move an element out through a reference to the array and
-- give it as its result. The array keeps None there.
type Port = rec tx opt wchan int, n int
global ports arr 3 opt wchan int
global rows arr 3 opt Port
fn take i int -> opt wchan int = {
  let t = ref ports
  t[i]
}
fn from_ref t ref arr 3 opt wchan int, i int -> opt wchan int = t[i]
fn back i int -> opt Port = {
  if i > 2 then return None
  let t = ref rows
  let live = encode i
  if live[0] == 9 then panic "no"
  return t[i]
}
fn maybe i int, b bool -> opt wchan int = {
  let t = ref ports
  if b then t[i] else None
}
fn call body (fn -> opt wchan int) -> bool = if let _ = body () then true else false
fn show o opt Port = if let p = o then {
  var q = p
  print "port " q.n " "
  if let tx = q.tx then try send tx q.n
} else print "none "
fn main = {
  let tx, rx = channel int 4
  ports[1] = Some (clone tx)
  if let p = take 1 then try send p 5
  print (try recv rx) " "
  if let _ = take 1 then print "again " else print "gone "
  ports[2] = Some (clone tx)
  if let p = from_ref (ref ports) 2 then try send p 6
  if let _ = from_ref (ref ports) 2 then print "again " else print "gone "
  print (try recv rx) "\n"
  rows[0] = Some Port { Some (clone tx), 7 }
  rows[2] = Some Port { None, 8 }
  show (back 0)
  show (back 0)
  show (back 2)
  show (back 2)
  show (back 5)
  ports[0] = Some (clone tx)
  print (call { take 0 }) (call { take 0 }) (call { None }) "\n"
  ports[0] = Some (clone tx)
  if let _ = maybe 0 false then print "wrong"
  if let p = maybe 0 true then try send p 9
  if let _ = maybe 0 true then print "wrong"
  drop tx
  for n in rx { print n " " }
  print "closed\n"
}
