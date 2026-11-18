-- A count after arr or buffer by a qualified name (lang.md 2, "Types";
-- docs/lang_plan.md A11), read as a qualified name is read anywhere: a
-- comment may stand after the dot of a word after the first, where the
-- line does not end the name.

type Rows = rec a arr deep.inner.
  -- after the dot of a later word
  K byte, b buffer deep.inner.K byte, n int

fn main = {
  var r = Rows { }
  r.a[1] = 2
  push r.b 3
  exit (int r.a[1] + r.b.len)
}
