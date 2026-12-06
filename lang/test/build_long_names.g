-- expect: ok
-- run: locals 102 10203 304 12
-- run: globals 1 2 3
-- run: functions 2 3 4 true
-- run: fields 1 2 3 variants 3 14
-- run: tasks 21 22
-- run: roots 5 6
-- Names alike in their first 32 bytes are as many names in the emitted C
-- (lang/emit.c tok_cstr) as they are here, one of exactly 32 bytes that the
-- others begin with among them. Two of them were one C name: an inner
-- local, a loop's and an arm's were read for an outer one, and two globals
-- were one variable, with no error. The other kinds did not compile. A
-- local, a parameter and a field may also be longer than the 64 bytes of a
-- definition's name; those here are alike in 64.
type Abcdefghijklmnopqrstuvwxyz012345 = rec x byte
type Abcdefghijklmnopqrstuvwxyz012345a = rec
  abcdefghijklmnopqrstuvwxyz012345 int,
  abcdefghijklmnopqrstuvwxyz012345a int,
  abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz01a int,
  abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz01b Abcdefghijklmnopqrstuvwxyz012345
type Abcdefghijklmnopqrstuvwxyz012345b = enum
  Abcdefghijklmnopqrstuvwxyz012345c abcdefghijklmnopqrstuvwxyz012345a int, abcdefghijklmnopqrstuvwxyz012345b int |
  Abcdefghijklmnopqrstuvwxyz012345d x byte
global abcdefghijklmnopqrstuvwxyz012345 int = 1
global abcdefghijklmnopqrstuvwxyz012345a int = 2
global abcdefghijklmnopqrstuvwxyz012345b int = 3
persist abcdefghijklmnopqrstuvwxyz012345c int
persist abcdefghijklmnopqrstuvwxyz012345d int
fn abcdefghijklmnopqrstuvwxyz012345e n int -> int = n + 1
fn abcdefghijklmnopqrstuvwxyz012345f n int -> int = n + 2
fn abcdefghijklmnopqrstuvwxyz012345g x T -> T = x
fn abcdefghijklmnopqrstuvwxyz012345h n int, out wchan int -> int = { try send out n; n + 20 }
fn abcdefghijklmnopqrstuvwxyz012345i n int, out wchan int -> int = { try send out n; n + 20 }
fn pick n int -> int = {
  let abcdefghijklmnopqrstuvwxyz0123456a = n
  var out = 0
  if n > 0 then {
    let abcdefghijklmnopqrstuvwxyz0123456b = n + 1
    out = abcdefghijklmnopqrstuvwxyz0123456a * 100 + abcdefghijklmnopqrstuvwxyz0123456b
  }
  out
}
fn nest abcdefghijklmnopqrstuvwxyz6789ab int -> int = {
  var out = 0
  for abcdefghijklmnopqrstuvwxyz6789abc in 2..3 {
    let abcdefghijklmnopqrstuvwxyz6789abcd = 3
    out = abcdefghijklmnopqrstuvwxyz6789ab * 10000 + abcdefghijklmnopqrstuvwxyz6789abc * 100 +
      abcdefghijklmnopqrstuvwxyz6789abcd
  }
  out
}
fn arm abcdefghijklmnopqrstuvwxyz0123456a int, v opt int -> int = match v {
  Some abcdefghijklmnopqrstuvwxyz0123456b =>
    abcdefghijklmnopqrstuvwxyz0123456a * 100 + abcdefghijklmnopqrstuvwxyz0123456b
  None => 0
}
fn past abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz01a int,
  abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz01b int -> int =
  abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz01a * 10 +
    abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz01b
fn show v Abcdefghijklmnopqrstuvwxyz012345b -> int = match v {
  Abcdefghijklmnopqrstuvwxyz012345c a b => a + b
  Abcdefghijklmnopqrstuvwxyz012345d x => int x + 10
}
fn main = {
  print "locals " (pick 1) " " (nest 1) " " (arm 3 (Some 4)) " " (past 1 2) "\n"
  print "globals " abcdefghijklmnopqrstuvwxyz012345 " " abcdefghijklmnopqrstuvwxyz012345a
  print " " abcdefghijklmnopqrstuvwxyz012345b "\n"
  print "functions " (abcdefghijklmnopqrstuvwxyz012345e 1) " " (abcdefghijklmnopqrstuvwxyz012345f 1)
  print " " (abcdefghijklmnopqrstuvwxyz012345g 4) " " (abcdefghijklmnopqrstuvwxyz012345g true) "\n"
  let r = Abcdefghijklmnopqrstuvwxyz012345a { 1, 2, 3, Abcdefghijklmnopqrstuvwxyz012345 { 4 } }
  print "fields " r.abcdefghijklmnopqrstuvwxyz012345 " " r.abcdefghijklmnopqrstuvwxyz012345a " "
  print r.abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz01a
  let s = r.abcdefghijklmnopqrstuvwxyz0123456789abcdefghijklmnopqrstuvwxyz01b
  print " variants " (show Abcdefghijklmnopqrstuvwxyz012345c { 1, 2 }) " "
  print (show Abcdefghijklmnopqrstuvwxyz012345d { s.x }) "\n"
  let tx, _ = channel int 2
  let t = spawn coro abcdefghijklmnopqrstuvwxyz012345h 1 (clone tx)
  let u = spawn coro abcdefghijklmnopqrstuvwxyz012345i 2 (clone tx)
  let x, y = await t, u
  print "tasks " (try x) " " (try y) "\n"
  abcdefghijklmnopqrstuvwxyz012345c = 5
  abcdefghijklmnopqrstuvwxyz012345d = 6
  print "roots " abcdefghijklmnopqrstuvwxyz012345c " " abcdefghijklmnopqrstuvwxyz012345d "\n"
  exit 0
}
