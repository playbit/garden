-- expect: same
-- A text may name a definition in full (lang.md 2, "A full name is the language's"): the
-- root's, which a text's definitions are. The local a hides the function a
-- and not its full name; a text is rendered as written, so the "@" that
-- nothing needs stays too.
type Pair = rec x int, y int;
const K int = 2;
global g Pair = @Pair { 1, @K };
fn a -> int = 1;
fn b p @Pair -> int = {
  let a = p.x;
  var buf = fix @K byte;
  buf[0] = 1;
  a + @a () + @g.y + int buf[0];
};
fn main = exit (@b @Pair { 1, 2 });
