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

-- Watch committed block zero by Space ID in the raw replicator. A slot
-- in 0..64 pins one snapshot. Replace it after a revision. Returns 1
-- with a tree hash, 0 for a non-tree, or a negative error. An invalid
-- Space retires the watch. Temporary failures keep the previous snapshot.
fn watch slot int, id str, root view byte -> int

-- Each set bit asks the reader to refresh that watch slot. Repeated
-- revisions coalesce until read. Session snapshots never set a bit.
fn revisions -> rchan u64
