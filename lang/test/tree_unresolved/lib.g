type Item = rec a int;
type Memory = rec a int;

const OFF int = 4;

-- The same where a type is written as an expression.
fn chan n Memory -> int = { let tx, rx = channel cap Memory; drop tx; drop rx; n.a; };

-- buffer is lib.buffer here, a function, so it is no type word.
fn hidden m view byte -> bool = if let v = decode buffer byte m then true else false;

-- After cap, Memory is the capability kind, not lib.Memory beside it.
fn kind m cap Memory, n Memory -> int = n.a;

-- A local named cap changes nothing where a type is read: cap Memory is
-- still the capability type, and the local is still the local after it.
fn local n Memory -> int = {
  let cap = 1;
  let tx, rx = channel cap Memory;
  drop tx;
  drop rx;
  n.a + cap;
};

-- Past the type the words are names again: cap is the parameter and OFF
-- the constant.
fn off cap view byte -> int = load int cap OFF;

fn buffer x int -> int = x;
fn write x int -> int = x;
