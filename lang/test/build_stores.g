-- expect: ok
-- build: E030 ?:0 Persistent private records and persistent roots need separate stores
-- The default store has one writer.
persist p int
fn main = { print p (recordstage 1) "\n" }
