-- vec is lib.vec here, a function, so it is no type word.
fn hidden m view byte -> bool = if let v = decode vec byte m then true else false;
