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

-- Read committed block zero by ID, then close the snapshot. Return 1
-- for a tree, 0 for a non-tree or a negative error, and the generation
-- actually read (including generation zero for a metadata-only birth).
fn root id str, hash view byte -> int, u64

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

-- Decode the native KVR owner's untagged control and handoff records.
fn adapt input rchan replica.Boot -> rchan replica.Boot

-- Consume a launch snapshot and read the public store ID from Bedrock.
fn identify grant cap Space -> opt arr 16 byte

-- Keep only SNAPSHOT and DUPLICATE on a selected child.
fn restrict grant cap Space -> opt cap Space

-- Watch committed block zero of a selected private child.
fn selected grant ref cap Space, root view byte -> int

fn unwatch

-- Coalesce raw SPACES or the selected child's REVISION into one wake.
-- Session snapshots never signal this reader.
fn changes -> rchan bool
