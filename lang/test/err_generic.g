-- expect: E011 g:1 Generic T is int and float
-- expect: E011 k:1 Generic the result of mk is not determined by the arguments
-- expect: E011 part:3 Generic T is int and float
-- expect: E007 failed:1 Unresolved nope (pending)
-- expect: E011 diverging:1 Generic T is not determined by the arguments
-- expect: E011 boot:1 Generic T is not determined by the arguments
-- expect: E008 argument:1 Type expected T, got no value
-- expect: E008 encoded:1 Type expected T, got no value
-- expect: E008 stored:2 Type expected T, got no value
-- A type variable is one type per use (lang.md 2): a generic used at two
-- types in one call, a result the arguments do not determine, and a
-- variable met inside two arguments' types, which the message names. A
-- variable that a failed argument would have bound is said once, there.
fn same a T, b T -> bool = true
fn g x int, y float -> bool = same x y
fn mk -> buffer T = buffer T
fn k = { let v = mk (); }
fn both a view T, b view T -> bool = true
fn part = { var xs = buffer int; var fs = buffer float; assert both xs fs }
fn failed -> bool = same nope "y"
fn take x ref T = { }
fn diverging = take (loop { })
fn boot i ref cap Instance -> int = std.instance.open_boot i "" (loop { })
fn id x T -> T = x
fn argument = { let _ = id (yield ()) }
fn encoded = { let _ = encode (yield ()) }
fn stored = { var bytes = arr 8 byte; store bytes 0 (yield ()) }
