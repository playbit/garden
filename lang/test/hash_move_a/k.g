-- A constant's code hash is its type and its folded value: K and J are
-- one, and so are the two functions named size that read them.

const K int = 4 * 1024;

fn size -> int = K + 1;
