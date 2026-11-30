-- A program under a prelude that declares the builtins. A declaration
-- hides nothing and is hidden as a builtin is: nop here is this
-- namespace's, and in lib it is the builtin.

-- This namespace's own nop, which the call in main names.
fn nop -> int = 7

fn main = {
  let start = monotime ()
  let waited = monotime () - start
  write "x"
  assert nop () == 7 && lib.zero () == 0
  let tx, rx = channel int 1
  assert send tx 1
  if let v = recv rx then exit (v + waited / 1ms)
}
