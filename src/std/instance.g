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

-- The 16 bytes of this Garden's store identity in peer byte order.
fn identity -> arr 16 byte
