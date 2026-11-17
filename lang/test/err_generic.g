-- expect: E011 g:1 Generic T is int and float
-- expect: E011 k:1 Generic the result of mk is not determined by the arguments
-- A type variable is one type per use (lang.md 2): a generic used at two
-- types in one call, and a result the arguments do not determine.
fn same a T, b T -> bool = true;
fn g x int, y float -> bool = same x y;
fn mk -> buffer T = buffer T;
fn k = { let v = mk (); };
