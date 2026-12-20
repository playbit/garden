-- expect: ok
-- run: returned
-- Neither call receives a destination. The second also owes
-- the checked expression stack a bool on its dead path.
fn erase = { erasebytes (if true then return else return); assert false }
fn random = { let _ = randombytes (loop { return }); assert false }
fn main = { erase (); random (); print "returned\n" }
