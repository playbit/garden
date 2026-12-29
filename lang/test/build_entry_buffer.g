-- expect: ok
-- build: E029 main:0 Actor a variable-size message across cells, Request
-- An entry argument that is a record may not vary in size.
type Request = rec items buffer int
fn main r Request = print r.items.len "\n"
