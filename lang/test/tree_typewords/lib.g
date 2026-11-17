-- A type word is no reserved name (lang.md 2, "Types"; docs/lang_plan.md
-- A11): lib has namespaces named buffer and arr, which a qualified name
-- reaches, and beside them the words still write the types, buffer int
-- and arr 2 int as empty values.

fn sized n int -> int = buffer.size n + arr.first n;

fn empty n int -> int = {
  var b = buffer int;
  push b (buffer.size n);
  var a = arr 2 int;
  a[1] = arr.first n;
  b.len + a[1];
};

fn main = exit (empty 1 + sized 2);
