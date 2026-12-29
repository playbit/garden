-- run: kit 8192 extra none 4096 65536 9 5
-- run: 33
-- run: back 4096
-- run: kit none extra 131072 4096 4096 8 6
-- run: 34
-- run: closed
-- run: no mail
-- run: no mail dropped
-- run: gone
-- A record that starts a cell can hold Memory, a Mailbox, a Space or a cell
-- beside its channel ends. The child checks the kind of each.
type Kit = rec space opt cap Memory, tx wchan int, n int, extra opt cap Memory, name arr 4 byte
type Pair = rec m cap Memory, rx rchan int, back opt wchan cap Memory
type Box = rec mail opt cap Mailbox, kids opt cell
fn worker k Kit, m cap Memory, p Pair, n int = {
  var kit = k
  if let s = kit.space then { print "kit " (memsize s) " "; kit.space = Some s } else print "kit none "
  if let s = kit.extra then print "extra " (memsize s) " " else print "extra none "
  print (memsize m) " " (memsize p.m) " " n " " kit.n "\n"
  try send kit.tx (try recv p.rx)
  var q = p
  if let b = q.back then try send b m
}
fn boxed a Box = {
  var b = a
  if let _ = b.mail then print "mail" else print "no mail"
  if let c = b.kids then { drop c; print " dropped" }
  print "\n"
}
fn waits rx rchan int, tx wchan int = {
  let _ = recv rx
  print "wrong\n"
}
fn main = {
  let tx, rx = channel int 1
  let ask, asked = channel int 1
  let back, given = channel cap Memory 1
  let m = try memcreate 4096
  let c = try spawn cell worker (Kit { Some (try memcreate 8192), clone tx, 5, None, arr 4 byte }) m (Pair { (try memcreate 65536), asked, Some back }) 9
  try send ask 33
  print (try recv rx) "\n"
  let r = try recv given
  print "back " (memsize r) "\n"
  let _ = await c
  let ask2, asked2 = channel int 1
  let d = try spawn cell worker (Kit { None, tx, 6, Some (try memcreate 131072), arr 4 byte }) r (Pair { (try memcreate 4096), asked2, None }) 8
  try send ask2 34
  print (try recv rx) "\n"
  let _ = await d
  if let v = recv rx then print "open " v "\n" else print "closed\n"
  let e = try spawn cell boxed Box { None, None }
  let _ = await e
  let hold, held = channel int 1
  let tells, told = channel int 1
  let f = try spawn cell boxed Box { None, Some (try spawn cell waits held tells) }
  let _ = await f
  -- The dropped cell stops on its own time. Its end of the channel closes then.
  if let v = recv told then print "told " v "\n" else print "gone\n"
  drop hold
}
