-- expect: ok
-- only: good
-- check file.g name (lang.md 5): one definition and what it depends on.
-- bad is never checked, so its unresolved name is not reported.
fn helper x int -> int = x + 1;
fn good -> int = helper 1;
fn bad -> int = nothere 1;
