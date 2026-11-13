-- expect: ok
-- build: E030 doc:0 Persistent persist doc, whose type is not fixed-size (A8b)
-- build: E031 placed:0 Raw align on a global (A9)
-- build: E032 main:1 Undefined declared has no body
-- build: E031 main:2 Raw raw fn flush (A9)
-- build: E031 main:3 Raw at (A9)
-- What check accepts and build refuses until a later step (lang.md 5):
-- a persistent root whose type is not fixed-size (A8b), a placed global, a raw fn and at (A9), and a
-- call of a function declared without a body. The growable, coroutine
-- and actor refusals are on the check tests that use them.
type Doc = rec items vec int;
persist doc Doc;
global placed int align 8;
fn declared -> int;
raw fn flush = asm "dsb ishst";
fn main = { let x = declared (); flush (); let r = at 0x43FF0000 int; exit x; };
