-- A field that holds a slice is built after the other operands of its
-- construction, in the place it will have (docs/lang.md 2, "The order of
-- evaluation"). An assignment does the same and closes what it replaces once.
-- run: new count 2 part 1 text 3, sum 6
-- run: named count 2 part 3 part 1, sum 6
-- run: nested count 2 count 4 part 1 text 5, sum 7
-- run: assigned count 2 part 1 part 3, sum 6
-- run: global count 2 part 1 part 3 part 4, read 3 2 4
-- run: field count 2 part 1, sum 9
-- run: left count 2 part 1, sum 0
-- run: replaced closed closed, kept open
-- run: abandoned closed, taken closed
-- run: chosen part 1 text 1, tried 4 text 4, left 0
type Part = rec n int, name str
type Pair = rec a Part, n int, b Part
type Outer = rec pair Pair, n int
global saved Pair
type Own = rec n int, name str, tx wchan int
type Owners = rec a Own, b Own

fn part n int -> Part = {
  print " part " n
  var bytes = buffer 8 byte
  push bytes (byte (n + 48))
  Part { n, bytes }
}
fn count n int -> int = {
  print " count " n
  n
}
fn sum p Pair -> int = {
  assert p.a.name[0] == byte (p.a.n + 48)
  p.a.n + p.n + p.b.n
}
fn leaves leave bool -> int = {
  let p = Pair { part 1, count 2, (if leave then return 0 else part 3) }
  sum p
}
fn state rx rchan int -> str = select {
  recv rx m => if let _ = m then "sent" else "closed"
  default => "open"
}
fn replaced = {
  let a, was_a = channel int 1
  let b, was_b = channel int 1
  let c, is_c = channel int 1
  let d, _ = channel int 1
  var both = Owners { (Own { 1, "a", a }), (Own { 2, "b", b }) }
  both = Owners { (Own { 3, "c", c }), (Own { 4, "d", d }) }
  print "replaced " (state was_a) " " (state was_b) ", kept " (state is_c) "\n"
  assert both.a.n == 3 && both.b.name[0] == 100
}

-- The owner an abandoned replacement had taken closes once.
fn abandons a wchan int, b wchan int, c wchan int, leave bool -> int = {
  var both = Owners { (Own { 1, "a", a }), (Own { 2, "b", b }) }
  let own = Own { 3, "c", c }
  both = Owners { own, (Own { (if leave then return 0 else 4), "d", (try spare ()) }) }
  both.a.n
}
fn spare -> opt wchan int = {
  let tx, _ = channel int 1
  Some tx
}

-- The later operand stores in the option that the field's choice reads.
type Held = rec part Part, n int
fn store held ref opt Part, part opt Part -> int = {
  yield ()
  held = part
  2
}
fn chosen -> Held = {
  var held = Some (Part { 3, "3" })
  Held { (if let p = held then p else part 1), (store (ref held) None) }
}
fn tried -> Held = {
  var held = Some (Part { 3, "3" })
  Held { (try held), (store (ref held) (Some (Part { 4, "4" }))) }
}
fn leaves_chosen -> int = {
  var held = Some (Part { 3, "3" })
  let made = Held { (if let p = held then p else return 0), (store (ref held) None) }
  made.part.n
}

fn main = {
  print "new"
  let made = Pair { part 1, count 2, (Part { 3, "3" }) }
  print " text 3, sum " (sum made) "\n"
  print "named"
  let named = Pair { b = part 3, a = part 1, n = count 2 }
  print ", sum " (sum named) "\n"
  print "nested"
  let outer = Outer { (Pair { part 1, count 4, (Part { 5, "5" }) }), count 2 }
  print " text 5, sum " (outer.pair.a.n + outer.n + outer.pair.n) "\n"
  print "assigned"
  var pair = Pair { }
  pair = Pair { part 1, count 2, part 3 }
  print ", sum " (sum pair) "\n"
  print "global"
  saved = Pair { part 1, count 2, part 3 }
  let kept = part 4
  saved = Pair { saved.b, saved.a.n + 1, kept }
  assert saved.a.name[0] == 51 && saved.b.name[0] == 52
  print ", read " saved.a.n " " saved.n " " saved.b.n "\n"
  print "field"
  var held = Outer { pair, 6 }
  held.pair = Pair { part 1, count 2, (Part { 0, "0" }) }
  print ", sum " (sum held.pair + held.n) "\n"
  print "left"
  print ", sum " (leaves true) "\n"
  replaced ()
  let a, was_a = channel int 1
  let b, _ = channel int 1
  let c, was_c = channel int 1
  assert abandons a b c true == 0
  print "abandoned " (state was_a) ", taken " (state was_c) "\n"
  print "chosen"
  let one = chosen ()
  print " text " (one.part.name[0] - 48)
  let two = tried ()
  print ", tried " two.part.n " text " (two.part.name[0] - 48) ", left " (leaves_chosen ()) "\n"
}
