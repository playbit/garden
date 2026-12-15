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

-- Both Select and Pair carry a generation in the first eight body bytes.
type Control = rec
  kind u32,
  reserved u32,
  body arr 48 byte,
  grant opt cap Space,
  port opt cap Mailbox

-- The account bootstrap brings two counted readers together. Install
-- them before draining the queue, since Pair may already carry a peer
-- with a waiting HELLO. Raw boots use the existing system slots.
type Boot = rec
  kind u32,
  cell u32,
  body arr 248 byte,
  instance opt cap Instance,
  pad arr 48 byte,
  grant opt cap Space,
  port opt cap Mailbox,
  selection opt rchan Control,
  pairs opt rchan Control

fn bootstrap -> rchan replica.Boot

-- Consume a launch snapshot and read the public store ID from Bedrock.
fn identify grant cap Space -> opt arr 16 byte

-- Keep only SNAPSHOT and DUPLICATE on a selected child.
fn restrict grant cap Space -> opt cap Space

-- Watch committed block zero of a selected private child in slot zero.
fn selected grant ref cap Space, root view byte -> int

fn unwatch slot int

-- Each set bit asks the reader to refresh that watch slot. Repeated
-- revisions coalesce until read. Session snapshots never set a bit.
fn revisions -> rchan u64
