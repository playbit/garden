-- expect: ok
-- run: 2 2.5 101 13 6 8 12 7
-- Names (lang.md 2, "Lexical"): underscores and capitals in a function, a
-- parameter, a field, a global, locals and units, two of which begin with
-- a keyword. totalCount and totalcount are two locals. The emitted C
-- numbers names that can end in a number too: same_2 and same_I2 are not
-- the second instance of same, and in main, whose locals are its coroutine
-- frame's fields, a_2 is not its third a.
const in_total int = 4
const inTotal int = 6
type Pair = rec first_one int, secondOne int
global call_count int = 0
fn same x T -> T = x
fn same_2 theValue int -> int = {
  call_count = call_count + 1
  theValue + 100
}
fn same_I2 x int -> int = x
fn relay_one ch rchan int -> opt int = recv ch
fn main = {
  let tx, rx = channel int 1
  let t = spawn coro relay_one rx
  try send tx 6
  let a_2 = 10
  var totalCount = a_2
  let totalcount = 7
  { let a = 1; totalCount = totalCount + a }
  { let a = 1; totalCount = totalCount + a }
  { let a = 1; totalCount = totalCount + a }
  let p = Pair { first_one = same_2 call_count + 1, secondOne = totalCount }
  let r = try await t
  print (same 2) " " (same 2.5) " " p.first_one " " p.secondOne " " (try r) " " 2in_total " "
  print (same_I2 2inTotal) " " totalcount "\n"
  exit 0
}
