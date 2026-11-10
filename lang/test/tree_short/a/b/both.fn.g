-- put is a.b.put here, so a.put stays qualified; a.b.put and a.LIMIT do not.
fn both x int -> int = a.put x + a.b.put x + a.LIMIT;
