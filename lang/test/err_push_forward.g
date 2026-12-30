-- expect: E008 f:1 Type push needs a buffer, got Later
-- A push to a record that is declared after another one, with no main.
fn f p Later = push p 1
type Pair = rec a int, b str
type Later = rec q int
