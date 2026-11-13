-- expect: E019 main:1 Place commit takes persistent roots, each by its name
-- expect: E019 main:2 Place commit takes persistent roots, each by its name
-- expect: E008 main:3 Type commit is a statement
-- expect: E008 main:3 Type x has no value
-- expect: E009 main:4 Arity commit takes the roots it writes, got none
-- commit takes persistent roots (lang.md 3, "Persistent roots"), each by
-- its name and whole, since an entry is a root's whole value, and is a
-- statement: not a part of a root, not a global, not a value.
type Pair = rec a int, b int;
persist pair Pair;
global plain int = 0;
fn main = {
  commit pair.a;
  commit plain;
  let x = commit pair;
  commit ();
};
