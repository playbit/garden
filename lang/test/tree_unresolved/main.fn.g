-- A qualified name that names nothing, of each kind; lib.exit is not the
-- builtin exit.
fn main = { let a = lib.nothere 1; let b = lib.Nothere { 1 }; let c = lib.NOTHERE; lib.exit 0; };
