-- expect: ok
-- Comments (lang.md 2, "Lexical"): a comment is a field of the definition
-- it precedes; one on the line of a definition's ";" or inside it is that
-- definition's.
type Item = rec id int, w float; -- trailing: Item's
--no space after the dashes
fn mul a int, b int -> int = a * b;
fn main = {
  let n = 1; -- inside: main's
  -- alone on a line inside: main's
  exit n;    --   padded   
};
--
-- after the last definition
