const TEXT str = "literal"
fn read = { print 1 }
fn save = { print true }
fn literal = { print TEXT "s" }

fn missing = { let _ = try spawn cell read "chess" }
fn writer = { let _ = try spawn cell save "chess" in shared }
fn bound = { let _ = try spawn cell read "chess" in shared }
fn plain = { let _ = try spawn cell literal }
