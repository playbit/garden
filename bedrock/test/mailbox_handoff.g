-- Check the entire sweep before issuing any close. Append in table
-- order, drain the combined stack once, then check every candidate.
type Handoff = rec
  phase u64, action u64,
  count u32, vacant u32, work u32, cursor u32,
  index u32, previous u32, top u32, kind u32,
  receivers u32, discarded u32, reached u32, queued u32

const CHECK u64 = 0
const LIST u64 = 1
const VERIFY u64 = 2
const ADVANCE u64 = 1
const APPEND u64 = 2
const DRAIN u64 = 3
const DONE u64 = 4
const CHANNEL u32 = 2
const LIMIT u32 = 512

fn mailbox_handoff x ref Handoff = {
  if x.phase > VERIFY || x.cursor > x.count || x.count > LIMIT || x.work > LIMIT then return
  if x.phase == CHECK && x.count > LIMIT - x.work then return
  if x.phase == VERIFY && x.work != 0 then return
  var action = ADVANCE
  if x.cursor == x.count then {
    if x.phase == VERIFY then {
      action = DONE
    } else {
      if x.phase == LIST then action = DRAIN
      x.phase = x.phase + 1
      x.cursor = 0
    }
  } else {
    if x.index >= x.top || x.reached != 0 then return
    if x.cursor != 0 && x.index <= x.previous then return
    if x.phase == VERIFY then {
      -- Teardown may have cleared the pair. No row is reused.
      if x.receivers != 0 || x.queued != 0 then return
      if x.kind == 0 then {
        if x.vacant != 1 || x.discarded != 0 then return
      } else if x.kind != CHANNEL || x.vacant != 0 || x.discarded != 1 then return
    } else {
      if x.kind != CHANNEL || x.vacant != 0 || x.discarded != 0 || x.receivers == 0 then return
      if x.phase == LIST then {
        if x.work == LIMIT then return
        x.work = x.work + 1
        action = APPEND
      }
    }
    x.cursor = x.cursor + 1
  }
  x.action = action
}
