fn missing = { use lib.fs.scale }
fn param fs int = { use lib.fs }
fn local = { use lib.fs; let fs = 1 }
fn duplicate = { use lib.fs other.fs }
fn unary f (fn int -> int) -> int = f 1
fn callback = { use lib.it; unary { it } }
fn namedcallback = { use lib.it; named { it.one () } }
fn named f Signature -> int = f 1
type Signature = lib.Unary
