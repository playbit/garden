-- A prelude that declares the builtins (lang.md 2, "The ABI, generated"):
-- each a fn without a body, held to the compiler's signature, and every
-- one that has a signature, since a prelude that declares one declares all.

type Duration = int

const ms Duration = 1000000

type MonoTime = point Duration

-- The builtins

-- Writes bytes to the console. A second sentence, which a listing leaves
-- out.
fn write bytes str

fn exit code int

-- The monotonic clock.
fn monotime -> MonoTime

fn walltime -> int
fn randombytes udp wchan arr byte, dst view byte -> bool

-- Does nothing and gives 0.
fn nop -> int

fn ticks -> int
fn hz -> int
fn memcreate size int -> opt cap Memory
fn memsize m cap Memory -> int
fn map m cap Memory -> opt view byte
fn trunc x float -> int
fn sendraw ch cap Channel, bytes str, gift opt cap Any -> bool
fn displaymap d cap Display, k int -> opt view byte
fn displaypresent d cap Display, k int -> opt int
fn clipboardopen device ref cap Clipboard -> opt wchan arr byte, opt rchan arr byte

-- A signature's own names for its type variable and parameters.
fn encode value X -> arr byte

fn store bytes view byte, off int, v T
fn recordmount space cap Space -> int
fn recordstage size int -> int
fn recordedit slot int, off int, bytes str -> int
fn recordadopt slot int, size int -> int
fn recordwrite off int, bytes str -> int
fn recordread key str, off int, dst view byte -> int
fn recordhash key str, off int, size int -> int, arr 32 byte
fn recordfinish key str -> int
fn recordpublish key str -> int
fn sha256 bytes str -> arr 32 byte
fn send ch wchan T, v T -> bool
fn recv ch rchan T -> opt T
