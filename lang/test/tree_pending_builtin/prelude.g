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
fn randombytes dst view byte -> bool

-- Does nothing and gives 0.
fn nop -> int

fn cpuTicks -> int
fn cpuHz -> int
fn memcreate size int -> opt cap Memory
fn memsize m cap Memory -> int
fn memread m cap Memory, offset int, dst view byte -> bool
fn memwrite m cap Memory, offset int, src str -> bool
fn map m cap Memory -> opt view byte
fn sendraw ch cap Channel, bytes str, gift opt cap Any -> bool

-- A signature's own names for its type variable and parameters.
fn encode value X -> arr byte

fn store bytes view byte, off int, v T
fn yield
fn recordmount space cap Space -> int
fn recordstage size int -> int
fn recordedit slot int, off int, bytes str -> int
fn recordeditread slot int, off int, dst view byte -> int
fn recordadopt slot int, size int -> int
fn recordwrite off int, bytes str -> int
fn recordread key str, off int, dst view byte -> int
fn recordhash key str, off int, size int -> int, arr 32 byte
fn recordhashstep slot int, key str, off int, size int, state view byte -> int
fn recordfinish key str -> int
fn recordpublish key str -> int
fn recorddrop key str -> int
fn recordretry enable int -> int
fn recordgrant key str -> int, opt cap Space
fn recordmap space cap Space, size int -> int, str
fn sha256 bytes str -> arr 32 byte
fn send ch wchan T, v T -> bool
fn recv ch rchan T -> opt T

-- A root that declares map, a builtin, and has no namespace map: map.T
-- can be supplied by no definition, since E028 keeps the name for the
-- declaration (lang.md 5, E007).
fn encodemap v map.T -> int = 1
