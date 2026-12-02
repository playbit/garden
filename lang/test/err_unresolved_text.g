-- expect: E007 t:0 Unresolved foo.T (final)
-- A text makes no namespace, so a qualified name of nothing in it is final
-- (lang.md 5, E007).
fn t v foo.T -> int = 1
