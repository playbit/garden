-- expect: E008 plus:1 Type expected int, got str
-- expect: E008 both:1 Type expected bool, got int
-- expect: E008 negated:1 Type - on str
-- expect: E008 not:1 Type expected bool, got int
-- expect: E008 compared:1 Type expected int, got str
-- expect: E008 joined:1 Type expected bool or opt, got int
-- expect: E008 index:1 Type expected int, got str
-- expect: E008 range:1 Type expected int, got str
-- expect: E009 few:1 Arity two takes 2 arguments, got 1
-- expect: E009 many:1 Arity two takes 2 arguments, got 3
-- expect: E008 wrong:1 Type expected int, got str
-- expect: E009 fields:1 Arity Pair takes 2 fields, got 1
-- expect: E008 field:1 Type no field c in Pair
-- expect: E008 pushed:1 Type push needs a buffer, got ref int
-- expect: E008 element:2 Type expected int, got str
-- expect: E008 message:1 Type expected str, got int
-- expect: E008 shown:1 Type cannot print Shape
-- expect: E007 missing:1 Unresolved nothing (pending)
-- expect: E007 called:1 Unresolved nothing (pending)
-- expect: E007 made:1 Unresolved Nope (pending)
-- expect: E005 typed:0 UnknownType "Nope" is not a type
-- expect: E008 head:1 Type the head of a call is a name
-- expect: E011 sent:1 Generic T is int and str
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
fn main = { }
