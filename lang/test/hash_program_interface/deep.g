-- Repeated field types form a small graph but a large expanded schema.
type R0 = rec a byte, b byte
type R1 = rec a R0, b R0
type R2 = rec a R1, b R1
type R3 = rec a R2, b R2
type R4 = rec a R3, b R3
type R5 = rec a R4, b R4
type R6 = rec a R5, b R5
type R7 = rec a R6, b R6
type R8 = rec a R7, b R7
type R9 = rec a R8, b R8
type R10 = rec a R9, b R9
fn main = { let w, r = endpoint R10; exit 0 }
fn ignore f (fn) = { }
fn quiet = ignore { let w, r = endpoint R10 }

fn sendvalue x T -> bool = { let w, r = endpoint T; send w x }
fn standalone = { let sent = sendvalue 7 }
