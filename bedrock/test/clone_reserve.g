-- Reserve one slot after clone rights pass. Ask for each host check
-- only when needed. A negative answer means it has not run yet.
const SLOTS u32 = 65536
const READY int = 0
const ASK_SHARE int = 1
const ASK_ROOM int = 2
const GROW int = 3
const INDEX_FULL int = -1
const SHARE_FULL int = -2
const ROOM_FULL int = -3
fn clone_reserve free u32, top u32, share int, room int -> int = {
  if free != 0 then return READY
  if top >= SLOTS then return INDEX_FULL
  if share < 0 then return ASK_SHARE
  if share == 0 then return SHARE_FULL
  if room < 0 then return ASK_ROOM
  if room == 0 then return ROOM_FULL
  GROW
}
