-- expect: E007 t:0 Unresolved foo.T (final)
-- expect: E007 u:1 Unresolved foo (final)
-- A text makes no namespace, so a qualified name of nothing in it, or a
-- use path, is final (lang.md 5, E007).
fn t v foo.T -> int = 1
fn u -> int = {
  use foo
  1
}
