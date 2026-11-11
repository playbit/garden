-- lib: the comment lines at the top of a file, ended by an empty line,
-- are the namespace's.
--
-- An empty comment line is a paragraph's end, not the comment's.

-- A second block before the first definition is that definition's: this
-- one goes where pick goes, in the order of the names' bytes.
fn pick n int -> int = pick2 n;
fn pick2 n int -> int = n - LIMIT;

-- An empty line elsewhere means nothing. Upper words come before lower ones.
type Pair = rec a int, b int;
const LIMIT int = 3;
-- A comment after the last definition is the namespace's too, and moves up.
