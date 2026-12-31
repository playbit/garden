fn utf8 text str -> bool = {
  var i = 0
  while i < text.len {
    let cp, width = std.text.codepoint text i
    if cp == 0xFFFFFFFF then return false
    i = i + width
  }
  true
}

fn component name str -> bool = {
  if name.len == 0 || name.len > 255 || equal name "." || equal name ".." then return false
  for b in name { if b == 0 || b == 47 then return false }
  utf8 name
}

-- Compare literal name bytes, including their length after a common prefix.
fn compare a str, b str -> int = {
  for i in 0..a.len {
    if i == b.len then return 1
    if a[i] != b[i] then return int a[i] - int b[i]
  }
  a.len - b.len
}

fn digits n u64, radix u64 -> buffer 20 byte = {
  var rev = buffer 20 byte
  var v = n
  loop {
    push rev "0123456789abcdef"[int (v % radix)]
    v = v / radix
    if v == 0 then break
  }
  var out = buffer 20 byte
  for i in 0..rev.len { push out rev[rev.len - i - 1] }
  out
}

-- Trim the last whole UTF-8 scalar. All names and labels arrived as UTF-8.
fn shorter s str, n int -> int = {
  var i = n - 1
  while i > 0 && s[i] & 0xC0 == 0x80 { i = i - 1 }
  i
}

fn conflict name str, edit ref Edit, ordinal int -> buffer 255 byte = {
  var label = buffer byte
  for c in edit.label { push label (if c < 32 || c == 47 || c == 127 then 95 else c) }
  if label.len == 0 then { for c in digits edit.author 16 { push label c } }
  var dot = name.len
  for j in 0..name.len { if name[j] == 46 then dot = j }
  if dot == 0 || dot == name.len - 1 then dot = name.len
  var stem = dot
  var ext = name.len - dot
  var n = label.len
  var counter = buffer 20 byte
  if ordinal > 1 then counter = digits (u64 ordinal) 10
  let prefix = " [conflict: "
  let fixed = prefix.len + 1 + counter.len + (if counter.len > 0 then 1 else 0)
  while stem + ext + n + fixed > 255 {
    if stem > 0 then stem = shorter name stem else if ext > 0 then {
      ext = shorter name[dot..name.len] ext
      if ext == 1 then ext = 0
    } else n = shorter label n
  }
  var out = buffer 255 byte
  for c in name[0..stem] { push out c }
  for c in prefix { push out c }
  for c in label[0..n] { push out c }
  if counter.len > 0 then push out 32
  for c in counter { push out c }
  push out 93
  for c in name[dot..dot + ext] { push out c }
  out
}

-- The rows whose names are settled, by parent and name. A row that lost its
-- name has LOST until it gets another.
const BUCKETS int = 1024

const LOST int = -1

type Settled = rec first arr BUCKETS int, next buffer int

fn bucket parent int, name str -> int = {
  var h = u64 parent
  for b in name { h = (h << 5 | h >> 59) ^ u64 b }
  int ((h ^ h >> 10 ^ h >> 20 ^ h >> 40) & u64 (BUCKETS - 1))
}

fn taken settled ref Settled, rows view Row, parent int, name str -> bool = {
  var link = settled.first[bucket parent name]
  while link != 0 {
    if rows[link].parent == parent && equal rows[link].name name then return true
    link = settled.next[link]
  }
  false
}

fn settle settled ref Settled, rows view Row, i int = {
  let b = bucket rows[i].parent rows[i].name
  settled.next[i] = settled.first[b]
  settled.first[b] = i
}

-- File-ID order makes the first claimant the winner, including literal
-- names that look generated. Reserve all winners before naming any loser.
fn assign rows view Row, groups view Group = {
  var settled = Settled { }
  for _ in rows { push settled.next 0 }
  for i in 1..rows.len {
    if taken settled rows rows[i].parent rows[i].name then settled.next[i] = LOST else settle settled rows i
  }
  for i in 1..rows.len {
    if settled.next[i] != LOST then continue
    let e = ref groups[groupof groups rows[i].origin].edit
    var serial = 1
    var name = conflict rows[i].name e serial
    while taken settled rows rows[i].parent name {
      serial = serial + 1
      name = conflict rows[i].name e serial
    }
    rows[i].name = name
    settle settled rows i
  }
}
