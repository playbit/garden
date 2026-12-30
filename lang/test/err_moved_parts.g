-- expect: E027 assigned:1 Moved all.held is part of all
-- expect: E027 passed:1 Moved all.held is part of all
-- expect: E027 argued:1 Moved o.c is part of o, which is no var
-- expect: E027 element:1 Moved o.items[] is part of o
-- expect: E027 given:1 Moved o.held is part of o
-- expect: E027 returned:1 Moved o.held is part of o
-- expect: E027 built:1 Moved o.held is part of o
-- expect: E027 pushed:1 Moved o.held is part of o
-- expect: E027 through:1 Moved o.held is part of o
-- expect: E027 bound:1 Moved o.held is part of o
-- expect: E027 moved:2 Moved o moved at moved:1
-- A handle leaves a part only where the part can be left empty: an option of
-- a var, or one that a reference reaches. That holds wherever a value goes.
type Held = rec n int, c opt wchan int
type Outer = rec n int, items arr 2 Held, c opt wchan int, held Held
fn take x opt wchan int = { }
fn keep x Held = { }
global all Outer
global one Held
fn assigned = { one = all.held }
fn passed = keep all.held
fn argued o Outer = take o.c
fn element o Outer = keep o.items[0]
fn given o Outer -> Held = o.held
fn returned o Outer -> Held = { return o.held }
fn built o Outer -> Outer = Outer { 1, arr 2 Held, None, o.held }
fn pushed o Outer, b ref buffer Held = push b o.held
fn through o ref Outer = { one = o.held }
fn bound o Outer = {
  let h = o.held
  print h.n
}
fn moved o Outer = {
  let first = o
  let second = o
  print (first.n + second.n)
}
fn allowed o ref Outer = {
  var mine = Outer { }
  take mine.c
  take o.c
  take o.items[1].c
}
fn main = { }
