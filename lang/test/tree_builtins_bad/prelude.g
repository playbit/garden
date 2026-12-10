-- What a prelude's declarations refuse. When the names are built, and so
-- of anything that reads the tree, a list included: one declared twice,
-- write; a fn without a body that names no builtin, helper, or one that
-- has no signature to declare, print; a definition beside the declaration
-- of its name, nop; and a namespace of a declared name, map. When a check
-- starts: a signature that is not the builtin's, exit's rec of a rec,
-- monotime's span and send's second variable; a builtin left out, cpuHz; and
-- a qualified name of nothing that the checker alone would read as a type
-- variable, map.T. One program's check says those. The tree's own stops
-- at the name of nothing, which its walk of every definition says first.

type Duration = int
type MonoTime = point Duration
type Code = rec a Inner
type Inner = rec x int

fn write bytes str
fn write text str
fn exit code Code
fn monotime -> Duration
fn walltime -> int
fn randombytes dst view byte -> bool
fn nop -> int
fn nop -> int = 0
fn cpuTicks -> int
fn memcreate size int -> opt cap Memory
fn memsize m cap Memory -> int
fn memread m cap Memory, offset int, dst view byte -> bool
fn memwrite m cap Memory, offset int, src str -> bool
fn map m cap Memory -> opt view byte
fn sendraw ch cap Channel, bytes str, gift opt cap Any -> bool
fn encode v map.T -> arr byte
fn store bytes view byte, off int, v T
fn yield x int -> int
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
fn send ch wchan T, v U -> bool
fn recv ch rchan T -> opt T
fn helper x int -> int
fn print x int
