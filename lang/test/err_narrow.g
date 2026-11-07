-- expect: E008 walk:4 Type expected ref Node, got opt ref Node
-- Narrowing holds in the branch it guards, not after it (lang.md 2).
type Node = rec key int, left opt link Node, right opt link Node;
fn walk pool ref vec Node = { var cur = ref pool[0]; let next = cur.left; if next then cur = next; cur = next; };
