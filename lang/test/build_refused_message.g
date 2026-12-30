-- expect: ok
-- build: E024 main:0 NotFlat T holds view byte
-- A refused message is said once, and what its channels carry is not a message.
type T = rec a view byte, b opt wchan view int
fn main a T = print a.a.len "\n"
