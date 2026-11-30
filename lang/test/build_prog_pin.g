-- expect: ok
-- Fold both another program and this program's own hash.
-- run: standalone initializer
global unused int = setup ()
fn setup -> int = { print "standalone initializer\n"; 1 }
fn worker = exit 0
fn main = { let _ = prog worker; let _ = prog main; exit 0 }
