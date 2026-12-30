-- expect: E027 again:3 Moved e moved at again:2
-- expect: E027 part:1 Moved l.port is part of l, which is no var
-- expect: E027 blank:1 Moved l.port is part of l, which is no var
-- expect: E027 shared:1 Moved kept.m is part of kept
-- expect: E022 under:3 Shrunk v.m under r
-- expect: E022 nested:4 Shrunk r.m under q
-- expect: E022 beside:2 Shrunk v.m under a reference into it held elsewhere
-- expect: E022 block:2 Shrunk v.m under a reference into it held elsewhere
-- expect: E022 global_block:2 Shrunk kept in a block, which the function it is given to does not see
-- expect: E027 parameter:1 Moved it.m is part of it, which is no var
-- expect: E022 whole:3 Shrunk v under t
-- expect: E022 emptied:3 Shrunk v under r
-- expect: E021 own_view:1 RootEscapes it -> the block's result
-- expect: E027 selected:3 Moved v moved at selected:2
-- What takes an option out of a part leaves None there. So it is a move, and
-- where the option can hold a mapping, no reference to the part may be live.
type Held = rec n int, m opt cap Memory

type Outer = rec n int, held Held, port opt wchan int

type Refs = rec n int, name opt view byte

fn make -> Held = Held { 1, None }

fn outer -> Outer = Outer { 1, make (), None }

fn use_it x T = 0

fn both x T, y U = 0

fn given x T, body (fn T -> U) = use_it (body x)

fn run body (fn -> T) = use_it (body ())

fn view_of x view Refs -> view Refs = x

global kept Held

global names arr 2 Refs

-- An arm that binds the handle takes the value.
fn again tx wchan int = {
  let e = Some tx
  match e { Some c => use_it c; None => use_it 1 }
  match e { Some c => use_it c; None => use_it 2 }
}

fn part l Outer = match l.port { Some y => use_it y; None => use_it 2 }

fn blank l Outer = match l.port { Some _ => use_it 1; None => use_it 2 }

fn shared = match kept.m { Some y => use_it y; None => use_it 2 }

fn under = {
  var v = make ()
  let r = ref v
  let y = v.m
  both r y
}

fn nested = {
  var v = outer ()
  let r = ref v.held
  let q = ref v.held
  let y = r.m
  both q y
}

fn beside = {
  var v = make ()
  both (ref v.n) v.m
}

fn block = {
  var v = make ()
  given (ref v) { let _ = it; v.m }
}

fn global_block = {
  let r = ref kept
  run { r.m }
}

fn parameter v ref Held = given v { it.m }

fn whole = {
  var v = make ()
  let t = ref v
  let y = { let n = t.n; if n == 1 then v else make () }
  both t y
}

-- What give returns keeps its mapping. Its caller loses it all the same.
fn give x ref Held -> opt cap Memory = x.m

fn emptied = {
  var v = make ()
  let r = ref v
  let y = give (ref v)
  both r y
}

fn own_view = given names { view_of it }

fn selected tx rchan int = {
  let v = make ()
  use_it v
  let y = select { recv tx _ => v.n; default => 1 }
  use_it y
}

fn main = { }
