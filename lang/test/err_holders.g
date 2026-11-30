-- expect: E026 Tag:0 Stacks Tag cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- expect: E026 Mixed:0 Stacks Mixed holds a slice and a variable-size field
-- expect: E025 ObjectPacket:0 Schema slice Entry has elements that hold an owned object
-- expect: E026 o:0 Stacks opt str cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- expect: E026 a:0 Stacks arr str cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- expect: E026 b:0 Stacks buffer 4 str cannot hold slices; use a rec, an opt of a rec, an arr n T or a buffer
-- expect: E025 r:0 Schema ref str is a reference to a slice, which is passed as itself
-- expect: E024 s:1 NotFlat str is a reference
-- expect: E024 ptr:1 NotFlat WithRef holds ref int
-- expect: E022 t:4 Shrunk users under n
-- expect: E022 w:4 Shrunk users under n
-- expect: E021 received:1 RootEscapes a temporary -> first
-- expect: E021 received:2 RootEscapes a temporary -> second
-- expect: E021 decoded:1 RootEscapes a temporary -> the result
-- expect: E021 wrapped:1 RootEscapes a temporary -> name
-- expect: E022 clearborrow:1 Shrunk xs under a reference into it held elsewhere
-- A slice message needs a fixed-layout record and may contain no ref or
-- view. An option can hold the record. A bare slice in an option, enum
-- or uncounted array has no backing of its own. Trimming or replacing a
-- buffer shrinks it under a borrow.
type User = rec name str, age int
type WithRef = rec name str, addr ref int
type Tag = enum Name n str | None2
type Mixed = rec name str, data arr byte
fn o x opt str = { }
fn e x Tag = { }
fn a x arr str = { }
fn b x buffer 4 str = { }
fn m1 x Mixed = { }
fn r x ref str = { }
fn s = { let tx, rx = channel str; }
fn ptr = { let tx, rx = channel WithRef; }
fn t = {
  var users = buffer User
  push users User { name = "a name past fifteen bytes", age = 1 }
  let n = users[0].name
  trim users
  print n "\n"
}
fn w = {
  var users = buffer User
  push users User { name = "a name past fifteen bytes", age = 1 }
  let n = users[0].name
  users = buffer User
  print n "\n"
}
fn received rx rchan User = {
  let first = (try recv rx).name
  let second = (try recv rx).name
  print first second
}
fn decoded bytes str -> str = (try decode User bytes).name
fn wrapped u User = { let name = (try (Some u)).name; }
type Users = rec target ref buffer User
fn clear xs ref buffer User -> int = { trim xs; 0 }
fn clearborrow xs ref buffer User = { print (Users { target = xs }).target[0].name (clear xs) }
type Entry = rec item obj int
type ObjectPacket = rec entries slice Entry
fn objects = { let w, r = channel ObjectPacket }
