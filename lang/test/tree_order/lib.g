-- lib: the comment lines at the top of a file, ended by an empty line,
-- are the namespace's.
--
-- An empty comment line is a paragraph's end, not the comment's.

-- A second comment that an empty line ends is free as well: a heading for
-- the definitions after it, kept where it was written.

-- A comment a definition follows on the next line is that definition's.
fn pick n int -> int = pick2 n;
fn pick2 n int -> int = n - LIMIT;
-- A free comment between two definitions stays between them.

type Pair = rec a int, b int;


const LIMIT int = 3;
-- A comment after the last definition is free too, and stays at the end.
