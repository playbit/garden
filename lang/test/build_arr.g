-- expect: ok
-- run: hello 5 ell 3
-- run: HELLO
-- run: 3 cd 2 hello
-- run: 13 abcabc
-- An arr (lang.md 2, "Types"): a string literal copied into a binding, a
-- view of the whole and a slice of it, a write through a view, copy of a
-- view into a new arr and copy of a reference to an arr, an arr parameter
-- copied in, an arr returned from a function, and write of an arr.
fn upper s ref arr byte = { for i in 0..s.len { if s[i] >= 97 && s[i] <= 122 then s[i] = s[i] - 32; }; };
fn twice a arr byte -> arr byte = { var out = buffer byte; for b in a { push out b; }; for b in a { push out b; }; copy out[0..out.len]; };
fn tail s view byte -> arr byte = copy s[1..s.len];
fn main = {
  let s = "hello";
  let v = s[1..4];
  print s " " s.len " " v " " v.len "\n";
  var u = copy s[0..s.len];
  upper u;
  write u;
  write "\n";
  let t = tail "abcd";
  let w = copy t[1..3];
  print t.len " " w " " w.len " " s "\n";
  let d = twice "abc";
  let n = d.len + s.len + 2;
  print n " " d "\n";
  exit 0;
};
