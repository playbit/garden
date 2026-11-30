-- The root's units: every namespace writes them bare.
type Duration = int

const ns Duration = 1
const ms Duration = 1000000ns

fn main = { exit (a.b.span () / 1ms + a.b.sizes () + a.c.mixed () + a.d.packed () + 2a.KB / 1a.KB) }
