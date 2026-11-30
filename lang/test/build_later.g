-- expect: ok
-- build: E031 placed:0 Raw align on a global (A9)
-- build: E031 main:1 Raw raw fn flush (A9)
-- build: E031 main:2 Raw at (A9)
-- What check accepts and build refuses until a later step (lang.md 5):
-- a placed global, a raw fn and at (A9). The growable, coroutine, actor
-- and persistent refusals are on the check tests that use them.
global placed int align 8
raw fn flush = asm "dsb ishst"
fn main = { flush (); let _ = at 0x7FFF0000 int; exit 0 }
