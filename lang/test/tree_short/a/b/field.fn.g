-- count alone is a.count, but count.n is n of the namespace a.b.count: the
-- field of a.count keeps its namespace, where a.count alone does not.
fn field -> int = a.count.n + count.n + a.width a.count;
