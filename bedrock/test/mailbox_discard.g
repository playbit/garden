-- One bounded step. Finish the current FIFO before starting another.
-- The shell supplies the front message and the next attachment, if any.
type Discard = rec
  bits u64, action u64,
  work u32, budget u32, active u32, head u32,
  count u32, first u32, pending u32, ncaps u32,
  next u32, top u32, receivers u32, discarded u32

const DONE u64 = 1
const START u64 = 2
const CLOSED u64 = 3
const RELEASE u64 = 4
const REPAY u64 = 5
const CASCADE u64 = 6
const POP u64 = 7
const DRAINED u64 = 8
const CHANNEL u32 = 2
const SPACE u32 = 3
const RECV u32 = 8
const BEDROCK u32 = 0xffffffff

fn mailbox_discard x ref Discard, id u32, kind u32, rights u32, payer u32 = {
  if x.work > x.budget || x.active > 1 || x.head >= 16 || x.count > 16 then return
  var action = DONE
  if x.active == 0 then {
    if x.work != 0 then {
      x.work = x.work - 1
      x.budget = x.budget - 1
      x.active = 1
      action = START
    }
  } else if x.count == 0 then {
    x.active = 0
    action = DRAINED
  } else {
    if id >= x.top || x.ncaps > 8 || x.next > x.ncaps || x.pending > 1 then return
    let mask = (u64 1) << (u64 (id & 63))
    if x.bits & mask == 0 then return
    if x.pending != 0 then {
      if x.next != 0 then return
      x.pending = 0
      action = CLOSED
    } else if x.next < x.ncaps then {
      if kind == 0 || kind > SPACE || rights == 0 then return
      action = RELEASE
      if kind == SPACE && payer != BEDROCK then action = REPAY
      if kind == CHANNEL then {
        if rights != RECV || x.receivers == 0 then return
        if x.receivers == 1 && x.discarded == 0 then {
          if x.work == x.budget then return
          x.work = x.work + 1
          action = CASCADE
        }
      }
      x.next = x.next + 1
    } else {
      x.bits = x.bits ^ mask
      let word = id >> 6
      if word < x.first then x.first = word
      x.head = (x.head + 1) & 15
      x.count = x.count - 1
      x.next = 0
      action = POP
    }
  }
  x.action = action
}
