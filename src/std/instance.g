-- Read an Instance inspection page into cell RAM. The selector and its
-- two arguments follow cell/sys.h, SYS_INSPECT_*. The result counts
-- records for lists, rows for the display, and bytes for a log.
fn inspect instance ref cap Instance, what u32, which u64, offset u64, page view byte -> int

-- Selectors of SYS_OP_INSTANCE_INSPECT in cell/sys.h.
const CELLS u32 = 1

const CAPS u32 = 2
const SPACES u32 = 3
const DISPLAY u32 = 4
const LOG u32 = 5
const ADMISSION u32 = 6

-- Arm page zero of CELLS for all live cells or just display clients.
const ARM_CELLS u64 = 1

const ARM_CLIENTS u64 = 2

-- One coalesced wake per reader. Consume before the next armed scan.
-- The raw replicator also receives SPACES and its selected REVISION here.
fn changes -> rchan bool

-- The 16 bytes of this Garden's store identity in peer byte order.
fn identity -> arr 16 byte

-- Only the first cell with Instance WRITE can open a label's independent
-- heap and default store. Returns zero and both Spaces, or an error and neither.
fn spaces instance ref cap Instance, label str -> int, opt cap Space, opt cap Space

-- Open a checked boot selection with its retained assets.
-- On success return zero and fill an empty destination with the typed entry.
fn open_boot instance ref cap Instance, header str, target ref opt cap prog T -> int

-- Borrow a prepared program. Success moves the two Spaces and argument.
-- On refusal the caller keeps all three grants and may retry.
fn start_program instance ref cap Instance, label str, program ref cap prog T, budget int, heap ref opt cap Space, data ref opt cap Space, argument ref opt T -> int, u64, opt cell

-- Admit an independent program with Instance WRITE. The caller verifies
-- the binary. The opener checks the argument against the image trailer.
-- Borrow the image and any asset Memory.
-- Budget is a positive byte count in whole blocks.
-- Success moves both Spaces and the supplied value, returning
-- the index, incarnation and owning Cell before the program reports ready.
-- A negative index leaves all three grants with the caller. The label
-- seeds the child table chain. It never names a child of another program.
fn start instance ref cap Instance, label str, binary ref cap Memory, size int, assets ref opt cap Memory, budget int, heap ref opt cap Space, data ref opt cap Space, argument ref opt T -> int, u64, opt cell

-- The same admission for a parameterless program. Only the two Spaces move.
fn start0 instance ref cap Instance, label str, binary ref cap Memory, size int, assets ref opt cap Memory, budget int, heap ref opt cap Space, data ref opt cap Space -> int, u64, opt cell

-- Like start0. When the root ends, stop its remaining descendants.
-- The Cell completes after the last member releases its local resources.
fn group0 instance ref cap Instance, label str, binary ref cap Memory, size int, assets ref opt cap Memory, budget int, heap ref opt cap Space, data ref opt cap Space -> int, u64, opt cell

-- The root's exit and the number of descendants that faulted or exited
-- with a positive code. A negative count means overflow (incomplete).
type Completion = rec code int, abnormal int

-- Borrow the owning Cell. This takes the same one result as await.
-- None on cancellation, an ordinary Cell or an unavailable result.
fn finish owner ref cell -> opt instance.Completion

-- Request a stop with Instance WRITE. A zero or stale incarnation fails.
-- Keep the Cell and wait for exit before reopening the writer's data.
fn stop instance ref cap Instance, index int, incarnation u64 -> int

-- Bedrock's messages to the first cell (struct sys_boot_message).
-- The Instance can carry a second grant in port. WORDS supplies the
-- boot Space and ends the grants on a source boot. On a test line its
-- code counts the BINARY messages that follow.
type Boot = rec
  kind u32,
  index u32,
  code int,
  flags u32,
  incarnation u32,
  path arr 232 byte,
  display opt cap Display,
  input opt cap Input,
  memory opt cap Memory,
  instance opt cap Instance,
  space opt cap Space,
  port opt cap Mailbox,
  reply opt wchan int,
  clipboard opt cap Clipboard
