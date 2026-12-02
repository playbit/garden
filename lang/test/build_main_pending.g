-- expect: ok
-- build: E007 ?:0 Unresolved fn main (pending)
-- A text whose build has no main to start from: check accepts it, and build
-- says the text can still define one (lang.md 5, E007).
fn two -> int = 2
