-- hash_generic: an instance of a generic type is to the code the rec of
-- its fields with the arguments filled. a.take, of Bx int, b.take, of the
-- rec written out, and d.take, of Bx Px, have one code hash; c.take, of Bx
-- float, differs. Bx itself has none.

type Bx T = rec v T
type Px = int
type Wide = rec v int
