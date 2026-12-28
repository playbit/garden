-- run: moves closed open open closed
-- run: loops open closed open open open closed
-- run: itself open closed 0 1 closed closed open none open closed
-- run: references closed closed open closed closed open open closed
-- run: suspended slow 8 closed closed open77 closed open775
-- run: records4 open5 closed open7 closed open closed open job 1 job 2
-- run: blocks open open open closed closed open7 closed open closed open closed open3
-- run: results open closed closed closed open closed open closed closed
-- run: maps 4 5 4 9 6 7
-- run: leaves1 closed closed open2 closed closed open3 closed
-- run: 4 closed open
-- run:  open
-- An assignment replaces a whole array of owners. The new value is complete
-- before the old elements are dropped, and each of those is dropped once: a
-- channel closes when its last sender is gone, and stays open until then.
global readers arr 8 opt rchan int
fn end i int -> wchan int = {
  let tx, rx = channel int 2
  readers[i] = Some rx
  tx
}
fn shut i int -> str = {
  let r = ref readers
  var out = " none"
  if let rx = r[i] then {
    out = " open"
    select {
      recv rx v => out = if let _ = v then " value" else " closed"
      default => { }
    }
    r[i] = Some rx
  }
  out
}
type Ports = arr 3 opt wchan int
fn row tx wchan int -> Ports = {
  var a = arr 3 opt wchan int
  a[1] = Some tx
  a
}
global g Ports

fn moves = {
  var a = arr 3 opt wchan int
  a[0] = Some (end 1)
  var b = arr 3 opt wchan int
  b[2] = Some (end 2)
  a = b
  print (shut 1) (shut 2)
  g = a
  print (shut 2)
  g = arr 3 opt wchan int
  print (shut 2) "\n"
}

fn loops = {
  for i in 0..3 {
    var a = arr 3 opt wchan int
    a[0] = Some (end i)
    print (shut i)
    if i == 1 then { g = a } else { a = arr 3 opt wchan int }
    print (shut i)
  }
  print "\n"
}

fn itself = {
  var a = row (end 1)
  print (shut 1)
  if g.len == 3 then { a = arr 3 opt wchan int } else { a = row (end 7) }
  print (shut 1)
  for i in 0..5 {
    if i == 1 then { a = row (end i) }
    if i == 2 then { a = row (end i); continue }
    if i == 3 then break
    print " " i
  }
  print (shut 0) (shut 1) (shut 2) (shut 3)
  g = a
  print (shut 2)
  g = arr 3 opt wchan int
  print (shut 2) "\n"
}

fn reset r ref Ports, i int = {
  r = row (end i)
  print (shut 1)
  r = { let n = i + 1; let _ = n; let b = row (end 3); b }
  print (shut i) (shut 3)
}
fn references = {
  g[1] = Some (end 1)
  reset (ref g) 2
  var a = row (end 1)
  reset (ref a) 2
  print (shut 3)
  let r = ref a
  r = arr 3 opt wchan int
  print (shut 3)
  if let _ = a[1] then print "x"
  print "\n"
}

global turns int
fn put i int = { yield (); g = row (end i); turns = turns + 1 }
fn slow i int -> Ports = {
  let a = row (end i)
  let live = encode i
  while turns < 1 { yield () }
  print " slow " live.len
  a
}
fn suspended = {
  g = row (end 1)
  let t = spawn coro put 2
  let live = encode 77
  g = slow 3
  let _ = await t
  print (shut 1) (shut 2) (shut 3) live[0]
  let tail = encode 5
  g = { let b = row (end 4); let v = encode 6; if v[0] == 0 then return; b }
  print (shut 3) (shut 4) live[0] tail[0] "\n"
}

