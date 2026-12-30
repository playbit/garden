-- expect: E007 lost:0 Unresolved away.Thing (final)
-- Ordinary mistakes, one to a function, each said in the same words by
-- both checkers.
type Pair = rec a int, b str
type Shape = enum Circle r int | Dot
fn two a int, b int -> int = a + b
fn plus x int = print (x + "a")
fn both x int = print (x && true)
fn negated s str = print (-s)
fn not x int = print (!x)
fn compared x int = print (x < "a")
fn joined x int = if x then print 1
fn index xs view int = print xs["a"]
fn range = { for i in 0.."a" { print i } }
fn few = print (two 1)
fn many = print (two 1 2 3)
fn wrong = print (two 1 "a")
fn fields = { let p = Pair { 1 }; print p.a; }
fn field p Pair = print p.c
fn pushed xs ref int = push xs 1
fn element = { var xs = buffer int; push xs "a"; }
fn message = { panic 1 }
fn shown s Shape = print s
fn missing = print nothing
fn called = nothing 1
fn made = { let n = Nope { 1 }; print n.a; }
fn typed x Nope = { }
fn head p Pair = p.a 1
fn sent w wchan int = { let _ = send w "a"; }
fn behind = print (away.there 1) far.off
fn lost x away.Thing = { }
fn main = { }
