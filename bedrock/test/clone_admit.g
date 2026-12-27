-- After reservation and before installing the clone. A Space costs one
-- object including its side tables, so zero means the shell has not
-- sampled the charged share and its ancestors yet.
const SPACE u32 = 3
const ASK_BUDGET int = 1
const ASK_RECLAIM int = 2
const FULL int = -5
fn clone_admit kind u32, cost u64, left u64, stack_pages u64 -> int = {
  if kind != SPACE then return 0
  if cost == 0 then return ASK_BUDGET
  if cost <= left then return 0
  if stack_pages != 0 then return ASK_RECLAIM
  FULL
}
