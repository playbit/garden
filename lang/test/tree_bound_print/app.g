const TEXT str = "literal"
fn read = { print 1 }
fn save = { print true }
fn literal = { print TEXT "s" }

fn missing = { let child = try spawn read "chess" }
fn writer = { let child = try spawn save "chess" in shared }
fn bound = { let child = try spawn read "chess" in shared }
fn plain = { let child = try spawn literal }
