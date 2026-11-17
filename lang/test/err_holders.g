-- expect: E026 Tag:0 Stacks Tag holds a slice, which a rec, an arr n T and a buffer hold, and nothing else yet
-- expect: E026 Mixed:0 Stacks Mixed holds a slice and a variable-size field
-- expect: E026 o:0 Stacks opt str holds a slice, which a rec, an arr n T and a buffer hold, and nothing else yet
-- expect: E026 a:0 Stacks arr str holds a slice, which a rec, an arr n T and a buffer hold, and nothing else yet
-- expect: E026 b:0 Stacks buffer 4 str holds a slice, which a rec, an arr n T and a buffer hold, and nothing else yet
-- expect: E025 r:0 Schema ref str is a reference to a slice, which is passed as itself
-- expect: E024 s:1 NotFlat User holds str
-- expect: E022 t:4 Shrunk users under n
-- expect: E022 w:4 Shrunk users under n
-- What holds slices, and what waits (lang.md 3, "Slices"): a rec, an arr
-- n T and a buffer do; an opt, an enum, an arr T, a counted buffer and a
-- rec with a variable-size field too wait for a program that needs one; a
-- ref of a slice is none, since a slice is passed as itself; a channel
-- of a holder waits for A12c. A buffer's trim, and a whole new buffer,
-- shrink it under a slice borrowed from it.
type User = rec name str, age int;
type Tag = enum Name n str | None2;
type Mixed = rec name str, data arr byte;
fn o x opt str = { };
fn e x Tag = { };
fn a x arr str = { };
fn b x buffer 4 str = { };
fn m x Mixed = { };
fn r x ref str = { };
fn s = { let tx, rx = channel User; };
fn t = {
  var users = buffer User;
  push users User { name = "a name past fifteen bytes", age = 1 };
  let n = users[0].name;
  trim users;
  print n "\n";
};
fn w = {
  var users = buffer User;
  push users User { name = "a name past fifteen bytes", age = 1 };
  let n = users[0].name;
  users = buffer User;
  print n "\n";
};
