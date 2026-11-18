-- hash_builtin: without a definition named nop, nop is the builtin, which
-- the full form leaves bare (hash_full defines one).

fn spin -> int = {
  nop ()
  1
}
