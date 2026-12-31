const TEXT str = "literal"
fn read = { print 1 }
fn save = { print true }
fn literal = { print TEXT "s" }

fn missing = { let _ = try spawn cell read "chess" }
fn writer = { let _ = try spawn cell save "chess" in shared }
fn bound = { let _ = try spawn cell read "chess" in shared }
fn plain = { let _ = try spawn cell literal }

-- A generic function prints with the printer of its argument's type. The
-- cell has what that printer stores, and nothing of the other printers.
fn show x T = { print x }
fn number = { show 1 }
fn flag = { show true }
fn generic = { let _ = try spawn cell number "chess" in shared }
fn unbound = { let _ = try spawn cell number }
fn marks = { let _ = try spawn cell flag "chess" in shared }

-- A program that prints has a name, since one of the prelude's printers
-- keeps a root. It needs a store only for a printer that it calls. A wrong
-- spawn in a program that another starts is refused there.
fn program = { let _ = try spawn prog literal "chess" }
fn starts = { let _ = try spawn prog read "chess" }
fn nested = { let _ = try spawn prog starts "chess" }
