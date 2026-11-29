--

-- A heading at the top of a namespace that has no comment.

-- Its own scale, which a find of scale tells from lib's.
fn scale x int -> int = x + 1

--

--   Indented in its comment. And more.
fn sample -> int = scale 2
