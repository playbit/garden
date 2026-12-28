-- expect: ok
-- run: sliced 5 left 1, twice 5 left 1, of a copy 5 left 1
-- run: chosen 5 left 1, nested 5 left 1, matched 5 left 1, sliced after 5 left 1
-- run: to a block's function 5 left 1, sliced 5 left 1, returned early 55 left 1
-- run: before a later operand 13 13 13 left 7
-- run: a field 1 before 7, a tuple's part 1 before 3
-- run: over a slice 1,2, a choice's 1, a copy's 1, left 9 9
-- run: each time 5 5 5 left 1
-- run: out of an option 5 5 5 left 1
-- run: beside a new value 12 310 324 407, a call's result 12
-- run: from an expression 51 left 1, of either form 1 9 1 9
-- run: of records 13, of a fixed record 5 13 left 8, of text AB3, to a task 13
-- The value of a call with a block can lie where the block's caller has it,
-- and an explicit copy of a record is read where the original is. Slicing or
-- choosing such a value, or passing it to another call with a block, must not
-- let a view or a later operand reach the original (docs/lang.md 3, "Data
-- stacks"). build_written_args.g passes such a value whole.
type Row = rec n int, xs buffer int
type Seen = rec s slice int, n int
type Edit = rec w view int, n int
type Fixed = rec n int, xs buffer 4 int
type Text = rec n int, xs buffer byte
fn list n int -> buffer int = {
  var xs = buffer int
  push xs n
  xs
}
fn part r ref Row, f (fn int -> int) -> buffer int = {
  let _ = f 1
  r.xs
}
fn soon n int, r ref Row, f (fn int -> int) -> buffer int = {
  if f n == 1 then return r.xs
  if n == 2 then list 4 else list 3
}
fn set xs view int -> int = {
  xs[0] = 5
  xs[0]
}
fn set_with xs view int, f (fn int -> int) -> int = {
  xs[0] = 5
  f xs[0]
}
fn see xs slice int, n int -> int = xs[0] * 10 + n
fn maybe r ref Row, f (fn int -> int) -> opt buffer int = {
  let _ = f 1
  Some r.xs
}
fn options r ref Row -> opt int = {
  print "out of an option " (set (try maybe r { it })[0..1])
  print " " (set_with (try maybe r { it }) { it })
  print " " (set_with (try maybe r { it })[0..1] { it }) " left " r.xs[0] "\n"
  Some 0
}
fn hit r ref Row -> int = {
  r.xs[0] = 7
  3
}
fn pair r ref Row -> buffer int, int = part (ref r) { it }, hit (ref r)
fn first xs slice int, ys slice int -> int = xs[0] * 10 + ys[0]
fn same xs slice int, f (fn int -> int) -> slice int = {
  let _ = f 1
  xs
}
fn two xs slice int, ys slice int, f (fn int -> int) -> int = {
  let n = f 0
  xs[0] * 100 + ys[0] * 10 + n
}
fn with xs slice int, f (fn int -> int) -> int = {
  let n = f 0
  xs[0] * 100 + n
}
fn edit e Edit, n int -> int = {
  e.w[0] = 5
  e.w[0] * 10 + n
}
fn direct r ref Row -> int = edit Edit { (part r { it })[0..1], 2 } 1
-- What an inlined call borrows stays until its result has been read, and no
-- later value takes the same stack.
fn beside r ref Row = {
  print "beside a new value " (first (same (part r { it }) { it }) (list 2))
  print " " (two (list 3) (copy r).xs { it })
  print " " (two (list 3) (list 2) {
    let ys = list 4
    ys[0] + it
  })
  print " " (with (list 4) {
    let ys = list 7
    ys[0]
  })
  print ", a call's result " (first (same (part r { it })[0..1] { it }) (same (list 2) { it })) "\n"
}
global seens buffer Seen
fn all f (fn int -> int) -> buffer Seen = {
  let _ = f 1
  seens
}
fn replace -> int = {
  seens = buffer Seen
  push seens Seen { (list 8)[0..1], 2 }
  3
}
fn fixed r ref Fixed, f (fn int -> int) -> Fixed = {
  let _ = f 1
  copy r
}
fn grow r ref Fixed -> int = {
  r.xs[0] = 8
  3
}
fn text r ref Text, f (fn int -> int) -> buffer byte = {
  let _ = f 1
  r.xs
}
fn shout r ref Text -> int = {
  r.xs[0] = 90
  3
}
fn later r Row, n int, tx wchan int = { try send tx (r.xs[0] * 10 + n) }
fn others r ref Row = {
  push seens Seen { (list 1)[0..1], 1 }
  print "of records " (see (all { it })[0].s (replace ()))
  var q = Fixed { 1, buffer 4 int }
  push q.xs 1
  print ", of a fixed record " (set (fixed (ref q) { it }).xs[0..1])
  print " " (see (fixed (ref q) { it }).xs (grow (ref q))) " left " q.xs[0]
  var t = Text { 1, buffer byte }
  push t.xs 65
  push t.xs 66
  print ", of text " (text (ref t) { it }) (shout (ref t))
  let tx, rx = channel int 1
  let task = spawn coro later (copy r) (hit r) tx
  let _ = await task
  if let n = recv rx then print ", to a task " n "\n"
}
fn main = {
  var r = Row { 1, list 1 }
  let c = r.n > 0
  print "sliced " (set (part (ref r) { it })[0..1]) " left " r.xs[0]
  print ", twice " (set (part (ref r) { it })[0..1][0..1]) " left " r.xs[0]
  print ", of a copy " (set (copy ref r).xs[0..1]) " left " r.xs[0] "\n"
  print "chosen " (set (if c then part (ref r) { it } else list 3)) " left " r.xs[0]
  print ", nested " (set (if !c then list 2 else if c then part (ref r) {
    it
  } else list 3)) " left " r.xs[0]
  print ", matched " (set (match r.n {
    1 => part (ref r) { it }
    _ => list 3
  })) " left " r.xs[0]
  print ", sliced after " (set (if c then part (ref r) {
    it
  } else list 3)[0..1]) " left " r.xs[0] "\n"
  print "to a block's function " (set_with (part (ref r) { it }) { it }) " left " r.xs[0]
  print ", sliced " (set_with (part (ref r) { it })[0..1] { it }) " left " r.xs[0]
  print ", returned early " (set_with (soon 1 (ref r) {
    it
  }) {
    it
  }) (set (soon 2 (ref r) {
    it
  })[0..1]) " left " r.xs[0] "\n"
  print "before a later operand " (see (part (ref r) { it })[0..1] (hit (ref r)))
  r.xs[0] = 1
  print " " (see (copy ref r).xs (hit (ref r)))
  r.xs[0] = 1
  print " " (see (if c then part (ref r) { it } else list 3) (hit (ref r))) " left " r.xs[0] "\n"
  r.xs[0] = 1
  let seen = Seen { (part (ref r) { it })[0..1], hit (ref r) }
  print "a field " seen.s[0] " before " r.xs[0]
  r.xs[0] = 1
  let first, last = pair (ref r)
  print ", a tuple's part " first[0] " before " last "\n"
  r.xs[0] = 1
  push r.xs 2
  print "over a slice "
  for x in (part (ref r) {
    it
  })[0..2] {
    r.xs[1] = 9
    print x ","
  }
  print " a choice's "
  for x in if c then (part (ref r) {
    it
  })[0..1] else r.xs[0..1] {
    r.xs[0] = 9
    print x ","
  }
  r.xs[0] = 1
  print " a copy's "
  for x in (copy ref r).xs[0..1] {
    r.xs[0] = 9
    print x ","
  }
  print " left " r.xs[0] " " r.xs[1] "\n"
  r.xs[0] = 1
  print "each time"
  for _ in 0..3 { print " " (set (part (ref r) { it })[0..1]) }
  print " left " r.xs[0] "\n"
  let _ = options (ref r)
  beside (ref r)
  print "from an expression " (direct (ref r)) " left " r.xs[0] ", of either form"
  let both = r.xs[0..1]
  for x in if c then part (ref r) ({ it }) else both { print " " x }
  for x in if !c then both else part (ref r) ({ it }) { print " " x }
  print "\n"
  others (ref r)
}
