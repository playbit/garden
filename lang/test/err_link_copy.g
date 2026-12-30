-- expect: E023 stored:1 Link the value is a copy of opt link int, which holds links
-- expect: E023 nested:1 Link the value is a copy of opt link int, which holds links
-- expect: E023 matched:1 Link the value is a copy of opt link int, which holds links
-- expect: E023 result:1 Link the result is a copy of opt link int, which holds links
-- expect: E023 several:1 Link a link into h is stored in a
-- expect: E023 several:1 Link a link into h is stored in b
-- A link read out beside None is a copy of the link, which points nowhere
-- from where it is stored. Two results that hold a link are each told.
type Node = rec v int, next opt link int
global g Node
global h Node
fn cond -> bool = true
fn see x T = 0
fn stored = { g = Node { 1, if cond () then g.next else None } }
fn nested = { g = Node { 1, if cond () then (if cond () then g.next else ref g.v) else None } }
fn matched = { g = Node { 1, match 1 { 1 => None; _ => g.next } } }
fn result -> opt link int = if cond () then g.next else None
fn several = {
  let a, b = { Node { 1, ref h.v }, 1 }
  see a; see b
}
fn main = { stored (); nested (); matched (); let _ = result (); several () }
