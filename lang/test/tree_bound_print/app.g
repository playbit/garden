const TEXT str = "literal"
fn read = { print 1 }
fn save = { print true }
fn literal = { print TEXT "s" }

fn missing = { let _ = try spawn read "chess" }
fn writer = { let _ = try spawn save "chess" in shared }
fn bound = { let _ = try spawn read "chess" in shared }
fn plain = { let _ = try spawn literal }
