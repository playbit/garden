-- lib.vec is a function of lib, not the type word vec.
fn word m view byte -> bool = if let v = decode lib.vec byte m then true else false;