type Row = rec n int, tx opt wchan int, m opt cap Memory
type Rows = arr 4 Row
global rows Rows
global jobs arr 2 opt task int
fn job n int -> int = { yield (); print " job " n; n }
fn build i int -> Rows = {
  var r = arr 4 Row
  for k in 0..4 { r[k] = Row { k + i, (if k == 2 then Some (end i) else None), Some (try memcreate 4096) } }
  r
}
fn records = {
  rows = build 1
  print rows[3].n (shut 1)
  rows = build 2
  print rows[3].n (shut 1) (shut 2)
  var local = build 3
  local = { let b = rows_of 4; b }
  print local[3].n (shut 3) (shut 4)
  rows = local
  print (shut 2) (shut 4)
  jobs[0] = Some (spawn coro job 1)
  yield ()
  jobs = arr 2 opt task int
  jobs[1] = Some (spawn coro job 2)
  yield ()
  yield ()
  print "\n"
}
fn rows_of i int -> Rows = build i

fn each body (fn int) = { for i in 0..3 { body i } }
fn with body (fn -> int) -> int = body ()
fn blocks = { let _ = arms () }
fn arms -> int = {
  var a = arr 3 opt wchan int
  each { i =>
    a = row (end i)
    print (shut i)
  }
  print (shut 0) (shut 1) (shut 2)
  let n = with {
    a = { let c = row (end 4); if g.len == 2 then return 0; c }
    7
  }
  print n (shut 2) (shut 4)
  a = match n { 7 => { let c = row (end 5); c }; 8 => return 1; _ => row (end 6) }
  print (shut 4) (shut 5)
  a = if n == 7 then { let d = row (end 6); d } else { panic "no" }
  print (shut 5) (shut 6) a.len "\n"
  if let _ = a[1] then 1 else 2
}

fn give n int -> Ports = {
  let a = row (end n)
  let b = row (end (n + 1))
  if n == 1 then a else if n == 3 then { let c = row (end 7); if n == 4 then return c; b } else return row (end 0)
}
fn results = {
  g = give 1
  print (shut 1) (shut 2)
  g = give 3
  print (shut 1) (shut 3) (shut 4)
  g = give 5
  print (shut 3) (shut 0) (shut 5) (shut 6) "\n"
}

fn child n int = {
  g = row (end 1)
  g = row (end 2)
  print n (shut 1) (shut 2) "\n"
}
fn early n int -> int = {
  var a = row (end 1)
  a = if n == 1 then return 1 else row (end 2)
  print (shut 1) (shut 2)
  a = { if n == 2 then return 2; row (end 3) }
  if let _ = a[1] then 3 else 4
}
fn leaves = {
  print (early 1) (shut 1)
  print (early 2) (shut 2)
  print (early 3) (shut 3) "\n"
  g = row (end 5)
  let c = try spawn cell child 4
  let _ = await c
  print (shut 5) "\n"
}

-- A map ends before its memory is replaced. The reference that names the place
-- can live on, and so can a map of another field.
type Page = rec memory opt cap Memory, size int
type Held = rec memory cap Memory, page Page
global pages arr 2 Page

fn filled n int -> cap Memory = {
  let m = try memcreate 4096
  let v = try map int m
  v[0] = n
  m
}
fn bump i int -> int = {
  let p = ref pages[i]
  let held = p.memory
  let m = try held
  let n = {
    let v = try map int m
    v[0] = v[0] + 1
    v[0]
  }
  p.memory = Some m
  p.size = p.size + 1
  n
}
fn maps = {
  pages[1].memory = Some (filled 3)
  print " " (bump 1) " " (bump 1)
  var a = arr 2 opt cap Memory
  a[0] = Some (filled 1)
  let own = filled 9
  let v = try map int own
  a = arr 2 opt cap Memory
  pages[1] = Page { Some (filled 3), 0 }
  print " " (bump 1) " " v[0]
  let all = ref a
  all[1] = Some (filled 6)
  let last = try all[1]
  let w = try map int last
  var held = Held { filled 7, Page { None, 0 } }
  let x = try map int held.memory
  held.page.memory = Some (filled 5)
  print " " w[0] " " x[0] "\n"
}

fn main = {
  print "moves"
  moves ()
  print "loops"
  loops ()
  print "itself"
  itself ()
  print "references"
  references ()
  print "suspended"
  suspended ()
  print "records"
  records ()
  print "blocks"
  blocks ()
  print "results"
  results ()
  print "maps"
  maps ()
  print "leaves"
  leaves ()
}
