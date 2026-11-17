-- A constant of a rec is its type and its folded fields (docs/source.md
-- 11): APP and FOLD are one value, TWO and NAME another field's value and
-- ZERO the zero prog, each a code hash of its own. hash_const_rec_b is
-- this tree with worker's body changed, which changes APP's code hash and
-- leaves its text.

type App = rec name buffer 8 byte, n int, main prog arr byte;
fn worker = exit 1;
const APP App = App { name = "one", n = 1, main = prog worker };
const FOLD App = App { "one", 2 - 1, prog worker };
const TWO App = App { name = "one", n = 2, main = prog worker };
const NAME App = App { name = "two", n = 1, main = prog worker };
const ZERO App = App { name = "one", n = 1 };
