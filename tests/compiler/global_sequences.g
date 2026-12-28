-- run: 8 2 0 367 2
-- run: 8 5 5
-- run: 3 5 8
-- run: 3 7 12
-- run: 44 1 8
-- run: 3 6
-- run: 2 5 9
-- run: 16 97 77
-- run: 3 xyz
-- run: 3 5 7
-- run: 199 2607099 19900 5
-- run: 1 2 16
-- run: inside 0 0
-- run: inside abcd
-- run: 16
-- A global can hold an array of any length on a data stack of its own. An
-- assignment replaces the whole array, from any function, task or cell.
type P = rec a int, b arr 3 byte
global cache arr byte = start ()
fn start -> arr byte = encode (1234567 + nums.len)
global nums arr int = list ()
fn list -> arr int = { var b = buffer int; push b 4; push b 5; copy b[0..2] }
global rows arr P
global count int
fn row i int -> arr byte = if cache.len == 0 then encode i else copy cache[i*2..i*2+2]
fn sum -> int = { var n = 0; for b in cache { n = n + int b }; n }
fn change n int = { cache = encode n }
fn each body (fn int) = { for i in 0..3 { body i } }
fn later n int = { yield (); cache = encode (n * 3); count = count + cache.len }
fn main = {
  print cache.len " " nums.len " " rows.len " " (sum ()) " " (row 3).len "\n"
  cache = encode 5
  let copied = copy cache[0..cache.len]
  print cache.len " " (sum ()) " " (row 0)[0] "\n"
  cache = copy cache[0..3]
  print cache.len " " cache[0] " " copied.len "\n"
  cache[1] = 7
  print cache.len " " cache[1] " " (sum ()) "\n"
  change 300
  print cache[0] " " cache[1] " " cache.len "\n"
  var b = buffer int
  each { i => push b (i * i + nums.len) }
  nums = copy b[0..b.len]
  print nums.len " " nums[2] "\n"
  var r = buffer P
  push r P { 4, arr 3 byte }
  push r P { 5, arr 3 byte }
  rows = copy r[0..2]
  rows[1].b[2] = 9
  print rows.len " " rows[1].a " " (int rows[1].b[2]) "\n"
  let live = encode 77
  let t = spawn coro later 9
  let u = spawn coro later 10
  let _ = await t
  cache = copy "abc"
  let _ = await u
  print count " " cache[0] " " live[0] "\n"
  cache = copy "xyz"
  print cache.len " " cache "\n"
  second ()
}
type Entry = rec a int, b arr 3 byte
global entries arr Entry
global other arr byte
global seen int
fn build n int -> arr Entry = {
  var b = buffer Entry
  for i in 0..n { push b Entry { i * i, arr 3 byte } }
  copy b[0..b.len]
}
fn early n int -> int = {
  other = encode (if n == 1 then return 1 else n)
  if n == 2 then return 2 else other = encode Entry { n, arr 3 byte }
  other.len
}
fn total -> int = { var n = 0; for r in entries { n = n + r.a }; n }
fn second = {
  entries = build 3
  entries[2].b[1] = 7
  print entries.len " " (total ()) " " entries[2].b[1] "\n"
  let live = encode 5
  for i in 0..200 { entries = build i; seen = seen + entries.len }
  print entries.len " " (total ()) " " seen " " live[0] "\n"
  print (early 1) " " (early 2) " " (early 3) "\n"
  let child = try spawn cell inside 6
  let _ = await child
  print other.len "\n"
}
fn inside n int = {
  print "inside " entries.len " " other.len "\n"
  other = copy "abcdef"[0..n - 2]
  print "inside " other "\n"
}
