-- run: choose 5 532 5
-- run: choose 32 3405 6
-- run: choose 8 2 7
-- run: arms 5 32 8 9 13 370
-- run: owned 6 6 3
-- run: leaves 1 -3 18 32004
-- run: sizes 8 32 32 40
-- run: waits 8 2 24 5 3
-- The arms of a branch can encode their values straight into the array that
-- the branch gives, beside arms that copy, call, name or never return.
type Key = rec a arr 16 byte, b arr 16 byte
type Port = rec tx opt wchan int, name str

fn digest i int -> arr byte = if i == 0 then encode i else encode (sha256 "x")
fn choose n int, local arr byte -> int = {
  let id = if n == 0 then local else if n == 1 then encode (sha256 local) else encode n
  let again = encode (n + 5)
  var sum = 0
  for b in id { sum = sum + int b }
  print "choose " id.len " " sum " " again[0] "\n"
  id.len
}
fn stop n int -> arr byte = {
  let live = encode 9
  let id = if n == 0 then return live else if n == 1 then panic "no" else encode (n + int live[0])
  id
}
fn each n int, body (fn int) = { for i in 0..n { body i } }
fn inside n int -> int = {
  let kept = encode n
  var total = 0
  each 4 { i =>
    let a = encode i
    let id = if i == 2 then return total + 100 * int kept[0] from inside else if i % 2 == 0 then encode (i + 60) else {
      let t = encode (i + 7)
      encode (int t[0] + 1)
    }
    total = total + int id[0] + int a[0]
  }
  total
}
fn owned port Port, n int -> int = {
  var p = port
  let id = if let tx = p.tx then {
    try send tx (n + 1)
    encode (n + 1)
  } else encode p.name.len
  int id[0]
}
fn never n int -> int = {
  let id = if n < 5 then encode (if n > 2 then return -n else n) else encode (n * 2)
  int id[0]
}
fn word -> arr byte = copy "z"
fn loops -> int = {
  var sum = 0
  for i in 0..200 {
    let id = if i % 3 == 0 then word () else encode i
    if i == 100 then continue
    let more = if i > 150 then break else if i == 7 then { continue } else encode sum
    sum = sum + int id[0] + int more[0]
  }
  sum
}
fn slow n int -> int = {
  yield ()
  n + 1
}

fn main = {
  let a = choose 0 (copy "hello")
  let b = choose 1 (copy "hello")
  let c = choose 2 (copy "hello")
  let s = stop 0
  let t = stop 4
  print "arms " a " " b " " c " " s[0] " " t[0] " " (inside 3) "\n"
  let tx, rx = channel int 1
  print "owned " (owned (Port { Some tx, "with a name past fifteen bytes" }) 5) " " (try recv rx) " " (owned (Port { None, "xyz" }) 5) "\n"
  if let v = recv rx then print "open " v "\n"
  print "leaves " (never 1) " " (never 3) " " (never 9) " " (loops ()) "\n"
  let first = digest 0
  let second = digest 1
  let key = if a == 5 then encode Key { a = arr 16 byte } else encode a
  let more = match a { 6 => key; 7 => copy "abc"; _ => encode key }
  print "sizes " first.len " " second.len " " key.len " " more.len "\n"
  var row = arr 3 int
  row[1] = 5
  let one = spawn coro slow 1
  let two = spawn coro slow 2
  let id = if row[1] == 5 then encode (try await one) else encode row
  let other = if row[1] == 6 then encode (try await two) else {
    yield ()
    encode row
  }
  print "waits " id.len " " id[0] " " other.len " " other[8] " " (try await two) "\n"
}
