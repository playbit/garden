-- A handle has 47 generation bits above a 16-bit index. Return zero
-- before the shell reads any slot, even for a table not started yet.
const INDEX u64 = 65535
const SIGN u64 = 0x8000000000000000
fn lookup_index handle u64, top u64 -> u64 = {
  let index = handle & INDEX
  if handle & SIGN != 0 || handle <= INDEX || index == 0 || index >= top then return 0
  index
}
