-- A local named cap changes nothing where a type is read: cap Memory is
-- still the capability type, and the local is still the local after it.
fn local n Memory -> int = {
  let cap = 1;
  let tx, rx = channel cap Memory;
  drop tx;
  drop rx;
  n.a + cap;
};
