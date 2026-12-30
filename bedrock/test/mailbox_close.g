-- After retiring a slot, before listing its last hold. A closed
-- direction and an unheld endpoint are separate decisions.
const MEMORY u32 = 1
const CHANNEL u32 = 2
const SPACE u32 = 3
const NO_SENDERS u32 = 1
const NO_RECEIVERS u32 = 2
const LIMIT u32 = 512

const CONTINUE int = 1
const OFFER int = 2
const DISCARD int = 3
const OFFER_DISCARD int = 4
const SPACE_GONE int = 5

fn mailbox_close kind u32, closed u32, senders u32, receivers u32, discarded u32, work u32 -> int = {
  if work > LIMIT || discarded > 1 || closed > 3 then return 0
  if kind != CHANNEL then {
    if closed != 0 || discarded != 0 then return 0
    if kind == MEMORY then return CONTINUE
    if kind == SPACE then return SPACE_GONE
    return 0
  }
  let offer = closed & NO_SENDERS != 0
  let drain = closed & NO_RECEIVERS != 0
  if offer && senders != 0 || drain && receivers != 0 then return 0
  if drain && discarded == 0 then {
    if work == LIMIT then return 0
    return if offer then OFFER_DISCARD else DISCARD
  }
  if offer then OFFER else CONTINUE
}
