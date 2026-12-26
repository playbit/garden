-- The index check established a nonzero generation. On a free or
-- dormant slot the shell supplies no object kind.
fn lookup_match generation u64, current u64, dormant u32, kind u32, wanted u32 -> int = {
  if generation != current || dormant != 0 then return 0
  if wanted != 0 && kind != wanted then return 0
  1
}
