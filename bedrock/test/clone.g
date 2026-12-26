-- After lookup and before reservation. Keep all 64 request bits until
-- the decision. Kind and held rights come from Bedrock, never the ring.
const SPACE u32 = 3
const CLIPBOARD u32 = 8
const READ u64 = 1
const WRITE u64 = 2
const DUPLICATE u64 = 16
const DELEGATE u64 = 48
const SNAPSHOT u64 = 64
const DENIED int = -6
fn clone_rights kind u32, source u64, request u64 -> int = {
  if source & DUPLICATE == 0 || request & DELEGATE == request then return DENIED
  var allowed = source
  if kind == SPACE && (source | request) & SNAPSHOT != 0 then {
    if source & (READ | SNAPSHOT) == 0 then return DENIED
    allowed = source & DELEGATE | SNAPSHOT
  }
  if request & allowed != request then return DENIED
  if kind != CLIPBOARD && request & WRITE != 0 then return DENIED
  0
}
