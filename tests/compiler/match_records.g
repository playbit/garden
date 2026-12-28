-- run: 1 past fifteen bytes
-- run: 2 short
-- run: 3 past fifteen bytes
-- run: 4 past fifteen bytes
-- run: 5 past fifteen bytes
-- run: 6 past fifteen bytes
-- run: none
-- run: 7 past fifteen bytes
-- run: none
-- run: 8 past fifteen bytes
-- run: none
-- run: 6 past fifteen bytes
-- run: none
-- run: none
-- run: 9 past fifteen bytes
-- run: none
-- run: 10 past fifteen bytes
-- run: 11 short
-- run: 120 beside 120
-- run: 23 and 120
-- run: none
-- run: 1000 past fifteen bytes
-- run: 25
-- run: 1000 beside 1100
-- run: 1000 and 24
-- run: 1100 past fifteen bytes
-- run: 1000 past fifteen bytes
-- run: 1000
-- run: 22 beside 1100
-- run: 1000 and 1100
-- run: none
-- run: 1100 past fifteen bytes
-- run: 1100
-- run: 1200 1200 1300 1200
-- run: 1200 1300 1200 closed
-- run: 1300 1300 1300 1200
-- run: 1200 1300 1300 closed
-- run: 1300 1300 1200 1300
-- run: 1200 1300 1300 closed
-- A match gives a record, or an option of one, that keeps its value in a
-- data stack. It goes to a result, a binding, an argument or a field.
type Row = rec n int, text str
type Kind = enum#u32 Made#0 | Kept#1 | Missing#2
fn row n int -> Row = Row { n, "past fifteen bytes" }
fn plain n int -> Row = match n {
  0 => row 1
  1 => Row { 2, "short" }
  2 => return row 3
  _ => {
    let r = row 4
    r
  }
}

fn kind k Kind -> opt Row = match k {
  Made => Some (row 5)
  Kept => {
    let r = row 6
    Some r
  }
  Missing => None
}

fn nested a int, b int -> opt Row = match a {
  0 => match b {
    0 => Some (row 7)
    _ => None
  }
  1 => if b == 0 then Some (row 8) else None
  _ => kind (if b == 0 then Kept else Missing)
}

fn early n int -> opt Row = {
  if n > 0 then return match n {
    1 => Some (row 9)
    _ => None
  }
  None
}

fn bump r ref Row -> int = {
  r.n = r.n + 100
  r.n
}

fn show r Row = print r.n " " r.text "\n"
fn maybe o opt Row = if let r = o then show r else print "none\n"
fn beside r Row, k int = print r.n " beside " k "\n"
fn pair a Row, b Row = print a.n " and " b.n "\n"

-- A loop ends at the first None, as in a story told step by step.
fn story = {
  var n = 0
  loop {
    if let r = (match n {
      0 => Some (row 10)
      1 => Some Row { 11, "short" }
      _ => None
    }) then show r else break
    n = n + 1
  }
}

-- Reading a field leaves the record that the match named with its handle. The
-- loop over the channel ends when the last handle has closed.
type Link = rec n int, tx wchan int, text str
fn link tx wchan int, n int -> Link = Link { n, tx, "past fifteen bytes" }
fn fields i int, tx wchan int = {
  let a = link (clone tx) 1200
  let b = link (clone tx) 1300
  print (match i { 0 => a; _ => b }).n " "
  print (if i < 2 then match i { 0 => a; _ => b } else b).n " "
  print (match i {
    0 => b
    1 => { b }
    _ => if i > 5 then b else a
  }).n " "
  print (match i { 2 => match a.n { 1200 => b; _ => a }; _ => a }).n "\n"
  try send a.tx a.n
  try send b.tx b.n
  try send (match i { 0 => a; _ => b }).tx (match i { 0 => a; _ => b }).n
}

fn main = {
  for i in 0..4 { show (plain i) }
  for k in 0..3 { maybe (kind (if k == 0 then Made else if k == 1 then Kept else Missing)) }
  for i in 0..3 { for j in 0..2 { maybe (nested i j) } }
  for i in 0..3 { maybe (early i) }
  story ()
  var own = row 20
  for i in 0..3 {
    let kept = match i {
      0 => row 21
      _ => own
    }
    beside (match i {
      0 => own
      1 => kept
      _ => row 22
    }) (bump (ref own))
    pair (match i {
      0 => row 23
      _ => kept
    }) (match i {
      1 => row 24
      _ => own
    })
    let given = match i {
      1 => Some own
      _ => None
    }
    maybe given
    own = match i {
      0 => row 1000
      1 => kept
      _ => own
    }
    show own
    print (match i {
      0 => row 25
      _ => own
    }).n "\n"
  }
  for i in 0..3 {
    let tx, rx = channel int 4
    fields i tx
    for v in rx { print v " " }
    print "closed\n"
  }
}
