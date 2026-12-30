-- expect: ok
-- build: E030 main:1 Persistent spawn prog child "a" names a cell that keeps no persistent root
-- A program written in parentheses is still a named one.
fn child n int = print n
fn main = { let c = try spawn prog (prog child) "a" 1; drop c }
