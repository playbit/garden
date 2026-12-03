-- A cell's selected private KVT at root zero. Only the owner has WRITE.
fn open logical str, physical view byte, create bool -> int

fn publish port ref wchan arr byte, generation u64, logical str -> int

-- Returns 1 when a refused import can retry after a budget increase.
fn limits budgets str -> int

fn flush -> int
fn retire physical str -> int
fn read key str, dst view byte -> int

-- An empty value writes a tombstone.
fn write key str, value str -> int

-- Count and sum of encoded bytes for live leaves under the prefix.
fn usage prefix str -> int, int
