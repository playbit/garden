-- One released hold, or the end of a pass (kind zero). Only discard
-- can add a binding list. Both discard and unbind can leave endpoints.
const DRAIN u32 = 1
const UNBIND u32 = 2
const PAIRS u32 = 3
const MEMORY u32 = 1
const CHANNEL u32 = 2
const SPACE u32 = 3
const TABLES u32 = 96
const KEEP int = 1
const TABLE int = 2
const ENDPOINT int = 3
const START_UNBIND int = 4
const START_PAIRS int = 5
const NOTIFY int = 6

fn mailbox_finish phase u32, kind u32, holds u32, bound u32, tables u32, endpoints u32, made u32 -> int = {
  if tables > TABLES || endpoints > made then return 0
  if kind == 0 then {
    if holds != 0 || bound != 0 then return 0
    if phase == DRAIN then return START_UNBIND
    if tables != 0 then return 0
    if phase == UNBIND then return START_PAIRS
    if phase == PAIRS && endpoints == 0 then return NOTIFY
    return 0
  }
  if phase != DRAIN && phase != UNBIND then return 0
  if kind > SPACE then return 0
  if holds != 0 then return KEEP
  if kind == CHANNEL && endpoints < made then return ENDPOINT
  if kind == MEMORY && phase == DRAIN && bound != 0 && bound <= TABLES && tables < TABLES then return TABLE
  0
}
