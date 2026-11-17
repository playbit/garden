-- A namespace is no value.
fn alone -> int = lib;

-- lib.Item is a type of lib, not a capability kind.
fn capped m cap lib.Item -> int = 1;

-- A qualified name that names nothing, of each kind; lib.exit is not the
-- builtin exit.
fn main = { let a = lib.nothere 1; let b = lib.Nothere { 1 }; let c = lib.NOTHERE; lib.exit 0; };

fn typed x lib.Nope, y nolib.Item -> int = 1;

-- lib.buffer is a function of lib, not the type word buffer.
fn word m view byte -> bool = if let v = decode lib.buffer byte m then true else false;
