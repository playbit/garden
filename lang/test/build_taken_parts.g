-- expect: ok
-- only: main
-- A record's other fields may be referred to while an option is taken, a
-- function's result may keep what is mapped from it, and a call that keeps
-- nothing of its argument may be stored anywhere.
type Part = rec m opt cap Memory, n int

type Held = rec n int, part Part, port opt wchan int

type Refs = rec n int, name opt view byte

global all arr 2 Refs

fn made s view byte -> Refs = Refs { s.len, None }

fn make -> Held = Held { 1, Part { None, 2 }, None }

fn give v ref Held -> opt cap Memory = {
  let r = ref v
  if r.n == 9 then return None
  { let n = r.n; if n == 1 then r.part.m else None }
}

fn run x T, body (fn T) = body x

fn aside v ref Held = run (ref v.part) { v.port = None; assert it.n == 2 }

fn port v ref Held -> opt wchan int = v.port

fn main = {
  let s = buffer 4 byte
  all[0] = made s
  var v = make ()
  let n = ref v.n
  let p = port v
  let m = give v
  aside v
  if let _ = p then panic "a port"
  if let _ = m then panic "a memory"
  let a = Held { 3, Part { None, 4 }, None }
  let _, rx = channel int 1
  print n " " (select { recv rx _ => a; default => a }).n " " all[0].n "\n"
}
