-- put is a.b.put here, so a.put stays qualified; a.b.put and a.LIMIT do not.
fn both x int -> int = a.put x + a.b.put x + a.LIMIT;
-- count alone is a.count, but count.n is n of the namespace a.b.count: the
-- field of a.count keeps its namespace, where a.count alone does not.
fn field -> int = a.count.n + count.n + a.width a.count;
fn put x int -> int = x + 1;
